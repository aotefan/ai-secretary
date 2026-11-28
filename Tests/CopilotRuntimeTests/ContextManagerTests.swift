import XCTest
import CoreGraphics
@testable import CopilotRuntime

final class ContextManagerTests: XCTestCase {
    let target = WindowCaptureTarget(pid: 42, identity: UUID(), appName: "微信",
                                     bundleID: "com.tencent.xinWeChat", title: "Fixture",
                                     frame: CGRect(x: 100, y: 100, width: 600, height: 400))
    let blocks = [RecognizedBlock(text: "Fixture", confidence: 1, bounds: CGRect(x: 0, y: 0, width: 1, height: 1))]

    @MainActor func testHistoryReportSurvivesRefreshOfTheSameConversation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x37, count: 32)))
        var conversationTitle = "项目群（8）"
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block(conversationTitle, x: 0.04, y: 0.5, width: 0.5)] },
            processMessagePage: { _ in MessagePageResult(
                textBlocks: [Self.block("当前可见消息", x: 0.2, y: 0.4, width: 0.3)],
                items: [.init(bounds: CGRect(x: 0.15, y: 0.35, width: 0.5, height: 0.15),
                              kind: .textMessage, confidence: 0.9, source: .localLayout)],
                coverage: .partial) },
            scrollVisibleWindow: { _, _ in true }, openArchive: { archive },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        await manager.startHistorySync(target, safetyStop: { nil })?.value
        XCTAssertNotNil(manager.historyReport)
        manager.invalidate()
        await manager.start(target)?.value

        XCTAssertNotNil(manager.historyReport,
            "The scan coverage must remain visible after the current page refreshes")
        conversationTitle = "另一个群（8）"
        await manager.start(target)?.value
        XCTAssertNil(manager.historyReport,
            "Coverage from the previous conversation must not appear in the next one")
    }

    @MainActor func testClippedGroupTitleKeepsArchiveIdentityAndReadsVisibleNickname() async throws {
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        let legacy = try registry.create(displayName: "【中】帧境 AI 创收（", type: .unknown,
                                         externalID: nil)
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("【中】帧境 AI 创收（", x: 0.04, y: 0.5, width: 0.6)] },
            processMessagePage: { _ in
                var page = MessagePageResult(textBlocks: [Self.block("AI漫剧制作六部曲", x: 0.15, y: 0.4, width: 0.4)],
                    items: [.init(bounds: CGRect(x: 0.1, y: 0.3, width: 0.7, height: 0.2),
                                  kind: .textMessage, confidence: 0.8, source: .localLayout)],
                    coverage: .partial)
                page.metadataBlocks = [Self.block("暖暖@归觅科技", x: 0.13, y: 0.52, width: 0.25,
                                                  height: 0.025)]
                return page
            }, registry: registry)

        await manager.start(target)?.value

        XCTAssertEqual(manager.result?.session?.type, .group)
        XCTAssertEqual(manager.result?.session?.localSessionID, legacy.localSessionID)
        XCTAssertEqual(manager.result?.messages.first?.sender.value, "暖暖@归觅科技")
        XCTAssertEqual(manager.result?.messages.first?.sender.source, .ocr)
    }

    @MainActor func testTwoShortMessagesRepeatedAcrossScreensSaveOnlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x75, count: 32)))
        var captureCount = 0
        let manager = ContextManager(
            capture: { _ in
                captureCount += 1
                return CapturedWindow(image: OCRFixture.image(text: "screen \(captureCount)"), timestamp: Date())
            }, detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0.04, y: 0.5, width: 0.5)] },
            processMessagePage: { _ in
                var page = MessagePageResult(textBlocks: [
                    Self.block("@所有人", x: 0.16, y: 0.7, width: 0.2),
                    Self.block("AI漫剧制作六部曲", x: 0.16, y: 0.3, width: 0.4)
                ], items: [
                    .init(bounds: CGRect(x: 0.1, y: 0.65, width: 0.7, height: 0.12),
                          kind: .textMessage, confidence: 0.8, source: .localLayout),
                    .init(bounds: CGRect(x: 0.1, y: 0.25, width: 0.7, height: 0.12),
                          kind: .textMessage, confidence: 0.8, source: .localLayout)
                ], coverage: .partial)
                page.metadataBlocks = [Self.block("暖暖", x: 0.13, y: 0.79, width: 0.1, height: 0.025),
                                       Self.block("暖暖", x: 0.13, y: 0.39, width: 0.1, height: 0.025)]
                return page
            }, openArchive: { archive }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        await manager.start(target)?.value

        XCTAssertEqual(manager.archivedMessages.map(\.contentRaw), ["@所有人", "AI漫剧制作六部曲"])
        XCTAssertEqual(manager.currentMessageArchiveIDs.count, 2)
        XCTAssertEqual(manager.currentPageReport?.source, .visiblePage)
        XCTAssertEqual(manager.currentPageArchiveIDs, Set(manager.archivedMessages.map(\.id)))
    }

    @MainActor func testNewTextBeforeMiddleArchiveAnchorKeepsVisibleOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x76, count: 32)))
        let first = "先前已经归档的一条独立消息，保持在这段聊天最前面。"
        let anchor = "两屏都有的较新消息，文字足够长以便安全识别重叠，后半段也保持完全一致。"
        let inserted = "向上滚动后才出现的较早消息，应放到重叠消息前面。"
        var screen = 0
        let manager = ContextManager(
            capture: { _ in
                let bitmap = CGContext(data: nil, width: 900, height: 400, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                bitmap.setFillColor(CGColor(gray: screen == 0 ? 0.2 : 0.8, alpha: 1))
                bitmap.fill(CGRect(x: 0, y: 0, width: 900, height: 400))
                return CapturedWindow(image: bitmap.makeImage()!, timestamp: Date())
            }, detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0.04, y: 0.5, width: 0.5)] },
            processMessagePage: { _ in
                let bodies = screen == 0 ? [first, anchor] : [inserted, anchor]
                screen += 1
                return MessagePageResult(textBlocks: [
                    Self.block(bodies[0], x: 0.4, y: 0.63, width: 0.45),
                    Self.block(bodies[1], x: 0.4, y: 0.32, width: 0.45)
                ], items: [
                    .init(bounds: CGRect(x: 0.35, y: 0.58, width: 0.55, height: 0.16),
                          kind: .textMessage, confidence: 0.9, source: .localLayout),
                    .init(bounds: CGRect(x: 0.35, y: 0.27, width: 0.55, height: 0.16),
                          kind: .textMessage, confidence: 0.9, source: .localLayout)
                ], coverage: .partial)
            }, openArchive: { archive }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        await manager.start(target)?.value

        XCTAssertEqual(manager.archivedMessages.map(\.contentRaw), [first, inserted, anchor])
    }

    @MainActor func testUnanchoredScreenCanBeAnalyzedWithoutChangingArchiveOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x77, count: 32)))
        var screen = 0
        let manager = ContextManager(
            capture: { _ in
                let bitmap = CGContext(data: nil, width: 900, height: 400, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                bitmap.setFillColor(CGColor(gray: screen == 0 ? 0.2 : 0.8, alpha: 1))
                bitmap.fill(CGRect(x: 0, y: 0, width: 900, height: 400))
                return CapturedWindow(image: bitmap.makeImage()!, timestamp: Date())
            },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0.04, y: 0.5, width: 0.5)] },
            processMessagePage: { _ in
                screen += 1
                let text = screen == 1 ? "第一屏中已归档的消息" : "第二屏没有历史锚点但能看到的新消息"
                return MessagePageResult(textBlocks: [Self.block(text, x: 0.4, y: 0.4, width: 0.4)],
                    items: [.init(bounds: CGRect(x: 0.35, y: 0.3, width: 0.55, height: 0.2),
                                  kind: .textMessage, confidence: 0.9, source: .localLayout)],
                    coverage: .partial)
            }, openArchive: { archive }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        let first = manager.archivedMessages.map(\.contentRaw)
        await manager.start(target)?.value

        XCTAssertEqual(manager.archivedMessages.map(\.contentRaw), first)
        XCTAssertEqual(manager.archiveNotice, "新消息缺少可确认的前后锚点，暂未写入归档")
        XCTAssertEqual(manager.result?.messages.map(\.content), ["第二屏没有历史锚点但能看到的新消息"])
        XCTAssertEqual(manager.currentPageReport?.source, .visiblePage)
    }

    @MainActor func testRecognizedVisibleTextIsEncryptedOnceAndLaterCorrectionUpdatesStoredRow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ArchiveStore(url: directory.appendingPathComponent("archive.sqlite"),
                                     key: Data(repeating: 0x72, count: 32))
        let archive = try ArchiveRepository(store: store)
        let image = OCRFixture.image()
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            processMessagePage: { _ in
                MessagePageResult(textBlocks: [Self.block("保存正文", x: 0.15, y: 0.3, width: 0.3)],
                    items: [.init(bounds: CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.25),
                                  kind: .textMessage, confidence: 0.8, source: .localLayout)],
                    coverage: .partial)
            }, openArchive: { archive },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        let sessionID = try XCTUnwrap(manager.result?.session?.localSessionID)
        XCTAssertEqual(try archive.messages(sessionID: sessionID).map(\.contentRaw), ["保存正文"])
        XCTAssertEqual(manager.archivedMessages.map(\.contentRaw), ["保存正文"])

        await manager.start(target)?.value
        XCTAssertEqual(try archive.messages(sessionID: sessionID).count, 1)
        let visibleID = try XCTUnwrap(manager.result?.messages.first?.id)
        manager.updateMessage(id: visibleID, field: .content, value: "人工修正正文")
        XCTAssertEqual(try archive.messages(sessionID: sessionID).map(\.contentRaw), ["人工修正正文"])
        XCTAssertEqual(manager.archivedMessages.map(\.contentRaw), ["人工修正正文"])
    }

    @MainActor func testSuccessiveScreensExposeStitchedArchiveToThePanel() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x73, count: 32)))
        let layout = ChatLayout(headerRegion: CGRect(x: 0, y: 0.8, width: 1, height: 0.2),
            messageRegion: CGRect(x: 0, y: 0.2, width: 1, height: 0.6),
            composerRegion: CGRect(x: 0, y: 0, width: 1, height: 0.2), confidence: 1)
        var captures = 0
        var recognizedPages = 0
        let manager = ContextManager(
            capture: { _ in
                captures += 1
                return CapturedWindow(image: OCRFixture.image(text: "page \(captures)"), timestamp: Date())
            }, detectLayout: { _ in layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            processMessagePage: { _ in
                recognizedPages += 1
                return MessagePageResult(textBlocks: [Self.block("第\(recognizedPages)屏", x: 0.15, y: 0.3, width: 0.3)],
                    items: [.init(bounds: CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.25),
                                  kind: .textMessage, confidence: 0.8, source: .localLayout)],
                    coverage: .partial)
            }, openArchive: { archive },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        XCTAssertEqual(manager.viewportRevision, 1)
        manager.noteViewportDirection(.newer)
        let secondRecognition = manager.start(target)
        XCTAssertEqual(manager.visibleArchiveMessages.map(\.contentRaw), ["第1屏"])
        await secondRecognition?.value
        XCTAssertEqual(manager.viewportRevision, 2)

        XCTAssertEqual(manager.result?.messages.map(\.content), ["第2屏"])
        XCTAssertEqual(manager.archivedMessages.map(\.contentRaw), ["第1屏", "第2屏"])
        let pageSyncID = try XCTUnwrap(manager.currentPageReport?.syncID)
        let olderID = try XCTUnwrap(manager.archivedMessages.first?.id)
        manager.updateArchivedMessage(id: olderID, field: .content, value: "修正第1屏")
        XCTAssertEqual(manager.archivedMessages.map(\.contentRaw), ["修正第1屏", "第2屏"])
        XCTAssertEqual(manager.result?.messages.map(\.content), ["第2屏"])
        XCTAssertEqual(manager.currentPageReport?.syncID, pageSyncID)
        let currentID = try XCTUnwrap(manager.archivedMessages.last?.id)
        manager.updateArchivedMessage(id: currentID, field: .content, value: "修正第2屏")
        XCTAssertEqual(manager.result?.messages.map(\.content), ["修正第2屏"])
        XCTAssertNotEqual(manager.currentPageReport?.syncID, pageSyncID)
        manager.clear()
        XCTAssertTrue(manager.archivedMessages.isEmpty)
    }

    @MainActor func testOverlappingScrollCaptureDoesNotSaveLongMessageTwice() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try ArchiveRepository(store: ArchiveStore(
            url: directory.appendingPathComponent("archive.sqlite"), key: Data(repeating: 0x74, count: 32)))
        var captures = 0
        let manager = ContextManager(
            capture: { _ in
                captures += 1
                let bitmap = CGContext(data: nil, width: 900, height: 400, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                bitmap.setFillColor(CGColor(gray: captures == 1 ? 0.2 : 0.8, alpha: 1))
                bitmap.fill(CGRect(x: 0, y: 0, width: 900, height: 400))
                return CapturedWindow(image: bitmap.makeImage()!, timestamp: Date())
            }, detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            processMessagePage: { _ in
                let body = captures == 1
                    ? "各位家长请注意今晚排练时间，衣服鞋子准备好后拍照上传小管家。"
                    : "各位家长请注意今晚排练时间，衣服鞋子准备好后拍照上传小管家"
                return MessagePageResult(textBlocks: [Self.block(body, x: 0.15, y: 0.3, width: 0.6)],
                    items: [.init(bounds: CGRect(x: 0.1, y: 0.2, width: 0.75, height: 0.3),
                                  kind: .textMessage, confidence: 0.8, source: .localLayout)],
                    coverage: .partial)
            }, openArchive: { archive },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        await manager.start(target)?.value

        XCTAssertEqual(manager.archivedMessages.count, 1)
        XCTAssertEqual(manager.currentMessageArchiveIDs.count, 1)
        XCTAssertEqual(Set(manager.currentMessageArchiveIDs.values), Set(manager.archivedMessages.map(\.id)))
    }

    @MainActor func testClippedSingleTextMessageScrollsAndStitchesVisiblePages() async throws {
        let first = "开头说明。各位家长请注意今晚的排练时间和准备事项，孩子们已经取得很大进步。"
        let second = "今晚的排练时间和准备事项，孩子们已经取得很大进步。明天请带齐衣服和鞋子。"
        var captures = 0, pages = 0, scrolls = 0
        let manager = ContextManager(
            capture: { _ in
                captures += 1
                return CapturedWindow(image: OCRFixture.image(), timestamp: Date())
            }, detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            processMessagePage: { _ in
                pages += 1
                let clipped = pages == 1
                return MessagePageResult(textBlocks: [Self.block(clipped ? first : second,
                    x: 0.15, y: 0.3, width: 0.6)], items: [
                    .init(bounds: CGRect(x: 0.1, y: clipped ? 0 : 0.1,
                                         width: 0.75, height: clipped ? 0.9 : 0.8),
                          kind: .textMessage, confidence: 0.8, source: .localLayout)
                ], coverage: .partial)
            }, scrollVisibleWindow: { _, _ in scrolls += 1; return true },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value

        XCTAssertEqual(captures, 2)
        XCTAssertEqual(scrolls, 1)
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.result?.messages.count, 1)
        XCTAssertEqual(manager.result?.content,
            "开头说明。各位家长请注意今晚的排练时间和准备事项，孩子们已经取得很大进步。明天请带齐衣服和鞋子。")
    }

    @MainActor func testAutoScrollStopsBeforeUsingAnotherConversation() async throws {
        var headers = 0, pages = 0, scrolls = 0
        let original = "各位家长请注意今晚的排练时间和准备事项，孩子们已经取得很大进步。"
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                headers += 1
                return [Self.block(headers == 1 ? "项目群（8）" : "其他群（9）", x: 0, y: 0, width: 1)]
            }, processMessagePage: { _ in
                pages += 1
                return MessagePageResult(textBlocks: [Self.block(original, x: 0.15, y: 0.3, width: 0.6)],
                    items: [.init(bounds: CGRect(x: 0.1, y: 0, width: 0.75, height: 0.9),
                                  kind: .textMessage, confidence: 0.8, source: .localLayout)],
                    coverage: .partial)
            }, scrollVisibleWindow: { _, _ in scrolls += 1; return true },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value

        XCTAssertEqual(headers, 2)
        XCTAssertEqual(pages, 1)
        XCTAssertEqual(scrolls, 1)
        XCTAssertEqual(manager.result?.content, original)
    }

    @MainActor func testAutoScrollDoesNotRunWhenVisiblePageHasMoreThanOneRegion() async throws {
        var scrolls = 0
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            processMessagePage: { _ in
                MessagePageResult(textBlocks: [Self.block("可见正文", x: 0.15, y: 0.3, width: 0.6)],
                    items: [.init(bounds: CGRect(x: 0.1, y: 0, width: 0.75, height: 0.9),
                                  kind: .textMessage, confidence: 0.8, source: .localLayout),
                            .init(bounds: CGRect(x: 0.1, y: 0.91, width: 0.2, height: 0.08),
                                  kind: .image, confidence: 0.8, source: .localLayout)],
                    coverage: .partial)
            }, scrollVisibleWindow: { _, _ in scrolls += 1; return true },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value

        XCTAssertEqual(scrolls, 0)
        XCTAssertEqual(manager.result?.content, "可见正文")
    }

    @MainActor func testDefaultMessageProcessingIsReadyButPartialWithoutBodyOCR() async throws {
        var headerCalls = 0
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                headerCalls += 1
                return [RecognizedBlock(text: "项目群（8）", confidence: 1, bounds: .zero)]
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value

        XCTAssertEqual(headerCalls, 1, "Only the header can invoke the injected OCR closure")
        XCTAssertEqual(manager.state, .ready)
        let result = try XCTUnwrap(manager.result)
        XCTAssertEqual(result.session?.displayName, "项目群")
        XCTAssertEqual(result.recognitionCoverage, .partial)
        XCTAssertEqual(result.classifications.map(\.kind), [.unknown])
        XCTAssertEqual(result.classifications.map(\.source), [.unavailable])
        XCTAssertEqual(result.blocks, [])
        XCTAssertEqual(result.messages, [])
        XCTAssertEqual(result.content, "")
    }

    @MainActor func testHumanConfirmedTextRegionRunsOfflineOCROnlyForSelectedCrop() async throws {
        let image = OCRFixture.image()
        var recognizedDimensions: [(Int, Int)] = []
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date(timeIntervalSince1970: 456)) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            recognizeText: { crop in
                recognizedDimensions.append((crop.width, crop.height))
                return [Self.block("确认后的正文", x: 0.1, y: 0.2, width: 0.6)]
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        let selected = CGRect(x: 0.1, y: 0.2, width: 0.35, height: 0.25)
        await manager.confirmMessageRegion(selected, as: .textMessage)

        XCTAssertEqual(recognizedDimensions.count, 1)
        XCTAssertLessThan(recognizedDimensions[0].0, image.width)
        XCTAssertLessThan(recognizedDimensions[0].1, image.height)
        XCTAssertEqual(manager.result?.content, "确认后的正文")
        XCTAssertEqual(manager.result?.classifications.map(\.kind), [.textMessage])
        XCTAssertEqual(manager.result?.classifications.first?.source, .humanConfirmed)
        XCTAssertEqual(manager.result?.recognitionCoverage, .partial)
    }

    @MainActor func testEmptyManualTextOCRLeavesPageUnchangedSoSelectionCanRetry() async throws {
        var calls = 0
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            recognizeText: { _ in
                calls += 1
                return calls == 1 ? [] : [Self.block("重试后识别到的正文", x: 0.1, y: 0.2, width: 0.6)]
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        await manager.start(target)?.value
        let selected = CGRect(x: 0.1, y: 0.2, width: 0.35, height: 0.25)
        let initial = manager.result

        let first = await manager.confirmMessageRegion(selected, as: .textMessage)
        XCTAssertFalse(first)
        XCTAssertEqual(manager.result?.messages, initial?.messages)
        XCTAssertEqual(manager.result?.classifications, initial?.classifications)

        let second = await manager.confirmMessageRegion(selected, as: .textMessage)
        XCTAssertTrue(second)
        XCTAssertEqual(manager.result?.content, "重试后识别到的正文")
    }

    @MainActor func testHumanConfirmedSingleBubbleKeepsTimeLikeTextAsMessageBody() async throws {
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date(timeIntervalSince1970: 456)) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            recognizeText: { _ in [Self.block("14:28", x: 0.45, y: 0.4, width: 0.1)] },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        await manager.start(target)?.value

        let confirmed = await manager.confirmMessageRegion(
            CGRect(x: 0.35, y: 0.3, width: 0.3, height: 0.2), as: .textMessage)

        XCTAssertTrue(confirmed)
        XCTAssertEqual(manager.result?.messages.map(\.content), ["14:28"])
    }

    @MainActor func testManualTextConfirmationKeepsPreviouslyRecognizedMessageIdentity() async throws {
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: OCRFixture.image(), timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            recognizeText: { _ in [Self.block("新确认的消息", x: 0.6, y: 0.4, width: 0.3)] },
            processMessagePage: { _ in MessagePageResult(
                textBlocks: [Self.block("之前的消息", x: 0.1, y: 0.3, width: 0.3)],
                items: [.init(bounds: CGRect(x: 0, y: 0, width: 1, height: 1), kind: .unknown,
                              confidence: nil, source: .unavailable)], coverage: .partial) },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        await manager.start(target)?.value
        let previousID = try XCTUnwrap(manager.result?.messages.first?.id)

        let confirmed = await manager.confirmMessageRegion(
            CGRect(x: 0.55, y: 0.6, width: 0.4, height: 0.2), as: .textMessage)

        XCTAssertTrue(confirmed)
        XCTAssertEqual(manager.result?.messages.map(\.content), ["之前的消息", "新确认的消息"])
        XCTAssertEqual(manager.result?.messages.first?.id, previousID)
        XCTAssertEqual(manager.result?.messages.map(\.sourceBlockIndexes), [[1], [0]])
        XCTAssertEqual(manager.result?.blocks.map(\.text), ["新确认的消息", "之前的消息"])
    }

    @MainActor func testConfirmedQuotedOrMergedRegionNeverRunsBodyOCR() async throws {
        let image = OCRFixture.image()
        var bodyOCRCalls = 0
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0, y: 0, width: 1)] },
            recognizeText: { _ in bodyOCRCalls += 1; return [] },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))

        await manager.start(target)?.value
        let region = CGRect(x: 0.1, y: 0.2, width: 0.35, height: 0.25)
        let quotedConfirmed = await manager.confirmMessageRegion(region, as: .quotedMessage)
        let mergedConfirmed = await manager.confirmMessageRegion(region, as: .mergedChatRecord)
        XCTAssertTrue(quotedConfirmed)
        XCTAssertTrue(mergedConfirmed)

        XCTAssertEqual(bodyOCRCalls, 0)
        XCTAssertEqual(manager.result?.classifications.map(\.kind), [.quotedMessage, .mergedChatRecord])
    }

    @MainActor func testSeparatesHeaderAndMessagesThenCreatesSessionAutomatically() async throws {
        let image = OCRFixture.image()
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        var recognizedSizes: [(Int, Int)] = []
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date(timeIntervalSince1970: 123)) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { cropped in
                recognizedSizes.append((cropped.width, cropped.height))
                return [RecognizedBlock(text: "供应商合作群（23）", confidence: 0.95, bounds: .zero)]
            },
            processMessagePage: { cropped in
                recognizedSizes.append((cropped.width, cropped.height))
                return Self.page([RecognizedBlock(text: "只属于聊天正文", confidence: 0.93, bounds: .zero)])
            },
            registry: registry
        )

        await manager.start(target)?.value
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(recognizedSizes.count, 2)
        XCTAssertNotEqual(recognizedSizes[0].1, recognizedSizes[1].1)
        XCTAssertFalse(manager.requiresUserAction)
        XCTAssertEqual(manager.result?.session?.type, .group)
        XCTAssertEqual(manager.result?.session?.displayName, "供应商合作群")
        XCTAssertEqual(manager.result?.content, "只属于聊天正文")
        XCTAssertFalse(manager.result?.content.contains("供应商合作群") ?? true)
    }

    @MainActor func testRecognitionPublishesStructuredMessagesAndCompatibleContent() async throws {
        let image = OCRFixture.image()
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date(timeIntervalSince1970: 123)) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目群（8）", confidence: 0.95, bounds: .zero)]
            },
            processMessagePage: { _ in
                Self.page([
                    Self.block("14:28", x: 0.45, y: 0.90, width: 0.10),
                    Self.block("张总", x: 0.07, y: 0.80, width: 0.12, height: 0.025),
                    Self.block("能周五交付吗？", x: 0.08, y: 0.74, width: 0.38),
                    Self.block("我确认一下", x: 0.62, y: 0.60, width: 0.28)
                ])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )

        await manager.start(target)?.value

        let result = try XCTUnwrap(manager.result)
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(result.messages.map(\.content), ["能周五交付吗？", "我确认一下"])
        XCTAssertEqual(result.messages.map(\.direction), [.incoming, .outgoing])
        XCTAssertEqual(result.content, "能周五交付吗？\n我确认一下")
        XCTAssertFalse(result.content.contains("14:28"))
        XCTAssertFalse(result.content.contains("张总"))
    }

    @MainActor func testRecognitionUsesCapturedBubbleToKeepParagraphsTogether() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1000, height: 1000,
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
        context.setFillColor(CGColor(gray: 0.93, alpha: 1))
        context.fill(CGRect(x: 120, y: 244, width: 680, height: 272))
        let image = try XCTUnwrap(context.makeImage())
        let layout = ChatLayout(headerRegion: CGRect(x: 0, y: 0.9, width: 1, height: 0.1),
                                messageRegion: CGRect(x: 0, y: 0.1, width: 1, height: 0.8),
                                composerRegion: CGRect(x: 0, y: 0, width: 1, height: 0.1),
                                confidence: 1)
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date(timeIntervalSince1970: 123)) },
            detectLayout: { _ in layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0.05, y: 0.4, width: 0.2)] },
            processMessagePage: { _ in
                Self.page([Self.block("群友", x: 0.12, y: 0.49, width: 0.1, height: 0.025),
                        Self.block("第一段", x: 0.14, y: 0.42, width: 0.3),
                        Self.block("第二段", x: 0.14, y: 0.31, width: 0.3)])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )

        await manager.start(target)?.value

        XCTAssertEqual(manager.result?.messages.map(\.content), ["第一段\n第二段"])
        XCTAssertEqual(manager.result?.messages.first?.sender.value, "群友")
    }

    @MainActor func testUnreliableLayoutUsesDefaultCropWithoutConfirmation() async {
        let image = OCRFixture.image()
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in nil },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目群（8）", confidence: 0.9, bounds: .zero)]
            },
            processMessagePage: { _ in
                Self.page([RecognizedBlock(text: "正文", confidence: 0.9, bounds: .zero)])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )

        await manager.start(target)?.value
        XCTAssertEqual(manager.state, .ready)
        XCTAssertFalse(manager.requiresUserAction)
        XCTAssertEqual(manager.result?.session?.displayName, "项目群")
        XCTAssertEqual(manager.result?.content, "正文")
    }

    @MainActor func testSavedCalibrationIsUsedWhenDetectionUnavailable() async throws {
        let image = OCRFixture.image()
        var call = 0
        let calibrationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("layouts.json")
        let calibrations = LayoutCalibrationStore(fileURL: calibrationURL)
        try calibrations.save(.manualSuggestion, for: target.bundleID)
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in nil },
            recognizeHeader: { _ in
                call += 1
                return [RecognizedBlock(text: "项目群（8）", confidence: 0.9, bounds: .zero)]
            },
            processMessagePage: { _ in
                call += 1
                return Self.page([RecognizedBlock(text: "正文", confidence: 0.9, bounds: .zero)])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()),
            calibrations: calibrations
        )

        await manager.start(target)?.value
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(call, 2)
        XCTAssertNil(manager.pendingCalibration)
        XCTAssertEqual(try? calibrations.layout(for: target.bundleID), .manualSuggestion)
        XCTAssertEqual(manager.result?.session?.displayName, "项目群")
        XCTAssertEqual(manager.result?.content, "正文")
        XCTAssertFalse(manager.requiresUserAction)
    }

    @MainActor func testDuplicateNameUsesMostRecentlyUpdatedSession() async throws {
        let image = OCRFixture.image()
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        let old = try registry.create(displayName: "项目群", type: .group, externalID: "A",
                                      now: Date(timeIntervalSince1970: 1))
        let recent = try registry.create(displayName: "项目群", type: .group, externalID: "B",
                                         now: Date(timeIntervalSince1970: 2))
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目群（8）", confidence: 0.9, bounds: .zero)]
            }, registry: registry
        )

        await manager.start(target)?.value
        XCTAssertNotEqual(old.localSessionID, recent.localSessionID)
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.result?.session?.localSessionID, recent.localSessionID)
        XCTAssertFalse(manager.requiresUserAction)
    }

    @MainActor func testUnknownTitleCreatesUnknownSessionInsteadOfReusingOtherTypes() async throws {
        let image = OCRFixture.image()
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        let group = try registry.create(displayName: "项目", type: .group, externalID: "Group")
        let direct = try registry.create(displayName: "项目", type: .direct, externalID: "Direct")
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目", confidence: 1, bounds: .zero)]
            }, registry: registry)

        await manager.start(target)?.value

        let session = try XCTUnwrap(manager.result?.session)
        XCTAssertEqual(session.type, .unknown)
        XCTAssertNotEqual(session.localSessionID, group.localSessionID)
        XCTAssertNotEqual(session.localSessionID, direct.localSessionID)
        XCTAssertNil(session.externalID)
        XCTAssertEqual(try registry.records().count, 3)
    }

    @MainActor func testUnknownTitleReusesNewestExactTypeDespiteNewerOtherTypes() async throws {
        let image = OCRFixture.image()
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        _ = try registry.create(displayName: "项目", type: .unknown, externalID: "Old",
                                now: Date(timeIntervalSince1970: 1))
        let recent = try registry.create(displayName: "项目", type: .unknown, externalID: "Recent",
                                         now: Date(timeIntervalSince1970: 2))
        _ = try registry.create(displayName: "项目", type: .group, externalID: "Group",
                                now: Date(timeIntervalSince1970: 3))
        _ = try registry.create(displayName: "项目", type: .direct, externalID: "Direct",
                                now: Date(timeIntervalSince1970: 4))
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目", confidence: 1, bounds: .zero)]
            }, registry: registry)

        await manager.start(target)?.value

        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.result?.session?.type, .unknown)
        XCTAssertEqual(manager.result?.session?.localSessionID, recent.localSessionID)
        XCTAssertEqual(manager.result?.session?.externalID, "Recent")
        XCTAssertEqual(try registry.records().count, 4)
    }

    @MainActor func testGroupTitleDoesNotReuseSameNameOfAnotherType() async throws {
        let image = OCRFixture.image()
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        let group = try registry.create(displayName: "项目", type: .group, externalID: nil,
                                        now: Date(timeIntervalSince1970: 1))
        _ = try registry.create(displayName: "项目", type: .direct, externalID: nil,
                                now: Date(timeIntervalSince1970: 2))
        _ = try registry.create(displayName: "项目", type: .unknown, externalID: nil,
                                now: Date(timeIntervalSince1970: 3))
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                [RecognizedBlock(text: "项目（8）", confidence: 1, bounds: .zero)]
            }, registry: registry)

        await manager.start(target)?.value

        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.result?.session?.type, .group)
        XCTAssertEqual(manager.result?.session?.localSessionID, group.localSessionID)
        XCTAssertEqual(try registry.records().count, 3)
    }

    private static let layout = ChatLayout(
        headerRegion: CGRect(x: 0.3, y: 0.80, width: 0.7, height: 0.2),
        messageRegion: CGRect(x: 0.3, y: 0.20, width: 0.7, height: 0.60),
        composerRegion: CGRect(x: 0.3, y: 0, width: 0.7, height: 0.20),
        confidence: 1
    )

    private static func page(_ blocks: [RecognizedBlock]) -> MessagePageResult {
        MessagePageResult(textBlocks: blocks, items: [], coverage: .complete)
    }

    private static func block(_ text: String, x: CGFloat, y: CGFloat,
                              width: CGFloat, height: CGFloat = 0.04) -> RecognizedBlock {
        RecognizedBlock(text: text, confidence: 0.95,
                        bounds: CGRect(x: x, y: y, width: width, height: height))
    }

    private func temporaryRegistryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("sessions.json")
    }

    @MainActor func testStartsSynchronouslyRejectsDuplicateAndPublishesCaptureTime() async throws {
        let image = OCRFixture.image()
        let date = Date(timeIntervalSince1970: 123)
        let blocks = self.blocks
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        _ = try registry.create(displayName: "Fixture", type: .group, externalID: nil)
        let manager = ContextManager(capture: { _ in CapturedWindow(image: image, timestamp: date) },
                                     detectLayout: { _ in Self.layout }, recognizeHeader: { _ in
            [RecognizedBlock(text: "Fixture (2)", confidence: 1, bounds: .zero)]
        }, processMessagePage: { _ in Self.page(blocks) }, registry: registry)
        let task = manager.start(target)
        XCTAssertNotNil(task)
        XCTAssertEqual(manager.state, .capturing)
        XCTAssertNil(manager.start(target))
        await task?.value
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(manager.result?.timestamp, date)
        XCTAssertEqual(manager.result?.window, "Fixture")
        manager.invalidate()
        XCTAssertEqual(manager.result?.content, "Fixture", "Completed result retains its original source")
        manager.clear()
        XCTAssertNil(manager.result)
        XCTAssertEqual(manager.state, .idle)
    }

    @MainActor func testManualMessageCorrectionUpdatesOnlyRequestedFields() async throws {
        let manager = singleMessageManager()
        await manager.start(target)?.value
        let original = try XCTUnwrap(manager.result)
        let messageID = try XCTUnwrap(original.messages.first?.id)

        manager.updateMessage(id: messageID, field: .sender, value: "  李经理  ")

        var expected = original
        expected.messages[0].sender = MessageField(value: "李经理", confidence: .confirmed,
                                                   source: .manual)
        XCTAssertEqual(manager.result, expected)

        manager.updateMessage(id: messageID, field: .time, value: " 15:05\n")

        expected.messages[0].time = MessageField(value: "15:05", confidence: .confirmed,
                                                 source: .manual)
        XCTAssertEqual(manager.result, expected)
    }

    @MainActor func testManualMessageCorrectionIgnoresWhitespace() async throws {
        let manager = singleMessageManager()
        await manager.start(target)?.value
        let original = try XCTUnwrap(manager.result)
        let messageID = try XCTUnwrap(original.messages.first?.id)

        manager.updateMessage(id: messageID, field: .sender, value: " \n\t ")
        manager.updateMessage(id: messageID, field: .time, value: "   ")

        XCTAssertEqual(manager.result, original)
    }

    @MainActor func testCorrectingRecognizedBodyUpdatesVisibleTextAndCopiedContent() async throws {
        let manager = singleMessageManager()
        await manager.start(target)?.value
        let messageID = try XCTUnwrap(manager.result?.messages.first?.id)

        manager.updateMessage(id: messageID, field: .content, value: "  修正后的正文  ")

        XCTAssertEqual(manager.result?.messages.first?.content, "修正后的正文")
        XCTAssertEqual(manager.result?.content, "修正后的正文")
    }

    @MainActor func testConfirmingOneUnknownRegionKeepsOtherUnknownRegions() async throws {
        let image = OCRFixture.image()
        let first = VisibleMessageClassification(bounds: CGRect(x: 0.05, y: 0.55, width: 0.3, height: 0.3),
                                                  kind: .unknown, confidence: nil, source: .unavailable)
        let second = VisibleMessageClassification(bounds: CGRect(x: 0.55, y: 0.1, width: 0.3, height: 0.3),
                                                   kind: .unknown, confidence: nil, source: .unavailable)
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [Self.block("项目群（8）", x: 0.1, y: 0.5, width: 0.3)] },
            processMessagePage: { _ in MessagePageResult(textBlocks: [], items: [first, second], coverage: .partial) },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        await manager.start(target)?.value

        let confirmed = await manager.confirmMessageRegion(first.bounds, as: .image)
        XCTAssertTrue(confirmed)
        XCTAssertEqual(manager.result?.classifications.map(\.kind), [.unknown, .image])
        XCTAssertEqual(manager.result?.classifications.first?.bounds, second.bounds)
    }

    @MainActor func testManualMessageCorrectionIgnoresUnknownID() async throws {
        let manager = singleMessageManager()
        await manager.start(target)?.value
        let original = try XCTUnwrap(manager.result)

        manager.updateMessage(id: UUID(), field: .sender, value: "李经理")

        XCTAssertEqual(manager.result, original)
    }

    @MainActor func testNewRecognitionDiscardsManualMessageCorrectionAndReplacesVisibleResult() async throws {
        let image = OCRFixture.image()
        let replacementEntered = expectation(description: "Replacement message OCR entered")
        var replacementContinuation: CheckedContinuation<[RecognizedBlock], Never>?
        var messageCall = 0
        let manager = ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date(timeIntervalSince1970: 123)) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [RecognizedBlock(text: "张总", confidence: 0.95, bounds: .zero)] },
            processMessagePage: { _ in
                defer { messageCall += 1 }
                if messageCall == 0 {
                    return Self.page([Self.block("第一次识别", x: 0.08, y: 0.74, width: 0.38)])
                } else {
                    let blocks = await withCheckedContinuation {
                        replacementContinuation = $0
                        replacementEntered.fulfill()
                    }
                    return Self.page(blocks)
                }
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )
        await manager.start(target)?.value
        let originalID = try XCTUnwrap(manager.result?.messages.first?.id)
        manager.updateMessage(id: originalID, field: .sender, value: "李经理")
        manager.updateMessage(id: originalID, field: .time, value: "15:05")
        let corrected = try XCTUnwrap(manager.result)

        guard let replacementTask = manager.start(target) else {
            XCTFail("Missing replacement task")
            return
        }
        await fulfillment(of: [replacementEntered], timeout: 2)
        XCTAssertEqual(manager.state, .recognizingMessages)
        XCTAssertEqual(manager.result, corrected)

        replacementContinuation?.resume(returning: [
            Self.block("第二次识别", x: 0.08, y: 0.74, width: 0.38)
        ])
        await replacementTask.value

        let replacement = try XCTUnwrap(manager.result)
        let message = try XCTUnwrap(replacement.messages.first)
        XCTAssertEqual(manager.state, .ready)
        XCTAssertEqual(replacement.content, "第二次识别")
        XCTAssertNotEqual(message.id, originalID)
        XCTAssertEqual(message.sender,
                       MessageField(value: "张总", confidence: .inferred, source: .session))
        XCTAssertEqual(message.time.source, .captureTime)
        XCTAssertNotEqual(message.time.value, "15:05")
    }

    @MainActor func testPermissionFailureDoesNotCallOCR() async {
        let manager = ContextManager(capture: { _ in throw ContextFailure.permission }, recognizeHeader: { _ in
            XCTFail("OCR must not run without capture")
            return []
        })
        await manager.start(target)?.value
        XCTAssertEqual(manager.state, .failed(.permission))
        XCTAssertNil(manager.result)
    }

    @MainActor func testEmptyRecognitionIsNotSuccess() async {
        let image = OCRFixture.image()
        let manager = ContextManager(capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
                                     detectLayout: { _ in Self.layout }, recognizeHeader: { _ in
            [RecognizedBlock(text: "Fixture (2)", confidence: 1, bounds: .zero)]
        }, processMessagePage: { _ in Self.page([]) },
            registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        await manager.start(target)?.value
        XCTAssertEqual(manager.state, .failed(.empty))
        XCTAssertNil(manager.result)
    }

    @MainActor func testClearDuringSuspendedRecognitionRejectsLateResult() async {
        let image = OCRFixture.image()
        let entered = expectation(description: "OCR entered")
        var continuation: CheckedContinuation<[RecognizedBlock], Never>?
        let manager = ContextManager(capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in
                await withCheckedContinuation { continuation = $0; entered.fulfill() }
            }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))
        guard let task = manager.start(target) else { XCTFail("Missing task"); return }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(manager.state, .recognizingHeader)
        manager.clear()
        continuation?.resume(returning: blocks)
        await task.value
        XCTAssertNil(manager.result)
        XCTAssertEqual(manager.state, .idle)
    }

    @MainActor func testTargetInvalidationDuringCaptureSkipsOCR() async {
        let image = OCRFixture.image()
        let entered = expectation(description: "Capture entered")
        var continuation: CheckedContinuation<CapturedWindow, Never>?
        let manager = ContextManager(capture: { _ in
            await withCheckedContinuation { continuation = $0; entered.fulfill() }
        }, recognizeHeader: { _ in XCTFail("Stale capture must not enter OCR"); return [] })
        guard let task = manager.start(target) else { XCTFail("Missing task"); return }
        await fulfillment(of: [entered], timeout: 2)
        manager.invalidate()
        continuation?.resume(returning: CapturedWindow(image: image, timestamp: Date()))
        await task.value
        XCTAssertEqual(manager.state, .idle)
        XCTAssertNil(manager.result)
    }

    @MainActor func testNewFailedRequestRemovesOldResult() async throws {
        let image = OCRFixture.image()
        let blocks = self.blocks
        var attempts = 0
        let registry = SessionRegistry(fileURL: temporaryRegistryURL())
        _ = try registry.create(displayName: "Fixture", type: .group, externalID: nil)
        let manager = ContextManager(capture: { _ in
            attempts += 1
            if attempts == 2 { throw ContextFailure.capture }
            return CapturedWindow(image: image, timestamp: Date())
        }, detectLayout: { _ in Self.layout }, recognizeHeader: { _ in
            [RecognizedBlock(text: "Fixture (2)", confidence: 1, bounds: .zero)]
        }, processMessagePage: { _ in Self.page(blocks) }, registry: registry)
        await manager.start(target)?.value
        XCTAssertNotNil(manager.result)
        await manager.start(target)?.value
        XCTAssertNil(manager.result)
        XCTAssertEqual(manager.state, .failed(.capture))
    }

    @MainActor private func singleMessageManager() -> ContextManager {
        let image = OCRFixture.image()
        return ContextManager(
            capture: { _ in CapturedWindow(image: image, timestamp: Date(timeIntervalSince1970: 123)) },
            detectLayout: { _ in Self.layout },
            recognizeHeader: { _ in [RecognizedBlock(text: "张总", confidence: 0.95, bounds: .zero)] },
            processMessagePage: { _ in
                Self.page([Self.block("待确认消息", x: 0.08, y: 0.74, width: 0.38)])
            },
            registry: SessionRegistry(fileURL: temporaryRegistryURL())
        )
    }
}
