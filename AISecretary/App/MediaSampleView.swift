import SwiftUI

struct MediaSampleView: View {
    @ObservedObject var collector: MediaSampleCollector
    @ObservedObject var settings: AISettings
    let onCapture: () -> Void
    @State private var confirmingEnable = false
    @State private var confirmingDelete = false
    @State private var confirmingGPTVision = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("媒体分类样本").font(.headline)
            Toggle("启用本地样本采集", isOn: Binding(get: { collector.isEnabled }, set: {
                if $0 { confirmingEnable = true }
                else { collector.setEnabled(false) }
            })).toggleStyle(.switch)
            Text(MediaSampleCollector.disclosure).font(.caption)
            if confirmingEnable {
                HStack {
                    Text("确认启用本地样本采集？").font(.subheadline)
                    Spacer()
                    Button("取消") { confirmingEnable = false }
                    Button("已阅读并启用") {
                        collector.setEnabled(true, disclosureAccepted: true)
                        confirmingEnable = false
                    }
                }
                .padding(10)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            Text("已保存 \(collector.samples.count) 条样本").font(.subheadline)
            trainingCoverage
            Button(collector.isCapturing ? "正在截取…" : "截取当前消息区域", action: onCapture)
                .disabled(!collector.isEnabled || collector.isCapturing)
            Text("将切换到打开设置前的微信窗口，截取已校准的消息区域。请框选单条消息，可让 GPT 分类或自行标注。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("GPT 自动识别（上传当前可见消息区域）", isOn: Binding(
                get: { settings.gptVisionLabelsEnabled },
                set: { if $0 { confirmingGPTVision = true } else { settings.setGPTVisionLabelsEnabled(false) } }
            )).toggleStyle(.switch)
                .disabled(!settings.gptEnabled && !settings.gptVisionLabelsEnabled)
            Text("启用后，每次识别都会把当前可见消息区域截图发送给 GPT 自动定位和分类；样本编辑器也可单独上传框选裁剪图生成教师标签。")
                .font(.caption).foregroundStyle(.secondary)
            if confirmingGPTVision {
                VStack(alignment: .leading, spacing: 8) {
                    Text("启用后，每次自动识别会通过本机 Codex CLI 的 app-server 将当前可见消息区域截图交给 GPT 分类；正文仍由 Mac 本地 Vision OCR 读取。不会发送标题、侧栏或历史截图。截图可能含私人聊天文字，并会由模型服务处理。可随时关闭。")
                        .font(.caption)
                    Link("Codex app-server 官方说明", destination: URL(string: "https://developers.openai.com/codex/app-server")!)
                    HStack {
                        Button("取消") { confirmingGPTVision = false }
                        Spacer()
                        Button("我已授权，启用") {
                            settings.setGPTVisionLabelsEnabled(true, disclosureAccepted: true)
                            confirmingGPTVision = false
                        }
                    }
                }
                .padding(10)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(collector.samples) { sample in
                HStack {
                    Text(sample.kind.displayLabel + (sample.labelSource == .gptTeacher ? " · GPT教师标签" : " · 人工确认"))
                    Text(sample.confirmedAt, format: .dateTime.year().month().day().hour().minute())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if sample.labelSource == .gptTeacher {
                        Button("复核") { collector.beginReview(id: sample.id) }
                            .accessibilityLabel("复核 GPT 的\(sample.kind.displayLabel)预测")
                    }
                    Button("删除") { collector.delete(id: sample.id) }
                        .accessibilityLabel("删除\(sample.kind.displayLabel)样本")
                }.font(.caption)
            }
            Button("删除全部样本", role: .destructive) { confirmingDelete = true }
                .disabled(collector.samples.isEmpty)
            Text(collector.status).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { collector.refresh() }
        .sheet(isPresented: Binding(get: { collector.messageImage != nil }, set: {
            if !$0 { collector.cancel() }
        }), onDismiss: { collector.cancel() }) {
            MediaSampleEditor(collector: collector, settings: settings)
        }
        .sheet(isPresented: Binding(get: { collector.reviewSample != nil }, set: {
            if !$0 { collector.cancelReview() }
        })) {
            if let sample = collector.reviewSample {
                MediaSampleReview(collector: collector, sample: sample)
            }
        }
        .alert("删除全部已保存样本？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) {}
            Button("删除全部样本", role: .destructive) { collector.deleteAll() }
        } message: { Text("此操作不可撤销。") }
    }

    private var trainingCoverage: some View {
        let reviewedPredictions = collector.samples.filter { $0.labelSource == .humanConfirmed && $0.modelPrediction != nil }
        let agreements = reviewedPredictions.filter { $0.kind == $0.modelPrediction }.count
        return VStack(alignment: .leading, spacing: 3) {
            Text("人工真值覆盖（不含未复核 GPT 标签）").font(.caption).fontWeight(.semibold)
            ForEach(MessageKind.allCases, id: \.rawValue) { kind in
                let count = collector.samples.filter { $0.labelSource == .humanConfirmed && $0.kind == kind }.count
                Text("\(kind.displayLabel)：\(count)").font(.caption).foregroundStyle(.secondary)
            }
            let pending = collector.samples.filter { $0.labelSource == .gptTeacher }.count
            Text("待复核 GPT：\(pending) · 已复核模型预测一致：\(agreements)/\(reviewedPredictions.count)")
                .font(.caption).foregroundStyle(.secondary)
            Text("当前仅显示样本覆盖与标签一致性；训练准入还需按会话隔离留出集并验证各类指标。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct MediaSampleReview: View {
    @ObservedObject var collector: MediaSampleCollector
    let sample: ConfirmedMediaSample
    @State private var label: MessageKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("复核 GPT 教师标签").font(.headline)
            if let image = NSImage(data: sample.pngData) {
                let size = samplePreviewSize(image.size, maxWidth: 560, maxHeight: 360)
                Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
            } else {
                Text("样本图片无法读取").foregroundStyle(.secondary)
            }
            Text("GPT 预测：\(sample.kind.displayLabel) · \(sample.suggestionModel ?? "未知模型")")
            Picker("人工确认类别", selection: $label) {
                Text("请选择").tag(Optional<MessageKind>.none)
                ForEach(MessageKind.allCases, id: \.rawValue) { kind in
                    Text(kind.displayLabel).tag(Optional(kind))
                }
            }
            Text("确认后保存人工真值，同时保留 GPT 原始预测，供后续评估教师标签准确率。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("取消") { collector.cancelReview() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存人工确认") {
                    if let label { collector.confirmReview(kind: label) }
                }.disabled(label == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 620)
    }
}

struct MediaSampleEditor: View {
    @ObservedObject var collector: MediaSampleCollector
    @ObservedObject var settings: AISettings
    @State private var label: MessageKind?
    @State private var dragOrigin: CGRect?
    @State private var classifying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("消息分类样本").font(.headline)
            Text("拖动选框移动，拖动右下角调整大小；只保留一条消息。")
                .font(.caption).foregroundStyle(.secondary)
            if let image = collector.messageImage {
                let size = samplePreviewSize(CGSize(width: image.width, height: image.height),
                                             maxWidth: 600, maxHeight: 440)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .overlay { selectionOverlay }
            }
            Picker("人工标签", selection: $label) {
                Text("请选择").tag(Optional<MessageKind>.none)
                ForEach(MessageKind.allCases, id: \.rawValue) { kind in
                    Text(kind.displayLabel).tag(Optional(kind))
                }
            }
            if settings.gptVisionLabelsEnabled {
                Button(classifying ? "GPT 正在分类…" : "GPT 自动分类并保存") {
                    classifying = true
                    Task {
                        _ = await collector.confirmWithGPT(
                            provider: GPTVisionClassifier(client: CodexAppServerClient(
                                codexHome: settings.codexHomeURL)))
                        classifying = false
                    }
                }
                .disabled(classifying || !collector.canConfirm || !settings.gptEnabled)
                Text("仅上传当前框选的单条裁剪图。GPT 标签会标记为教师标签，不代表人工核验。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(collector.status).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("取消") { collector.cancel() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("人工确认并保存") {
                    if let label { collector.confirm(kind: label) }
                }.disabled(label == nil || !collector.canConfirm)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 650)
    }

    private var selectionOverlay: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let bounds = collector.selection
            ZStack(alignment: .topLeading) {
                Rectangle().fill(.blue.opacity(0.12))
                    .overlay(Rectangle().stroke(.blue, lineWidth: 2))
                    .frame(width: bounds.width * size.width, height: bounds.height * size.height)
                    .offset(x: bounds.minX * size.width, y: (1 - bounds.maxY) * size.height)
                    .gesture(DragGesture().onChanged { value in
                        let start = dragOrigin ?? bounds
                        dragOrigin = start
                        collector.selection = CGRect(
                            x: min(1 - start.width, max(0, start.minX + value.translation.width / size.width)),
                            y: min(1 - start.height, max(0, start.minY - value.translation.height / size.height)),
                            width: start.width, height: start.height)
                    }.onEnded { _ in dragOrigin = nil })
                Circle().fill(.blue).frame(width: 18, height: 18)
                    .position(x: bounds.maxX * size.width, y: (1 - bounds.minY) * size.height)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        let start = dragOrigin ?? bounds
                        dragOrigin = start
                        let width = min(1 - start.minX, max(0.02, start.width + value.translation.width / size.width))
                        let height = min(start.maxY, max(0.02, start.height + value.translation.height / size.height))
                        collector.selection = CGRect(x: start.minX, y: start.maxY - height,
                                                     width: width, height: height)
                    }.onEnded { _ in dragOrigin = nil })
                    .accessibilityLabel("调整裁切区域大小")
            }
        }
    }
}

private func samplePreviewSize(_ source: CGSize, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
    guard source.width > 0, source.height > 0 else { return .zero }
    let scale = min(maxWidth / source.width, maxHeight / source.height)
    return CGSize(width: source.width * scale, height: source.height * scale)
}
