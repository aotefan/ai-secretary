import AppKit
import Combine

protocol MediaSampleStoring: AnyObject {
    func saveMediaSample(_ sample: ConfirmedMediaSample) throws
    func mediaSample(id: UUID) throws -> ConfirmedMediaSample?
    func confirmMediaSample(id: UUID, kind: MessageKind) throws
    func mediaSampleSummaries() throws -> [MediaSampleSummary]
    func deleteMediaSample(_ id: UUID) throws
    func deleteAllMediaSamples() throws
}

extension ArchiveRepository: MediaSampleStoring {}

struct MediaSampleSummary: Equatable, Identifiable {
    let id: UUID
    let kind: MessageKind
    let confirmedAt: Date
    var labelSource: ClassificationSource = .humanConfirmed
    var modelPrediction: MessageKind? = nil
}

@MainActor
final class MediaSampleCollector: ObservableObject {
    static let disclosure = "样本可能包含聊天文字，只加密保存在本机；可逐条或全部删除，不会上传。"
    @Published private(set) var isEnabled: Bool
    @Published private(set) var isCapturing = false
    @Published private(set) var messageImage: CGImage?
    @Published var selection = CGRect.zero
    @Published private(set) var samples: [MediaSampleSummary] = []
    @Published private(set) var reviewSample: ConfirmedMediaSample?
    @Published private(set) var status = "尚未启用样本采集"
    private let defaults: UserDefaults
    private let capture: (WindowCaptureTarget) async throws -> CapturedWindow
    private let layout: (WindowCaptureTarget) throws -> ChatLayout?
    private let detectLayout: (CGImage) -> ChatLayout?
    private let openRepository: () throws -> MediaSampleStoring
    private var repository: MediaSampleStoring?
    private var capturedAt: Date?
    private var generation = 0

    init(defaults: UserDefaults = .standard,
         capture: @escaping (WindowCaptureTarget) async throws -> CapturedWindow = ScreenProvider.capture,
         layout: @escaping (WindowCaptureTarget) throws -> ChatLayout? = {
             try LayoutCalibrationStore().layout(for: $0.bundleID)
         }, detectLayout: @escaping (CGImage) -> ChatLayout? = ChatLayoutDetector.detect,
         repository: @escaping () throws -> MediaSampleStoring = {
             let key = try ArchiveKeyStore().loadOrCreate()
             return try ArchiveRepository(store: ArchiveStore(key: key))
         }) {
        self.defaults = defaults
        self.capture = capture
        self.layout = layout
        self.detectLayout = detectLayout
        self.openRepository = repository
        isEnabled = defaults.bool(forKey: "media.samples.enabled")
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, disclosureAccepted: Bool = false) -> Bool {
        if !enabled {
            cancel()
            isEnabled = false
            defaults.set(false, forKey: "media.samples.enabled")
            status = "已关闭采集；已保存的样本可继续删除"
            return true
        }
        guard disclosureAccepted else {
            status = "请先阅读并接受样本保存说明"
            return false
        }
        do {
            try loadSamples()
            isEnabled = true
            defaults.set(true, forKey: "media.samples.enabled")
            status = "已启用，仅在人工确认后加密保存"
            return true
        } catch {
            isEnabled = false
            defaults.set(false, forKey: "media.samples.enabled")
            storageFailed()
            return false
        }
    }

    func refresh() {
        do { try loadSamples() }
        catch { storageFailed() }
    }

    func captureCurrent(_ target: WindowCaptureTarget?) async {
        guard isEnabled else { status = "请先启用样本采集"; return }
        cancel()
        guard let target, target.bundleID == "com.tencent.xinWeChat" else {
            status = ContextFailure.noWindow.message
            return
        }
        let current = generation
        isCapturing = true
        defer { if generation == current { isCapturing = false } }
        do {
            let calibrated = try layout(target)
            _ = try storage()
            // Keep full-window pixels confined to this helper; only an independent message bitmap escapes.
            let message = try await captureMessage(target, layout: calibrated)
            guard generation == current, isEnabled, !Task.isCancelled else { return }
            capturedAt = message.timestamp
            selection = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
            messageImage = message.image
            status = "请框选一条消息，并独立选择人工标签"
        } catch {
            guard generation == current else { return }
            if let failure = error as? ContextFailure { status = failure.message }
            else if error is LayoutCalibrationError { status = ContextFailure.layout.message }
            else if error is CancellationError { status = "已取消采集" }
            else { storageFailed() }
        }
    }

    var canConfirm: Bool {
        let bounds = selection
        return isEnabled && messageImage != nil && capturedAt != nil
            && [bounds.origin.x, bounds.origin.y, bounds.width, bounds.height].allSatisfy(\.isFinite)
            && bounds.width > 0 && bounds.height > 0 && bounds.minX >= 0 && bounds.minY >= 0
            && bounds.maxX <= 1 && bounds.maxY <= 1
            && bounds != CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    @discardableResult
    func confirm(kind: MessageKind) -> Bool {
        guard canConfirm, let messageImage, let capturedAt,
              saveConfirmedRegion(selection, kind: kind, image: messageImage, capturedAt: capturedAt) else {
            if !canConfirm { status = "请选择有效的单条消息区域，不能保存整个消息页" }
            return false
        }
        cancel()
        status = "已加密保存人工确认样本，可用于后续本地模型训练"
        return true
    }

    @discardableResult
    func confirmWithGPT(provider: MediaTypeClassifying) async -> Bool {
        guard canConfirm, let image = messageImage, let capturedAt else {
            status = "请先框选一条消息"
            return false
        }
        let bounds = selection
        let current = generation
        guard let crop = ImageCropper.crop(image, to: bounds),
              let png = NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]) else {
            status = "无法生成单条消息裁剪图"
            return false
        }
        status = "正在将单条裁剪图发送给 GPT 分类…"
        do {
            let label = try await provider.classify(png: png)
            guard generation == current, canConfirm else { return false }
            let sample = ConfirmedMediaSample(id: UUID(), kind: label.kind, pngData: png,
                cropBounds: bounds, capturedAt: capturedAt, confirmedAt: Date(), source: .gptTeacher,
                suggestionModel: label.modelID, suggestionKind: label.kind, suggestionConfidence: nil)
            try storage().saveMediaSample(sample)
            samples.append(MediaSampleSummary(id: sample.id, kind: sample.kind, confirmedAt: sample.confirmedAt,
                                              labelSource: .gptTeacher))
            cancel()
            status = "GPT 分类为：\(label.kind.displayLabel)。已标为教师标签，建议后续复核后用于训练。"
            return true
        } catch {
            if generation == current { status = "GPT 分类失败；裁剪图未保存：\(error.localizedDescription)" }
            return false
        }
    }

    @discardableResult
    func saveConfirmedRegion(_ bounds: CGRect, kind: MessageKind, image: CGImage,
                             capturedAt: Date) -> Bool {
        guard isEnabled, Self.valid(bounds), bounds != CGRect(x: 0, y: 0, width: 1, height: 1),
              let crop = ImageCropper.crop(image, to: bounds),
              let png = NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]) else {
            if isEnabled { status = "请选择有效的单条消息区域，不能保存整个消息页" }
            return false
        }
        do {
            let sample = ConfirmedMediaSample(id: UUID(), kind: kind, pngData: png, cropBounds: bounds,
                capturedAt: capturedAt, confirmedAt: Date(), source: .humanConfirmed,
                suggestionModel: nil, suggestionKind: nil, suggestionConfidence: nil)
            try storage().saveMediaSample(sample)
            samples.append(MediaSampleSummary(id: sample.id, kind: kind, confirmedAt: sample.confirmedAt))
            status = "已加密保存人工确认样本，可用于后续本地模型训练"
            return true
        } catch {
            storageFailed()
            return false
        }
    }

    @discardableResult
    func saveGPTClassifiedRegions(_ regions: [VisibleMessageClassification], in image: CGImage,
                                  model: String, capturedAt: Date) -> Int {
        guard isEnabled, !model.isEmpty else { return 0 }
        var saved = 0
        for region in regions where region.source == .gptVision {
            guard Self.valid(region.bounds), region.bounds != CGRect(x: 0, y: 0, width: 1, height: 1),
                  let crop = ImageCropper.crop(image, to: region.bounds),
                  let png = NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]),
                  !png.isEmpty, png.count <= 8 * 1024 * 1024 else { continue }
            let sample = ConfirmedMediaSample(id: UUID(), kind: region.kind, pngData: png,
                cropBounds: region.bounds, capturedAt: capturedAt, confirmedAt: Date(), source: .gptTeacher,
                suggestionModel: model, suggestionKind: region.kind, suggestionConfidence: nil)
            do {
                try storage().saveMediaSample(sample)
                samples.append(MediaSampleSummary(id: sample.id, kind: sample.kind,
                    confirmedAt: sample.confirmedAt, labelSource: .gptTeacher))
                saved += 1
            } catch {
                storageFailed()
                break
            }
        }
        if saved > 0 { status = "已加密保存 \(saved) 条 GPT 教师标签，可供后续本地模型训练" }
        return saved
    }

    func cancel() {
        generation += 1
        isCapturing = false
        messageImage = nil
        capturedAt = nil
        selection = .zero
    }

    func delete(id: UUID) {
        do {
            try storage().deleteMediaSample(id)
            samples.removeAll { $0.id == id }
            status = "已删除样本"
        } catch { storageFailed() }
    }

    func beginReview(id: UUID) {
        do {
            guard let sample = try storage().mediaSample(id: id), sample.source == .gptTeacher else {
                status = "该样本不是待复核的 GPT 教师标签"
                return
            }
            reviewSample = sample
        } catch { storageFailed() }
    }

    func confirmReview(kind: MessageKind) {
        guard let sample = reviewSample, sample.source == .gptTeacher else { return }
        do {
            try storage().confirmMediaSample(id: sample.id, kind: kind)
            if let index = samples.firstIndex(where: { $0.id == sample.id }) {
                samples[index] = MediaSampleSummary(id: sample.id, kind: kind,
                    confirmedAt: Date(), labelSource: .humanConfirmed, modelPrediction: sample.kind)
            }
            reviewSample = nil
            status = "已保存人工真值；GPT 原始预测 (sample.kind.displayLabel) 与模型信息仍保留"
        } catch { storageFailed() }
    }

    func cancelReview() { reviewSample = nil }

    func deleteAll() {
        do {
            try storage().deleteAllMediaSamples()
            samples = []
            status = "已删除全部样本"
        } catch { storageFailed() }
    }

    private func storage() throws -> MediaSampleStoring {
        if let repository { return repository }
        let opened = try openRepository()
        repository = opened
        return opened
    }

    private func loadSamples() throws {
        samples = try storage().mediaSampleSummaries()
    }

    private func storageFailed() {
        status = "Keychain 或加密样本库不可用，操作未完成；不会使用明文替代"
    }

    private static func valid(_ bounds: CGRect) -> Bool {
        [bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height].allSatisfy(\.isFinite)
            && bounds.width > 0 && bounds.height > 0
            && bounds.minX >= 0 && bounds.minY >= 0 && bounds.maxX <= 1 && bounds.maxY <= 1
    }

    private func captureMessage(_ target: WindowCaptureTarget, layout saved: ChatLayout?) async throws -> CapturedWindow {
        let full = try await capture(target)
        try Task.checkCancellation()
        guard let layout = saved ?? detectLayout(full.image), layout.isValid else {
            throw ContextFailure.layout
        }
        guard let crop = ImageCropper.crop(full.image, to: layout.messageRegion),
              let bitmap = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ContextFailure.capture }
        // CGImage.cropping retains its original image. Drawing allocates a separate message-only buffer.
        bitmap.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        guard let detached = bitmap.makeImage() else { throw ContextFailure.capture }
        return CapturedWindow(image: detached, timestamp: full.timestamp)
    }
}
