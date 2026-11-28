# Visible Message Media Classification Stage 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a fail-closed visible-message classification boundary, encrypted human-confirmed sample collection, and a developer-only SmolVLM2 benchmark without making the VLM an App runtime dependency.

**Architecture:** Production capture passes through a small classification contract before any message-body OCR. Stage 1 has no trusted automatic text classifier, so its production default is `unknown` and publishes partial coverage without OCRing the page; tests may inject explicitly approved text regions. A separate opt-in sample collector stores independently human-confirmed crops in SQLCipher; only afterward does a developer CLI download a pinned sub-500 MB SmolVLM2 bundle, emit independent predictions, and measure them against confirmed labels.

**Tech Stack:** Swift 5.9, SwiftUI/AppKit, Vision, ScreenCaptureKit, SQLCipher.swift 4.19.0, Keychain, XCTest; developer-only POSIX shell, `curl`, `shasum`, and official llama.cpp macOS arm64 binaries.

## Global Constraints

- Keep the WeChat boundary: no process injection, Hook, client modification, database/cache/internal protocol access, or Accessibility chat-body reads.
- Categories are exactly `text_message`, `image`, `video`, `file`, `link_card`, `mini_program`, `sticker`, `voice`, `system_message`, `merged_chat_record`, `quoted_message`, and `unknown`. The two composite categories never authorize body OCR.
- Only an approved `text_message` may enter message-body OCR, text sync, or Jev/GPT text context; every other kind has an empty archived body.
- SmolVLM2 is developer-only and may suggest labels but never authorizes OCR or becomes an App package/runtime dependency.
- The combined Stage 1 download budget is 500,000,000 bytes, including the runtime archive, model, and projector; verify length and SHA-256 before use.
- Persist no full screenshot. Store a crop only after the user opts in and confirms its label; keep it encrypted and support single/all deletion.
- Implement each behavior test-first, change only named files, and preserve old encrypted archives through a backed-up migration.
- Stage 2 MobileNetV3/Core ML training and deployment are excluded from this plan and require the Stage 1 benchmark evidence.

## File Structure

- Create `AISecretary/Media/VisibleMessageClassification.swift`: ten-category domain model, classification evidence, and OCR authorization policy.
- Create `AISecretary/Media/MessagePageProcessor.swift`: fail-closed page result and injected approved-text processing seam.
- Create `AISecretary/Media/MediaSample.swift`: confirmed sample value type and crop encoding.
- Create `AISecretary/Media/MediaSampleCollector.swift`: opt-in, in-memory capture/crop state, confirm/save/delete operations.
- Create `AISecretary/App/MediaSampleView.swift`: local crop/label confirmation and sample deletion UI.
- Modify `AISecretary/Archive/ArchivedMessage.swift`: exact category values plus legacy decoding aliases.
- Modify `AISecretary/Archive/ArchiveStore.swift`: schema version range, BLOB support prerequisite, and secure deletion.
- Modify `AISecretary/Archive/ArchiveRepository.swift`: v3/v4 migrations, content invariant, and encrypted sample CRUD.
- Modify `AISecretary/Context/ContextManager.swift`: separate header OCR from the message page processor.
- Modify `AISecretary/Context/WorkContext.swift`: publish classifications and partial/complete recognition coverage.
- Modify `AISecretary/AI/AIContextSelector.swift`: exclude non-text bodies and expose only type labels.
- Modify `AISecretary/App/CopilotModel.swift`, `AISecretary/App/AISettingsView.swift`, and `AISecretary/App/SecretaryView.swift`: own and present opt-in sample collection and partial-state copy.
- Create `Tools/MediaBenchmark/model-manifest.json`, `download-assets.sh`, `classify.sh`, `main.swift`, and `evaluate.swift`: pinned, bounded developer benchmark.
- Modify `Package.swift`: add a developer-only `MediaBenchmark` executable target; do not add it as an `AISecretary` dependency.
- Create focused XCTest files named in the tasks below; update fixtures that still use legacy enum spellings.

---

### Task 1: Exact message kinds and backward-compatible encrypted migration

**Files:**
- Modify: `AISecretary/Archive/ArchivedMessage.swift`
- Modify: `AISecretary/Archive/ArchiveStore.swift`
- Modify: `AISecretary/Archive/ArchiveRepository.swift`
- Modify: `AISecretary/AI/AIContextSelector.swift`
- Modify: `Tests/CopilotRuntimeTests/ArchiveRepositoryTests.swift`
- Modify: `Tests/CopilotRuntimeTests/AIContextSelectorTests.swift`
- Modify: `Tests/CopilotRuntimeTests/PageStitcherTests.swift`
- Modify: `Tests/CopilotRuntimeTests/SpeakingRoundBuilderTests.swift`
- Modify: remaining test fixtures returned by `rg -l '\.(text|link|unknownMedia)\b|"(text|link|unknownMedia)"' Tests`

**Interfaces:**
- Produces: `MessageKind(rawValue:)`, `MessageKind.rawValue`, `MessageKind.displayLabel`, and `MessageKind.allowsTextBody`.
- Enforces: `ArchiveRepository.insertSyncCandidates` rejects a non-text record whose `contentRaw` is non-empty with `ArchiveRepositoryError.mediaContentForbidden`.

- [ ] **Step 1: Write the failing enum and migration tests**

Add tests that require the exact current values and legacy aliases:

```swift
func testMessageKindIncludesCompositeMessageTypesAndDecodesLegacyArchiveValues() throws {
    XCTAssertEqual(MessageKind.allCases.map(\.rawValue), [
        "text_message", "image", "video", "file", "link_card",
        "mini_program", "sticker", "voice", "system_message",
        "merged_chat_record", "quoted_message", "unknown"
    ])
    XCTAssertEqual(MessageKind(rawValue: "text"), .textMessage)
    XCTAssertEqual(MessageKind(rawValue: "link"), .linkCard)
    XCTAssertEqual(MessageKind(rawValue: "unknownMedia"), .unknown)
}

func testNonTextBodyIsRejectedBeforeArchiveWrite() throws {
    let repository = try fixture().repository
    let media = fixtureMessage(kind: .image, content: "海报内部 OCR")
    XCTAssertThrowsError(try repository.insertPage([media], sessionID: media.sessionID, syncID: UUID())) {
        XCTAssertEqual($0 as? ArchiveRepositoryError, .mediaContentForbidden)
    }
}
```

Create a real v2 encrypted fixture with legacy `text`, `link`, and `unknownMedia` rows, reopen it, and assert v3 maps them to `.textMessage`, `.linkCard`, `.unknown`; assert non-text `content_raw` is empty and the encrypted migration backup remains readable.

- [ ] **Step 2: Run the focused tests and verify RED**

Run: `swift test --filter ArchiveRepositoryTests && swift test --filter AIContextSelectorTests`

Expected: FAIL because there are five old cases, schema version 3 is unsupported, and media bodies are accepted.

- [ ] **Step 3: Implement the exact domain model**

Use a non-raw enum so old persisted values can be accepted without preserving legacy cases:

```swift
enum MessageKind: Codable, Equatable, CaseIterable {
    case textMessage, image, video, file, linkCard, miniProgram, sticker, voice, systemMessage, unknown

    init?(rawValue: String) {
        switch rawValue {
        case "text_message", "text": self = .textMessage
        case "image": self = .image
        case "video": self = .video
        case "file": self = .file
        case "link_card", "link": self = .linkCard
        case "mini_program": self = .miniProgram
        case "sticker": self = .sticker
        case "voice": self = .voice
        case "system_message": self = .systemMessage
        case "unknown", "unknownMedia": self = .unknown
        default: return nil
        }
    }

    var rawValue: String {
        switch self {
        case .textMessage: "text_message"
        case .image: "image"
        case .video: "video"
        case .file: "file"
        case .linkCard: "link_card"
        case .miniProgram: "mini_program"
        case .sticker: "sticker"
        case .voice: "voice"
        case .systemMessage: "system_message"
        case .unknown: "unknown"
        }
    }
    var allowsTextBody: Bool { self == .textMessage }
    var displayLabel: String {
        switch self {
        case .textMessage: "正文"
        case .image: "图片"
        case .video: "视频"
        case .file: "文件"
        case .linkCard: "链接卡片"
        case .miniProgram: "小程序"
        case .sticker: "表情"
        case .voice: "语音"
        case .systemMessage: "系统消息"
        case .unknown: "未知"
        }
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let kind = Self(rawValue: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown message kind")
        }
        self = kind
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
```

Raise `ArchiveStore.migrate`'s accepted version range to 3. Add repository migration 3:

```sql
UPDATE message SET kind = CASE kind
  WHEN 'text' THEN 'text_message'
  WHEN 'link' THEN 'link_card'
  WHEN 'unknownMedia' THEN 'unknown'
  ELSE kind END;
UPDATE message SET content_raw = '' WHERE kind <> 'text_message';
```

Validate all stored kinds after migration with a `SELECT ... WHERE kind NOT IN (...) LIMIT 1`. Reject non-empty non-text bodies before opening the insert transaction. Update `AIContextSelector.format` to use `displayLabel` and never read `contentRaw` unless `allowsTextBody`.

- [ ] **Step 4: Update all fixtures to current names and run GREEN**

Run: `swift test --filter ArchiveRepositoryTests && swift test --filter AIContextSelectorTests && swift test --filter PageStitcherTests && swift test --filter SpeakingRoundBuilderTests`

Expected: PASS, including encrypted reopen and legacy migration tests.

- [ ] **Step 5: Commit**

```bash
git add AISecretary/Archive AISecretary/AI/AIContextSelector.swift Tests/CopilotRuntimeTests
git commit -m "feat: enforce exact visible message kinds"
```

### Task 2: Fail-closed classification contract before message OCR

**Files:**
- Create: `AISecretary/Media/VisibleMessageClassification.swift`
- Create: `AISecretary/Media/MessagePageProcessor.swift`
- Modify: `AISecretary/Context/ContextManager.swift`
- Modify: `AISecretary/Context/WorkContext.swift`
- Modify: `AISecretary/App/SecretaryView.swift`
- Modify: `Tests/CopilotRuntimeTests/ContextManagerTests.swift`
- Modify: `Tests/CopilotRuntimeTests/ContextTests.swift`
- Create: `Tests/CopilotRuntimeTests/MessagePageProcessorTests.swift`

**Interfaces:**
- Produces: `ClassificationSource`, `VisibleMessageClassification`, `MessagePageResult`, `MessagePageProcessing`.
- `ContextManager.init` consumes separate `recognizeHeader` and `processMessagePage` closures.
- Production default: `MessagePageProcessor.failClosed`; no body OCR closure is available on that path.

- [ ] **Step 1: Write RED tests proving unknown and VLM suggestions cannot reach OCR**

Use a spy closure that increments only when authorized:

```swift
func testOnlyApprovedTextRegionCanInvokeBodyOCR() async throws {
    var calls = 0
    let processor = MessagePageProcessor(recognize: { _ in calls += 1; return [block("正文")] })
    for source in [ClassificationSource.offlineVLM, .unavailable] {
        let result = try await processor.process(image, regions: [
            .init(bounds: unitRect, kind: .textMessage, confidence: 1, source: source)
        ])
        XCTAssertEqual(result.textBlocks, [])
    }
    XCTAssertEqual(calls, 0)
}
```

Add cases for all eleven non-text/unknown kinds, malformed/out-of-bounds crops, and an explicitly human-confirmed text region. Add a `ContextManager` test asserting its production default reaches `.ready`, reports `.partial`, shows one `unknown` item, and never calls body OCR; header OCR must still run once.

- [ ] **Step 2: Run tests and verify RED**

Run: `swift test --filter MessagePageProcessorTests && swift test --filter ContextManagerTests`

Expected: FAIL because the classification contract and split OCR entry points do not exist.

- [ ] **Step 3: Implement the policy and processor**

Use these exact shapes:

```swift
enum ClassificationSource: String, Codable, Equatable {
    case offlineVLM, humanConfirmed, coreML, unavailable
}

struct VisibleMessageClassification: Codable, Equatable, Identifiable {
    let id: UUID
    let bounds: CGRect
    let kind: MessageKind
    let confidence: Float?
    let source: ClassificationSource

    var authorizesTextOCR: Bool {
        kind == .textMessage && (source == .humanConfirmed || source == .coreML)
    }
}

struct MessagePageResult: Equatable {
    let textBlocks: [RecognizedBlock]
    let items: [VisibleMessageClassification]
    let coverage: SyncCoverage
}

typealias MessagePageProcessing = (CGImage) async throws -> MessagePageResult
```

`MessagePageProcessor.failClosed` returns one full-page `.unknown/.unavailable`, no text blocks, and `.partial`. The injected processor crops only `authorizesTextOCR` regions, runs OCR on each crop, remaps normalized block coordinates into page coordinates, and returns partial coverage if any region is unknown, invalid, or non-text. Do not use Vision OCR to discover regions.

Split `ContextManager`'s initializer into `recognizeHeader` and `processMessagePage`. Replace the raw body call with `processMessagePage(messageImage)`. A page with zero text but one classification is a valid partial result, not `.empty`. Add `classifications` and `recognitionCoverage` to `WorkContext`, with legacy JSON defaults `[]` and `.partial`.

- [ ] **Step 4: Make partial state visible**

When `recognitionCoverage == .partial`, render `部分识别 · 媒体或未知内容未读取` rather than `文字已识别`. Display type-only rows from `WorkContext.classifications` only when they are non-text; never display or copy an internal media OCR string.

- [ ] **Step 5: Run GREEN and regression tests**

Run: `swift test --filter MessagePageProcessorTests && swift test --filter ContextManagerTests && swift test --filter ContextTests && swift test --filter SecretaryStatusTests`

Expected: PASS; tests explicitly prove VLM/unknown/non-text never invoke body OCR.

- [ ] **Step 6: Commit**

```bash
git add AISecretary/Media AISecretary/Context AISecretary/App/SecretaryView.swift Tests/CopilotRuntimeTests
git commit -m "feat: gate message OCR behind trusted classification"
```

### Task 3: Encrypted confirmed-sample repository and deletion

**Files:**
- Create: `AISecretary/Media/MediaSample.swift`
- Modify: `AISecretary/Archive/ArchiveStore.swift`
- Modify: `AISecretary/Archive/ArchiveRepository.swift`
- Create: `Tests/CopilotRuntimeTests/MediaSampleRepositoryTests.swift`

**Interfaces:**
- Produces: `ConfirmedMediaSample`, `ArchiveRepository.saveMediaSample`, `mediaSamples`, `recordMediaSampleSuggestion`, `deleteMediaSample`, and `deleteAllMediaSamples`.
- Consumes: only human-confirmed PNG crop bytes and exact `MessageKind`; `.unknown` is allowed as a rejection sample.

- [ ] **Step 1: Write encrypted persistence and deletion RED tests**

```swift
func testConfirmedCropSurvivesEncryptedReopenAndCannotBeFoundInFileBytes() throws {
    let sample = ConfirmedMediaSample.fixture(label: .linkCard, png: Data("private crop".utf8))
    try repository.saveMediaSample(sample)
    store.close()
    XCTAssertNil(try Data(contentsOf: url).range(of: sample.pngData))
    XCTAssertEqual(try reopenedRepository().mediaSamples(), [sample])
}

func testSingleAndAllDeletionRemoveImageAndMetadata() throws {
    try repository.saveMediaSample(first)
    try repository.saveMediaSample(second)
    try repository.deleteMediaSample(first.id)
    XCTAssertEqual(try repository.mediaSamples().map(\.id), [second.id])
    try repository.deleteAllMediaSamples()
    XCTAssertEqual(try repository.mediaSamples(), [])
}
```

Also reject an empty crop, an invalid normalized rect, a non-human label source, duplicate UUID, and a sample exceeding 8 MB. Assert `recordMediaSampleSuggestion` changes only the optional model/prediction fields and never overwrites the human-confirmed `kind` or crop bytes.

- [ ] **Step 2: Run tests and verify RED**

Run: `swift test --filter MediaSampleRepositoryTests`

Expected: FAIL because the value type, schema, BLOB binding, and CRUD do not exist.

- [ ] **Step 3: Implement schema v4 and sample type**

Define:

```swift
struct ConfirmedMediaSample: Equatable, Identifiable {
    let id: UUID
    let kind: MessageKind
    let pngData: Data
    let cropBounds: CGRect
    let capturedAt: Date
    let confirmedAt: Date
    let suggestionModel: String?
    let suggestionKind: MessageKind?
    let suggestionConfidence: Float?
}
```

Migration v4 creates `media_sample` with BLOB image data, four REAL crop columns, timestamps, and optional suggestion fields. Add `.blob(Data)` binding and `Statement.blob(_:)`. Set `PRAGMA secure_delete = ON` after opening the encrypted database. Reject invalid samples before a transaction. `recordMediaSampleSuggestion` updates only `suggestion_model`, `suggestion_kind`, and `suggestion_confidence`; it accepts only source `offlineVLM` and stores no generated explanation. Run `VACUUM` after `deleteAllMediaSamples` only after the delete commits.

- [ ] **Step 4: Run GREEN and archive regressions**

Run: `swift test --filter MediaSampleRepositoryTests && swift test --filter ArchiveStoreTests && swift test --filter ArchiveRepositoryTests && swift test --filter AIAnalysisArchiveTests`

Expected: PASS; migration backups are still encrypted and the database file contains no crop plaintext.

- [ ] **Step 5: Commit**

```bash
git add AISecretary/Media/MediaSample.swift AISecretary/Archive Tests/CopilotRuntimeTests
git commit -m "feat: store confirmed media samples encrypted"
```

### Task 4: Opt-in crop confirmation UI

**Files:**
- Create: `AISecretary/Media/MediaSampleCollector.swift`
- Create: `AISecretary/App/MediaSampleView.swift`
- Modify: `AISecretary/App/AISettingsView.swift`
- Modify: `AISecretary/App/CopilotModel.swift`
- Modify: `Tests/CopilotRuntimeTests/AISettingsTests.swift`
- Create: `Tests/CopilotRuntimeTests/MediaSampleCollectorTests.swift`

**Interfaces:**
- Produces: `MediaSampleCollector.isEnabled`, `captureCurrent(_:)`, `selection`, `confirm(kind:)`, `delete(id:)`, and `deleteAll()`.
- Consumes: `ScreenProvider.capture`, current `ChatLayout.messageRegion`, `ImageCropper.crop`, `ArchiveKeyStore`, and `ArchiveRepository`.

- [ ] **Step 1: Write collector state and privacy RED tests**

Test these transitions exactly: disabled capture is rejected; enabling requires disclosure acceptance; capture holds the message-region image only in memory; invalid/whole-empty selection cannot save; confirming writes one crop and clears the in-memory screenshot; cancel clears pixels without writing; single/all delete call repository methods. Verify no API provider or network type is referenced.

- [ ] **Step 2: Run tests and verify RED**

Run: `swift test --filter MediaSampleCollectorTests && swift test --filter AISettingsTests`

Expected: FAIL because no collector or UI integration exists.

- [ ] **Step 3: Implement the collector with explicit opt-in**

The collector stores the opt-in in `UserDefaults` under `media.samples.enabled`, but no image path. Its enable disclosure is: `样本可能包含聊天文字，只加密保存在本机；可逐条或全部删除，不会上传。` Opening a capture obtains a fresh current-window screenshot, immediately crops to the calibrated message region, discards the full captured image reference, and exposes a normalized selection initially inset to 80% of the message area. `confirm(kind:)` PNG-encodes only the selected crop and saves with source `humanConfirmed`.

Initialize the repository lazily with `ArchiveKeyStore.loadOrCreate()` only after the user enables collection; surface Keychain/database errors without creating a plaintext fallback.

- [ ] **Step 4: Implement the local SwiftUI editor**

Add a `媒体分类样本` card below provider settings with the toggle, privacy disclosure, sample count, `截取当前消息区域`, `删除全部样本`, and status text. Present an editor sheet containing the in-memory message image, a draggable/resizable crop rectangle clamped to image bounds, a picker over all twelve `MessageKind` labels, `取消`, and `人工确认并保存`. List stored sample labels/timestamps with per-row delete; do not render stored crop thumbnails in the always-visible settings list.

- [ ] **Step 5: Run GREEN and build**

Run: `swift test --filter MediaSampleCollectorTests && swift test --filter AISettingsTests && swift build -c release`

Expected: PASS and Release build succeeds without adding a package dependency.

- [ ] **Step 6: Commit**

```bash
git add AISecretary/Media/MediaSampleCollector.swift AISecretary/App Tests/CopilotRuntimeTests
git commit -m "feat: add opt-in media sample confirmation"
```

### Task 5: Pinned 500 MB download guard and offline VLM predictions

**Files:**
- Create: `Tools/MediaBenchmark/model-manifest.json`
- Create: `Tools/MediaBenchmark/download-assets.sh`
- Create: `Tools/MediaBenchmark/classify.sh`
- Create: `Tests/MediaBenchmark/download-assets-tests.sh`
- Create: `Tests/MediaBenchmark/classify-tests.sh`
- Modify: `.gitignore`

**Interfaces:**
- Produces: `.media-benchmark/bin/llama-mtmd-cli`, two verified GGUF files, and one JSON result per PNG crop.
- Consumes: a pinned official llama.cpp macOS arm64 release plus the pinned second-state model files; none are linked into `Package.swift` or copied into the App bundle.

- [ ] **Step 1: Write shell RED tests with fake HEAD/download responses**

Cover: aggregate Content-Length over 500,000,000 exits before any body download; missing Content-Length exits; checksum mismatch deletes only the new `.partial` file; valid existing assets are reused; malformed model output becomes `unknown`; any label outside the exact twelve becomes `unknown`. Tests use temporary directories and fake `curl`, `shasum`, and classifier executables, never the network.

- [ ] **Step 2: Run tests and verify RED**

Run: `bash Tests/MediaBenchmark/download-assets-tests.sh && bash Tests/MediaBenchmark/classify-tests.sh`

Expected: FAIL because the scripts and manifest do not exist.

- [ ] **Step 3: Add the pinned manifest and guarded downloader**

Pin official llama.cpp release `b10976` at `https://github.com/ggml-org/llama.cpp/releases/download/b10976/llama-b10976-bin-macos-arm64.tar.gz` with attested SHA-256 `a85c95ca6f5aa38c32f8ad470dba2b660e861f05a30d681b77e2bbe3bb2f5dab`. Pin the model repository commit `79dfd03ccc8b6ec5c4c3465086b37b88c4b05e66` (verified by read-only `git ls-remote`; contains both model LFS objects) and these verified LFS objects:

```json
{
  "budget_bytes": 500000000,
  "assets": [
    {"name":"SmolVLM2-500M-Video-Instruct-Q3_K_M.gguf","bytes":261435904,"sha256":"3b5b0f544e445b8a841c50951f77c7a1e50f0afad5f8ab63faa8e18d9c30b5da"},
    {"name":"SmolVLM2-500M-Video-Instruct-mmproj-f16.gguf","bytes":199470464,"sha256":"b9fb958ad12365ddb1a502e187bee9ccc74e9b10c020302a3253c758f87fdfef"}
  ]
}
```

Before any body download, issue HEAD requests for the three pinned URLs and require their reported lengths to match the two known model sizes and `runtime + 460,906,368 <= 500,000,000`. If the pinned arm64 runtime is larger than 39,093,632 bytes, stop Task 5 and report the measured total; do not select another release, switch repositories, or exceed the cap.

Review verification on 2026-09-23 measured the pinned runtime at 11,149,629 bytes and the three-asset total at 472,055,997 bytes. Pin this exact runtime size in the manifest as well as its existing SHA-256; verify both before fresh extraction for offline execution.

Download to `.partial`, verify exact size and SHA-256, then atomically rename. Add `.media-benchmark/` to `.gitignore`.

- [ ] **Step 4: Implement strict one-crop classification**

`classify.sh crop.png` invokes the pinned `llama-mtmd-cli` with the verified model/projector and a prompt that requests one JSON object:

```json
{"kind":"unknown","explanation":"short local diagnostic"}
```

The parser accepts only one of the ten exact values. SmolVLM output is always recorded as source `offlineVLM`; it has no `authorizesTextOCR` path. Do not treat a generated numeric confidence as calibrated.

- [ ] **Step 5: Run GREEN, then perform the authorized real download smoke test**

Run offline first: `bash Tests/MediaBenchmark/download-assets-tests.sh && bash Tests/MediaBenchmark/classify-tests.sh`

Expected: PASS.

Only after explicit network approval, run: `bash Tools/MediaBenchmark/download-assets.sh`

Expected: either verified assets under the 500,000,000-byte aggregate cap, or an early failure that reports the exact measured total and downloads no bodies. Then run one synthetic crop through `classify.sh`; do not use a private screenshot for the smoke test.

- [ ] **Step 6: Commit scripts and tests, never assets**

```bash
git add .gitignore Tools/MediaBenchmark Tests/MediaBenchmark
git commit -m "feat: add bounded offline media benchmark"
```

### Task 6: Benchmark confirmed samples and save reviewable metrics

**Files:**
- Create: `Tools/MediaBenchmark/main.swift`
- Create: `Tools/MediaBenchmark/evaluate.swift`
- Modify: `Package.swift`
- Create: `AISecretary/Media/MediaBenchmarkSource.swift`
- Create: `Tests/MediaBenchmark/evaluate-tests.sh`
- Create: `docs/media-classification-benchmark.md`

**Interfaces:**
- Consumes: confirmed crops read one at a time from `ArchiveRepository`; private image bytes cross the developer process boundary only through a named pipe and are never written as plaintext files.
- Produces: aggregate counts and confusion data only; no crop paths, text, image bytes, sender, session title, or message content in the report.

- [ ] **Step 1: Write RED metric tests**

Create synthetic JSONL fixtures covering all twelve labels, missing classes, invalid predictions, and non-text predicted as text. Assert the report contains per-class support/precision/recall, the full 12×12 confusion matrix, unknown rate, and `non_text_as_text_count`; missing classes must print `证据不足`, not `100%`.

- [ ] **Step 2: Run tests and verify RED**

Run: `bash Tests/MediaBenchmark/evaluate-tests.sh`

Expected: FAIL because the evaluator does not exist.

- [ ] **Step 3: Implement deterministic evaluation**

Use Foundation only. Parse lines shaped as:

```json
{"sample_id":"UUID","truth":"link_card","prediction":"unknown"}
```

Reject duplicate IDs and unknown labels. Sort output by the canonical `MessageKind.allCases` order. Write only aggregate Markdown.

Add a developer-only SwiftPM executable target:

```swift
.executableTarget(name: "MediaBenchmark", dependencies: ["CopilotRuntime"],
                  path: "Tools/MediaBenchmark", sources: ["main.swift", "evaluate.swift"])
```

Expose only a narrow `public struct MediaBenchmarkSource` façade from `CopilotRuntime`: it loads the archive key, reads confirmed sample metadata, and streams one PNG `Data` value to a supplied closure without returning session/message data. `MediaBenchmark` creates a mode-`0600` FIFO inside a mode-`0700` temporary directory, starts `classify.sh --image <fifo>`, writes one crop into the FIFO, waits for the process, then deletes the FIFO and directory in `defer`. If the pinned llama runtime cannot decode an image from a FIFO, stop the private benchmark and report the incompatibility; do not fall back to a plaintext temporary image. The production `AISecretary` executable does not depend on or launch `MediaBenchmark`.

Use this public boundary so later tasks do not expose archive internals:

```swift
public struct MediaBenchmarkItem: Equatable {
    public let id: UUID
    public let truth: String
}

public struct MediaBenchmarkSource {
    public init() {}
    public func forEachConfirmedSample(
        _ body: (MediaBenchmarkItem, Data) throws -> (prediction: String, modelID: String)
    ) throws
}
```

After each valid VLM result, the façade calls `recordMediaSampleSuggestion`; the human truth and PNG remain unchanged. A malformed result is stored as prediction `unknown`. The confirmation UI never exposes these fields before the human label is committed, keeping the offline prediction independent from the authoritative label.

- [ ] **Step 4: Run GREEN on synthetic fixtures**

Run: `bash Tests/MediaBenchmark/evaluate-tests.sh`

Expected: PASS; generated reports contain no fixture text or file paths.

- [ ] **Step 5: Run the private local benchmark only after samples exist**

Expected outcomes are deliberately limited: either a metrics report with real support counts, or `证据不足`. Never claim classifier safety from zero or missing classes. Record only aggregate results in `docs/media-classification-benchmark.md`.

- [ ] **Step 6: Commit**

```bash
git add Package.swift AISecretary/Media/MediaBenchmarkSource.swift Tools/MediaBenchmark/main.swift Tools/MediaBenchmark/evaluate.swift Tests/MediaBenchmark/evaluate-tests.sh docs/media-classification-benchmark.md
git commit -m "feat: report offline media classification baseline"
```

### Task 7: Whole-stage verification and handoff to Stage 2

**Files:**
- Modify: `docs/verification.md`
- Modify: `docs/media-classification-benchmark.md`
- Inspect only: `Package.swift`

**Interfaces:**
- Verifies all earlier task interfaces together; adds no new production behavior.

- [ ] **Step 1: Prove the dependency boundary**

Run: `rg -n 'SmolVLM|llama|MediaBenchmark' Package.swift AISecretary`

Expected: no SmolVLM/llama package, binary, process launch, or model path in `AISecretary`; `Package.swift` contains a separate `MediaBenchmark` executable, and the `AISecretary` target does not depend on it.

- [ ] **Step 2: Run all automated verification**

Run: `swift test`

Expected: all Swift tests PASS.

Run: `bash Tests/MediaBenchmark/download-assets-tests.sh && bash Tests/MediaBenchmark/classify-tests.sh && bash Tests/MediaBenchmark/evaluate-tests.sh`

Expected: all shell tests PASS without network.

Run: `swift build -c release`

Expected: Release build PASS.

- [ ] **Step 3: Re-run the original media leak reproduction**

Restore `.superpowers/sdd/sync-task-3-red-repro.swift` temporarily under the test target and adapt it to the classification boundary. Assert poster/link-preview text never appears in `WorkContext.content`, `ArchivedMessage.contentRaw`, or `AIContext.text`; assert the ordinary bubble is visible only when its region is explicitly approved as text. Remove only the temporary copied test after recording results.

- [ ] **Step 4: Perform local UI acceptance**

With the development App, verify: opt-in disclosure; crop adjustment; all twelve labels; save; reopen; single delete; delete all; disabled collection retains no in-memory screenshot; automatic/manual recognition reports partial rather than OCRing unclassified media. Keep actual private samples out of Git and documentation.

- [ ] **Step 5: Document fact boundaries**

Update `docs/verification.md` with exact commands and separate: automated PASS; offline synthetic VLM smoke result; real-WeChat manual acceptance; unavailable sample classes. State that Stage 1 establishes a benchmark and fail-closed boundary, not production classifier accuracy or completed 24-hour sync.

- [ ] **Step 6: Commit final verification**

```bash
git add docs/verification.md docs/media-classification-benchmark.md
git commit -m "docs: verify fail-closed media classification stage one"
```

After Task 7, write a separate Stage 2 spec/plan only if confirmed samples cover the eleven explicit classes plus unknown rejection cases and the benchmark report supports a defensible text-release threshold. That plan will cover MobileNetV3 Small training, held-out conversation/theme splits, calibration, Core ML conversion, 10–20 MB package verification, and production enablement.
