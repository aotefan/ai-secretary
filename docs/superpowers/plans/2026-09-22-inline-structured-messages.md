# Inline Structured Messages Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Parse visible WeChat OCR blocks into person/time/content messages and show every visible message directly in a resizable, height-bounded AI秘书 panel.

**Architecture:** Add a deterministic, local `ChatMessageParser` between Vision OCR and `WorkContext`, preserving raw OCR blocks and backward-compatible text/JSON. `ContextManager` owns current-result corrections, while `CopilotModel`, `PanelSizePolicy`, and SwiftUI own expand/collapse, sizing, resizing, and inline display without creating a result window.

**Tech Stack:** Swift 5.9, SwiftUI, AppKit/NSPanel, Vision OCR output, XCTest, existing AXSwift and ScreenCaptureKit integrations; no new dependencies or network services.

## Global Constraints

- Keep the red lines: no WeChat injection, Hook, database/cache/internal-protocol access, client modification, or Accessibility chat-content traversal.
- Parsing and correction stay local; do not upload or persist screenshots, OCR chat content, or manual corrections.
- Process only the current screenshot; do not scroll WeChat or claim access to hidden/history messages.
- Use deterministic layout rules now; do not add an LLM, provider, router, or speculative abstraction.
- Inferred person/time fields use a subtle question-mark icon; never display the word “可能” and never force confirmation.
- Manual corrections affect only the current in-memory result and are discarded on the next recognition.
- Default width is 320pt, user width is clamped to 300–520pt for the current process, and expanded height never exceeds the WeChat main-window height or current screen visible height.
- Automatic expansion must not activate the app or steal WeChat focus; explicit inline editing may temporarily make the panel key.
- Preserve existing automatic/manual recognition, pinned WeChat-main-window behavior, cancellation rules, privacy disclosure, and old JSON decoding.
- Follow strict TDD: add one failing behavior test, run it and observe the intended failure, implement only enough to pass, then run the relevant suite.

---

## File Structure

- Create `AISecretary/Context/ChatMessage.swift`: Codable message, field-confidence, field-source, direction, and editable-field types.
- Create `AISecretary/Context/ChatMessageParser.swift`: pure deterministic parser from OCR blocks/session/capture time to `[ChatMessage]`.
- Modify `AISecretary/Context/WorkContext.swift`: store messages, preserve raw blocks/content, and decode legacy JSON without messages.
- Modify `AISecretary/Context/ContextManager.swift`: invoke parser and apply current-result-only manual corrections.
- Create `AISecretary/Window/PanelSizePolicy.swift`: pure width and expanded-height constraints.
- Modify `AISecretary/Window/PanelPlacement.swift`: place arbitrary panel sizes while preserving zero-gap attachment.
- Modify `AISecretary/Window/FloatingPanel.swift`: resizable borderless panel, explicit-edit key eligibility, and end-of-live-resize callback.
- Modify `Package.swift`: compile `PanelSizePolicy` only in `CopilotCore`, remove the deleted result-view exclusion, and exclude the new inline view from the executable-only target.
- Create `AISecretary/App/InlineMessageListView.swift`: message rows, uncertainty icons, inline editors, copy controls, and content-height reporting.
- Modify `AISecretary/App/SecretaryView.swift`: render the inline result/error states and remove the result-window button.
- Modify `AISecretary/App/CopilotModel.swift`: expand/collapse state, current width, measured content height, and layout updates.
- Modify `AISecretary/App/AppDelegate.swift`: replace the result-window menu action with showing/expanding the existing panel.
- Delete `AISecretary/App/ContextResultView.swift` after moving its still-used state-message and clipboard behavior.
- Add or modify focused tests under `Tests/CopilotRuntimeTests` and `Tests/CopilotCoreTests` as listed per task.
- Update `README.md`, `docs/verification.md`, and `Resources/Info.plist` in the release task.

---

### Task 1: Structured Message Schema and Legacy JSON

**Files:**
- Create: `AISecretary/Context/ChatMessage.swift`
- Modify: `AISecretary/Context/WorkContext.swift`
- Test: `Tests/CopilotRuntimeTests/ContextTests.swift`

**Interfaces:**
- Produces: `MessageDirection`, `MessageFieldConfidence`, `MessageFieldSource`, `MessageField`, `ChatMessage`, and `EditableMessageField`.
- Produces: `WorkContext.messages: [ChatMessage]`, `WorkContext.normalizedBlocks(_:)`, and `WorkContext.init(target:capturedAt:session:messages:blocks:)`.
- Preserves: existing `WorkContext.content`, `blocks`, JSON keys, and legacy decoding.

- [ ] **Step 1: Write failing schema and legacy-decoding tests**

Add tests that construct one structured message and assert round-trip JSON, then decode the existing JSON fixture without a `messages` key:

```swift
func testStructuredMessagesRoundTripWithEvidenceAndConfidence() throws {
    let message = ChatMessage(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        sender: MessageField(value: "张总", confidence: .inferred, source: .session),
        time: MessageField(value: "14:30", confidence: .confirmed, source: .ocr),
        content: "周五前能交吗？",
        direction: .incoming,
        sourceBlockIndexes: [1, 2]
    )
    let blocks = [block("周五前能交吗？", x: 0.1, y: 0.8)]
    let context = WorkContext(target: target, capturedAt: Date(timeIntervalSince1970: 0),
                              messages: [message], blocks: blocks)

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try decoder.decode(WorkContext.self, from: Data(try context.json().utf8))

    XCTAssertEqual(decoded.messages, [message])
    XCTAssertEqual(decoded.blocks, blocks)
    XCTAssertEqual(decoded.content, "周五前能交吗？")
}

func testLegacyJSONWithoutMessagesDecodesToEmptyMessages() throws {
    let json = #"{"app":"微信","bundle_id":"com.tencent.xinWeChat","window":"微信","timestamp":"1970-01-01T00:00:00Z","source":"window_ocr","content":"旧内容","blocks":[]}"#
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try decoder.decode(WorkContext.self, from: Data(json.utf8))
    XCTAssertEqual(decoded.messages, [])
    XCTAssertEqual(decoded.content, "旧内容")
}
```

Use the existing `target` property and `block(_:x:y:)` helper in `ContextTests`; do not add duplicate fixtures or decoder helpers.

- [ ] **Step 2: Run the tests and verify RED**

Run:

```bash
swift test --disable-sandbox --filter 'ContextTests/testStructuredMessagesRoundTripWithEvidenceAndConfidence|ContextTests/testLegacyJSONWithoutMessagesDecodesToEmptyMessages'
```

Expected: compile failure because `ChatMessage`, related enums, `messages`, and the new initializer argument do not exist.

- [ ] **Step 3: Add the exact message types**

Create `ChatMessage.swift` with these production types:

```swift
import Foundation

enum MessageDirection: String, Codable, Equatable {
    case outgoing, incoming, unknown
}

enum MessageFieldConfidence: String, Codable, Equatable {
    case confirmed, inferred
}

enum MessageFieldSource: String, Codable, Equatable {
    case ocr, layout, session, inherited, captureTime, manual
}

struct MessageField: Codable, Equatable {
    var value: String
    var confidence: MessageFieldConfidence
    var source: MessageFieldSource

    var isUncertain: Bool { confidence == .inferred }
}

struct ChatMessage: Codable, Equatable, Identifiable {
    let id: UUID
    var sender: MessageField
    var time: MessageField
    let content: String
    let direction: MessageDirection
    let sourceBlockIndexes: [Int]
}

enum EditableMessageField {
    case sender, time
}
```

- [ ] **Step 4: Extend WorkContext without breaking old JSON**

Add `var messages: [ChatMessage]`, include `messages` in `CodingKeys`, accept `messages: [ChatMessage] = []` before `blocks`, and extract the existing trim/read-order behavior into internal `static func normalizedBlocks(_:) -> [RecognizedBlock]`. Make the initializer use that helper, then build `content` from message contents when messages are non-empty:

```swift
self.messages = messages
content = messages.isEmpty
    ? self.blocks.map(\.text).joined(separator: "\n")
    : messages.map(\.content).joined(separator: "\n")
```

Add a custom decoder that uses `decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []` and otherwise decodes every existing key exactly as before. Do not synthesize missing messages from legacy blocks during decoding.

Use the original array offset as the final tie-breaker in `normalizedBlocks(_:)`, so repeated normalization is stable. `ChatMessage.sourceBlockIndexes` will refer to indices in this normalized `WorkContext.blocks` array, not transient Vision-return order.

- [ ] **Step 5: Run focused and existing context tests**

Run:

```bash
swift test --disable-sandbox --filter ContextTests
```

Expected: every `ContextTests` test passes, including old JSON and content ordering.

- [ ] **Step 6: Commit Task 1**

```bash
git add AISecretary/Context/ChatMessage.swift AISecretary/Context/WorkContext.swift Tests/CopilotRuntimeTests/ContextTests.swift
git commit -m "feat: add structured chat message schema"
```

---

### Task 2: Deterministic Person, Time, and Content Parser

**Files:**
- Create: `AISecretary/Context/ChatMessageParser.swift`
- Create: `Tests/CopilotRuntimeTests/ChatMessageParserTests.swift`

**Interfaces:**
- Consumes: `RecognizedBlock`, `SessionDescriptor?`, and capture `Date`.
- Produces: `ChatMessageParser.parse(blocks:session:capturedAt:) -> [ChatMessage]`.
- Guarantees: every non-empty, non-time, non-nickname OCR block appears in exactly one message; `sourceBlockIndexes` address the normalized `WorkContext.blocks` order; uncertain fields carry `.inferred` plus an explanatory source.

- [ ] **Step 1: Add failing single-chat and time tests**

Use normalized Vision rectangles and assert exact outputs:

```swift
func testDirectChatAssignsMeAndSessionPersonWithVisibleTime() {
    let blocks = [
        block("14:28", x: 0.45, y: 0.90, width: 0.10),
        block("能周五交付吗？", x: 0.08, y: 0.78, width: 0.38),
        block("我确认一下", x: 0.62, y: 0.66, width: 0.28)
    ]
    let messages = ChatMessageParser.parse(blocks: blocks, session: direct("张总"),
                                           capturedAt: Date(timeIntervalSince1970: 0))

    XCTAssertEqual(messages.map(\.content), ["能周五交付吗？", "我确认一下"])
    XCTAssertEqual(messages.map(\.direction), [.incoming, .outgoing])
    XCTAssertEqual(messages[0].sender, MessageField(value: "张总", confidence: .inferred, source: .session))
    XCTAssertEqual(messages[1].sender, MessageField(value: "我", confidence: .confirmed, source: .layout))
    XCTAssertEqual(messages[0].time, MessageField(value: "14:28", confidence: .confirmed, source: .ocr))
    XCTAssertEqual(messages[1].time, MessageField(value: "14:28", confidence: .inferred, source: .inherited))
}

func testNoVisibleTimeUsesCaptureTimeAsInferred() {
    let messages = ChatMessageParser.parse(blocks: [block("收到", x: 0.64, y: 0.7, width: 0.2)],
                                           session: direct("张总"), capturedAt: fixtureDate)
    XCTAssertEqual(messages[0].time.confidence, .inferred)
    XCTAssertEqual(messages[0].time.source, .captureTime)
    XCTAssertFalse(messages[0].time.value.isEmpty)
}
```

The test helper must create bounds with a fixed height and convert the supplied top-to-bottom fixture coordinates consistently.

Define the test fixtures explicitly in `ChatMessageParserTests`:

```swift
private let fixtureDate = Date(timeIntervalSince1970: 1_700_000_000)

private func block(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat) -> RecognizedBlock {
    RecognizedBlock(text: text, confidence: 0.95,
                    bounds: CGRect(x: x, y: y, width: width, height: 0.04))
}

private func direct(_ name: String) -> SessionDescriptor {
    SessionDescriptor(type: .direct, displayName: name,
                      localSessionID: UUID(uuidString: "00000000-0000-0000-0000-000000000042")!,
                      externalID: nil, identitySource: .screenHeader, confidence: 0.95)
}
```

- [ ] **Step 2: Run the single-chat tests and verify RED**

Run:

```bash
swift test --disable-sandbox --filter 'ChatMessageParserTests/testDirectChatAssignsMeAndSessionPersonWithVisibleTime|ChatMessageParserTests/testNoVisibleTimeUsesCaptureTimeAsInferred'
```

Expected: compile failure because `ChatMessageParser` does not exist.

- [ ] **Step 3: Implement time recognition, direction, and direct-chat sender assignment**

Create `ChatMessageParser` with this public entry point and private units:

```swift
enum ChatMessageParser {
    static func parse(blocks: [RecognizedBlock], session: SessionDescriptor?,
                      capturedAt: Date) -> [ChatMessage]

    private static func isTimeLabel(_ text: String) -> Bool
    private static func direction(for bounds: CGRect) -> MessageDirection
    private static func captureTime(_ date: Date) -> String
    private static func ordered(_ blocks: [RecognizedBlock]) -> [(index: Int, block: RecognizedBlock)]
}
```

Implementation rules in this step:

- Start from `WorkContext.normalizedBlocks(blocks)` so trimming and stable reading order exactly match stored evidence.
- The normalized order is descending `bounds.maxY`, then ascending `bounds.minX`, then original array offset.
- Recognize centered time labels with anchored regular expressions for `HH:mm`, Chinese 上午/下午 forms, 昨天/星期 plus optional time, and numeric month/day plus optional time.
- Treat `bounds.midX >= 0.55` as outgoing, `bounds.midX <= 0.45` as incoming, otherwise unknown.
- The first message after an OCR time label receives `.confirmed/.ocr`; later messages inherit the same string with `.inferred/.inherited`.
- Without a visible label, format capture time as `HH:mm` using `Locale(identifier: "zh_CN")` and mark `.inferred/.captureTime`.
- Outgoing sender is confirmed “我” from layout; non-group (`.direct` or `.unknown`) incoming sender uses the session display name with `.inferred/.session`; missing session uses inferred “未确定人物”. Treating `.unknown` as the non-group fallback is required for personal chats such as “文件传输助手” whose visible title has no group-member suffix.

- [ ] **Step 4: Add failing group-nickname, inheritance, multiline, and fallback tests**

Add separate tests for:

```swift
func testGroupNicknameIsConfirmedAndCloseContinuationInheritsSender()
func testTimeLabelBreaksGroupSenderInheritance()
func testNearbySameSideLinesMergeButSeparateBubblesDoNot()
func testUnclassifiedBlocksArePreservedAsUnknownMessages()
```

Use fixtures where `张总` is a short incoming block immediately above its message, a second nearby incoming message omits the nickname, and a new centered time label precedes an unnamed third message. Assert the first sender is `.confirmed/.ocr`, the close continuation is `.inferred/.inherited`, and the post-time unnamed sender is “未确定人物”. Assert every content block index occurs exactly once across `sourceBlockIndexes`.

- [ ] **Step 5: Run the group tests and verify RED**

Run:

```bash
swift test --disable-sandbox --filter ChatMessageParserTests
```

Expected: the two single-chat tests pass and the new group/multiline assertions fail because nickname detection and grouping are not implemented.

- [ ] **Step 6: Complete grouping and group-sender parsing**

Add private parser helpers with these responsibilities:

```swift
private enum TokenKind { case time(String), nickname(String), content(MessageDirection) }
private struct Token { let index: Int; let block: RecognizedBlock; let kind: TokenKind }

private static func classify(_ ordered: [(index: Int, block: RecognizedBlock)],
                             sessionType: SessionType?) -> [Token]
private static func isNickname(_ current: RecognizedBlock, above next: RecognizedBlock) -> Bool
private static func shouldMerge(_ upper: RecognizedBlock, _ lower: RecognizedBlock,
                                direction: MessageDirection) -> Bool
private static func assemble(_ tokens: [Token], session: SessionDescriptor?,
                             capturedAt: Date) -> [ChatMessage]
```

Centralize the normalized thresholds as private constants: center band `0.42...0.58`, outgoing midpoint `>= 0.55`, incoming midpoint `<= 0.45`, nickname maximum 24 characters and width `<= 0.22`, nickname-to-message vertical gap `<= 0.035`, nickname/message left-edge delta `<= 0.04`, same-message vertical gap `<= 0.025`, and minimum horizontal overlap ratio `0.45`. Tests, not UI code, own future threshold changes.

Only classify a nickname when the session is a group, the candidate is short, incoming, directly above another incoming block, and not a time label. Do not carry a group sender across a time token. Merge only same-direction content with the gap and overlap rules. Emit each unconsumed content block as an unknown fallback message.

- [ ] **Step 7: Run parser tests and commit Task 2**

Run:

```bash
swift test --disable-sandbox --filter ChatMessageParserTests
```

Expected: all parser tests pass with no dropped or duplicated block indexes.

Then commit:

```bash
git add AISecretary/Context/ChatMessageParser.swift Tests/CopilotRuntimeTests/ChatMessageParserTests.swift
git commit -m "feat: parse OCR into structured messages"
```

---

### Task 3: Context Integration and Current-Result Corrections

**Files:**
- Modify: `AISecretary/Context/ContextManager.swift`
- Modify: `Tests/CopilotRuntimeTests/ContextManagerTests.swift`

**Interfaces:**
- Consumes: `ChatMessageParser.parse(blocks:session:capturedAt:)`.
- Produces: `ContextManager.updateMessage(id:field:value:)`.
- Preserves: raw OCR blocks, generation cancellation, registry behavior, and no persistence of chat content or corrections.

- [ ] **Step 1: Add a failing integration test for parsed messages**

Extend the existing successful-recognition fixture so its message OCR returns a visible time, a left incoming line, and a right outgoing line. After the manager reaches `.ready`, assert `result.messages` contains both structured messages and `result.content` contains the two contents but excludes the time label and nickname metadata.

- [ ] **Step 2: Run the integration test and verify RED**

Run:

```bash
swift test --disable-sandbox --filter ContextManagerTests/testRecognitionPublishesStructuredMessagesAndCompatibleContent
```

Expected: FAIL because ContextManager still builds `WorkContext` without calling the parser.

- [ ] **Step 3: Parse messages after the session is resolved**

Add one private finalization helper and use it from both the normal `process` path and `confirmSession`, so neither route can publish an unparsed result:

```swift
private func makeContext(target: WindowCaptureTarget, capturedAt: Date,
                         session: SessionDescriptor?, blocks: [RecognizedBlock]) -> WorkContext {
    let messages = ChatMessageParser.parse(blocks: blocks, session: session, capturedAt: capturedAt)
    return WorkContext(target: target, capturedAt: capturedAt, session: session,
                       messages: messages, blocks: blocks)
}
```

Replace both direct `WorkContext(...)` constructions with `makeContext(...)`. Keep the existing non-empty OCR guard. The parser must not throw; fallback messages prevent a partial parse from failing recognition.

- [ ] **Step 4: Add failing manual-correction lifecycle tests**

Add tests that:

1. Correct an inferred sender and time and assert only those fields change to `.confirmed/.manual`.
2. Submit an empty/whitespace edit and assert the result is unchanged.
3. Complete a second recognition and assert the old manual corrections are absent.
4. Call update with an unknown message UUID and assert no mutation.
5. Start a second, suspended recognition and assert the previous result remains visible while processing, then publish the replacement atomically.

Use this API in tests:

```swift
manager.updateMessage(id: messageID, field: .sender, value: "李经理")
manager.updateMessage(id: messageID, field: .time, value: "15:05")
```

- [ ] **Step 5: Run correction tests and verify RED**

Run:

```bash
swift test --disable-sandbox --filter 'ContextManagerTests/testManualMessageCorrection|ContextManagerTests/testNewRecognitionDiscardsManualMessageCorrection'
```

Expected: compile failure because `updateMessage` does not exist.

- [ ] **Step 6: Implement current-result-only correction**

Add this method on the main-actor manager:

```swift
func updateMessage(id: UUID, field: EditableMessageField, value: String) {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, var updated = result,
          let index = updated.messages.firstIndex(where: { $0.id == id }) else { return }
    let corrected = MessageField(value: trimmed, confidence: .confirmed, source: .manual)
    switch field {
    case .sender: updated.messages[index].sender = corrected
    case .time: updated.messages[index].time = corrected
    }
    result = updated
}
```

Do not write to `SessionRegistry`, `UserDefaults`, SQLite, files, or logs.

Remove the eager `result = nil` assignment from `start(_:)`; `clear()` and failure paths still clear the result. This preserves the previous snapshot only while a replacement is actively processing, as specified by the inline UI design.

- [ ] **Step 7: Run ContextManager tests and commit Task 3**

```bash
swift test --disable-sandbox --filter ContextManagerTests
git add AISecretary/Context/ContextManager.swift Tests/CopilotRuntimeTests/ContextManagerTests.swift
git commit -m "feat: publish and correct structured messages"
```

Expected: all ContextManager tests pass, including cancellation and old-result rejection.

---

### Task 4: Arbitrary Panel Size, User Width, and Height Bounds

**Files:**
- Create: `AISecretary/Window/PanelSizePolicy.swift`
- Modify: `AISecretary/Window/PanelPlacement.swift`
- Modify: `AISecretary/Window/FloatingPanel.swift`
- Modify: `Package.swift`
- Modify: `Tests/CopilotCoreTests/PanelPlacementTests.swift`
- Modify: `Tests/CopilotRuntimeTests/FloatingPanelTests.swift`

**Interfaces:**
- Produces: `PanelSizePolicy.clampedWidth(_:)` and `PanelSizePolicy.expandedHeight(contentHeight:targetHeight:screenHeight:)`.
- Changes: `PanelPlacement.screen(for:screens:)` and `place(target:screens:panelSize:)`, with a default size preserving existing call sites until Task 5.
- Produces: `FloatingPanel.allowsTextInput`, `onLiveResizeEnded`, width-only live resizing, min/max content width, and `.resizable` style.

- [ ] **Step 1: Add failing pure geometry tests**

Add Core tests:

```swift
func testUserWidthIsClampedToThreeHundredThroughFiveTwenty() {
    XCTAssertEqual(PanelSizePolicy.clampedWidth(240), 300)
    XCTAssertEqual(PanelSizePolicy.clampedWidth(410), 410)
    XCTAssertEqual(PanelSizePolicy.clampedWidth(700), 520)
}

func testExpandedHeightNeverExceedsTargetOrVisibleScreen() {
    XCTAssertEqual(PanelSizePolicy.expandedHeight(contentHeight: 900, targetHeight: 480,
                                                  screenHeight: 700), 480)
    XCTAssertEqual(PanelSizePolicy.expandedHeight(contentHeight: 900, targetHeight: 800,
                                                  screenHeight: 620), 620)
}

func testArbitraryPanelSizeStillAttachesWithZeroGap() {
    let placement = PanelPlacement.place(target: CGRect(x: 100, y: 100, width: 600, height: 520),
                                         screens: [CGRect(x: 0, y: 0, width: 1400, height: 900)],
                                         panelSize: CGSize(width: 440, height: 480))!
    XCTAssertEqual(placement.frame.minX, 700)
    XCTAssertEqual(placement.frame.width, 440)
    XCTAssertLessThanOrEqual(placement.frame.height, 520)
}
```

- [ ] **Step 2: Run geometry tests and verify RED**

```bash
swift test --disable-sandbox --filter PanelPlacementTests
```

Expected: compile failure because `PanelSizePolicy` and `panelSize` do not exist.

- [ ] **Step 3: Implement size policy and parameterized placement**

Create:

```swift
import CoreGraphics

public enum PanelSizePolicy {
    public static let collapsedHeight: CGFloat = 220
    public static let minimumExpandedHeight: CGFloat = 320
    public static let widthRange: ClosedRange<CGFloat> = 300...520

    public static func clampedWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, widthRange.lowerBound), widthRange.upperBound)
    }

    public static func expandedHeight(contentHeight: CGFloat, targetHeight: CGFloat,
                                      screenHeight: CGFloat) -> CGFloat {
        let requested = max(minimumExpandedHeight, contentHeight)
        return max(0, min(requested, targetHeight, screenHeight))
    }
}
```

Extract the current screen-selection calculation as `PanelPlacement.screen(for:screens:) -> CGRect?`, and make `place` reuse it. Update `PanelPlacement.place` to accept `panelSize: CGSize = CGSize(width: 320, height: 220)`. Replace hard-coded 320/220 with the supplied finite positive size after clamping it to the chosen screen and target-height limit. Preserve zero gap, left/right selection, negative-coordinate handling, and compact placement. Compact placement may move the panel over the target, but must not silently change a valid user width to 240pt; only a physical screen narrower than 300pt may force a smaller width. Update the existing compact expectation accordingly.

Because `AISecretary/Window` is also the `CopilotCore` target path, add `Window/PanelSizePolicy.swift` to the `CopilotRuntime` exclusion list in `Package.swift`. This prevents compiling the same policy into both modules.

- [ ] **Step 4: Add failing FloatingPanel tests**

Assert:

```swift
XCTAssertTrue(panel.styleMask.contains(.resizable))
XCTAssertFalse(panel.canBecomeKey)
panel.allowsTextInput = true
XCTAssertTrue(panel.canBecomeKey)
panel.allowsTextInput = false
XCTAssertFalse(panel.canBecomeKey)
XCTAssertEqual(panel.contentMinSize.width, 300)
XCTAssertEqual(panel.contentMaxSize.width, 520)
```

Also simulate the panel’s delegate callback or directly invoke a small internal method to assert `onLiveResizeEnded` reports the final clamped width exactly once.
Assert a proposed live resize changes width only: the returned height equals the current frame height, and the proposed width is clamped to 300–520pt.

- [ ] **Step 5: Run FloatingPanel tests and verify RED**

```bash
swift test --disable-sandbox --filter FloatingPanelTests
```

Expected: failures for missing resizable style, input state, limits, and callback.

- [ ] **Step 6: Implement explicit-input and resize behavior**

Change the panel style to `[.borderless, .nonactivatingPanel, .resizable]`, add:

```swift
public var allowsTextInput = false
public var onLiveResizeEnded: ((CGFloat) -> Void)?
public override var canBecomeKey: Bool { allowsTextInput }
public override var canBecomeMain: Bool { false }
```

Make `FloatingPanel` its own `NSWindowDelegate`. Set whole `contentMinSize`/`contentMaxSize` values with widths 300/520, preserve the current height in `windowWillResize`, keep the existing drag behavior, and report width from `windowDidEndLiveResize`. Programmatic `setFrame` must not invoke the user-resize callback.

- [ ] **Step 7: Run geometry/panel suites and commit Task 4**

```bash
swift test --disable-sandbox --filter 'PanelPlacementTests|FloatingPanelTests'
git add Package.swift AISecretary/Window/PanelSizePolicy.swift AISecretary/Window/PanelPlacement.swift AISecretary/Window/FloatingPanel.swift Tests/CopilotCoreTests/PanelPlacementTests.swift Tests/CopilotRuntimeTests/FloatingPanelTests.swift
git commit -m "feat: resize expanded assistant panel"
```

---

### Task 5: Inline Message UI and No Result Window

**Files:**
- Create: `AISecretary/App/InlineMessageListView.swift`
- Modify: `AISecretary/App/SecretaryView.swift`
- Modify: `AISecretary/App/CopilotModel.swift`
- Modify: `AISecretary/App/AppDelegate.swift`
- Modify: `Package.swift`
- Delete: `AISecretary/App/ContextResultView.swift`
- Modify: `Tests/CopilotRuntimeTests/RecoveryTests.swift`
- Modify: `Tests/CopilotRuntimeTests/SecretaryStatusTests.swift`
- Replace: `Tests/CopilotRuntimeTests/ContextResultTests.swift` with inline-result lifecycle tests

**Interfaces:**
- Consumes: `ContextManager.result.messages`, `updateMessage`, `PanelSizePolicy`, and parameterized placement.
- Produces: `CopilotModel.expanded`, `collapseResult()`, `showInlineResult()`, `beginMessageEditing()`, `endMessageEditing()`, `updateMessageContentHeight(_:)`, and current-process `panelWidth`.
- Removes: `ContextResultController`, `showContextResult()`, the document result button, and creation/activation of a separate result window.

- [ ] **Step 1: Add failing model lifecycle tests**

Add tests proving:

```swift
func testSuccessfulResultExpandsPanelWithoutCreatingResultWindow() async
func testCollapsePersistsUntilNextSuccessfulRecognition() async
func testClearCollapsesPanel() async
func testUserWidthIsRememberedAndClampedForCurrentModel() async
func testExpandedLayoutHeightDoesNotExceedTargetWindow() async
func testExplicitEditingTemporarilyAllowsPanelToBecomeKey() async
```

Use injected capture/OCR fixtures already present in `RecoveryTests`. Assert `model.expanded`, `panel.frame.size`, `panel.canBecomeKey`, and absence of any window titled `识别结果 · AI秘书`.

- [ ] **Step 2: Run lifecycle tests and verify RED**

```bash
swift test --disable-sandbox --filter 'RecoveryTests/testSuccessfulResultExpandsPanelWithoutCreatingResultWindow|RecoveryTests/testCollapsePersistsUntilNextSuccessfulRecognition|RecoveryTests/testClearCollapsesPanel'
```

Expected: compile failures because inline-result state and methods do not exist.

- [ ] **Step 3: Add model state and sizing**

Add published/internal state:

```swift
@Published private(set) var expanded = false
private(set) var panelWidth: CGFloat = 320
private var messageContentHeight: CGFloat = 0
```

Import Combine, store exactly one `AnyCancellable`, subscribe to `context.$result` during `start()`, and cancel the subscription during `stop()`:

- non-nil new result sets `expanded = true` and calls `layout()`; the previous non-nil result remains visible while another recognition is processing;
- nil result sets `expanded = false` and calls `layout()`;
- `collapseResult()` only sets `expanded = false`;
- `showInlineResult()` shows the assistant and expands only when a result exists;
- `updateMessageContentHeight` ignores non-finite/negative values and lays out only after a material change;
- `panel.onLiveResizeEnded` stores `PanelSizePolicy.clampedWidth(width)` and lays out without changing detached state.

In `layout()`, convert the AX target first, obtain the exact screen with `PanelPlacement.screen(for:screens:)`, compute desired height as collapsed 220 or `PanelSizePolicy.expandedHeight(contentHeight: baseChromeHeight + messageContentHeight, targetHeight: target.height, screenHeight: screen.height)`, then pass `(panelWidth, height)` to `PanelPlacement.place`.

`beginMessageEditing()` sets `panel.allowsTextInput = true` and calls `panel.makeKey()` without `NSApp.activate`. `endMessageEditing()` resigns key status if needed and restores `allowsTextInput = false`; it must not activate or refocus WeChat.

- [ ] **Step 4: Add failing inline-row interaction tests**

Move view-independent edit behavior into a small `InlineMessageEditState` value in `InlineMessageListView.swift` and test:

- inferred sender/time expose uncertainty actions;
- confirmed fields do not expose uncertainty actions;
- clicking an uncertainty action selects exactly one field;
- Return commits trimmed non-empty text through the supplied callback;
- losing field focus commits trimmed non-empty text unless Escape already cancelled;
- Escape cancels without mutation;
- a new result ID clears edit state.

Add a source-level regression asserting `SecretaryView.swift` references `InlineMessageListView` and contains no `showContextResult` or `doc.text.magnifyingglass`.

- [ ] **Step 5: Run inline interaction tests and verify RED**

```bash
swift test --disable-sandbox --filter 'InlineMessage|SecretaryStatusTests|RecoveryTests/testSecretaryViewSource'
```

Expected: compile/assertion failures until the inline view and source changes exist.

- [ ] **Step 6: Build the inline message list**

Create `InlineMessageListView` with:

- a `ScrollView` and lazy vertical stack over `context.result.messages`;
- sender/time metadata line and selectable content text;
- `questionmark.circle` buttons only for `MessageField.isUncertain`;
- accessibility labels and help text “推断信息，点击可修改”;
- inline `TextField` for the selected sender/time;
- Return/submit calling `context.updateMessage`, Escape cancelling, and focus changes calling model input-state methods;
- focus loss committing a non-empty edit exactly once, while an Escape path cancels before focus cleanup;
- message-stack height reported via a private SwiftUI `PreferenceKey` to `model.updateMessageContentHeight`;
- outgoing subtle right alignment/tint, incoming/unknown left alignment, without cloning WeChat bubbles.

Add compact in-panel copy text, copy JSON, clear, and collapse actions. Clipboard writes must clear/set only after the explicit click and show non-blocking feedback.

- [ ] **Step 7: Integrate the expanded/collapsed SecretaryView**

Update `SecretaryView`:

- collapsed state keeps the current title/status/buttons;
- expanded state adds session label, message count, capture time, and `InlineMessageListView` between header and fixed bottom controls;
- processing status remains visible while the previous result stays on screen;
- permission failure shows “打开屏幕录制设置” inline;
- no result/error action opens another window.

Move `ContextManager.State.message` from the deleted result-view file to `SecretaryView.swift` or a small presentation file. Remove `SecretaryStatus.resultActionLabel` and update its tests accordingly.

- [ ] **Step 8: Remove result-window creation and update menu behavior**

Delete `ContextResultController`, the `results` property, and `showContextResult()`. In `AppDelegate`, replace:

```swift
add("查看识别结果…", action: #selector(showResult), to: menu)
```

with:

```swift
add("显示识别结果", action: #selector(showResult), to: menu)
```

and make `showResult` call `model?.showInlineResult()`. The action must not call `NSApp.activate`, create `NSWindow`, or make a window key.

Update `Package.swift`: remove `ContextResultView.swift` from the executable target exclusion list and add `InlineMessageListView.swift` so SwiftPM does not report it as an unhandled executable-target source.

- [ ] **Step 9: Run runtime tests and commit Task 5**

```bash
swift test --disable-sandbox --filter CopilotRuntimeTests
```

Expected: all runtime tests pass; no test observes a separate result window.

Then commit:

```bash
git add Package.swift AISecretary/App/InlineMessageListView.swift AISecretary/App/SecretaryView.swift AISecretary/App/CopilotModel.swift AISecretary/App/AppDelegate.swift AISecretary/App/ContextResultView.swift Tests/CopilotRuntimeTests
git commit -m "feat: show structured messages in assistant panel"
```

Git records deletion of `ContextResultView.swift` through the same `git add` command.

---

### Task 6: Documentation, Release Verification, and Local Installation

**Files:**
- Modify: `README.md`
- Modify: `docs/verification.md`
- Modify: `Resources/Info.plist`
- Modify: `Tests/CopilotRuntimeTests/RecognitionDocumentationTests.swift`

**Interfaces:**
- Documents: inline person/time/content display, inference icon, optional current-result correction, resizing, height bound, no separate result window, and local-only behavior.
- Packages: version `0.5.0`, build `7`.

- [ ] **Step 1: Add failing documentation/version tests**

Require README phrases equivalent to:

- `人物 · 时间 · 内容`
- `推断信息使用问号图标`
- `人工修改只影响当前识别结果`
- `识别结果直接显示在悬浮窗`
- `高度不超过微信主窗口`
- `宽度可在 300–520pt 调整`
- `不再打开独立识别结果窗口`

Add a test that reads `Resources/Info.plist` and asserts short version `0.5.0` and build `7`.

- [ ] **Step 2: Run documentation tests and verify RED**

```bash
swift test --disable-sandbox --filter RecognitionDocumentationTests
```

Expected: failures for missing inline-result wording and old version values.

- [ ] **Step 3: Update user-facing documentation and bundle version**

Rewrite the recognition-result section of README to describe the new inline behavior and inference limits. Remove instructions to click a document icon or open a result window. Update `docs/verification.md` with the new automated checks and explicit pending real-WeChat acceptance items. Set:

```xml
<key>CFBundleShortVersionString</key><string>0.5.0</string>
<key>CFBundleVersion</key><string>7</string>
```

Do not claim that inferred people/times are微信 metadata or verified facts.

- [ ] **Step 4: Run complete verification**

Run outside the restrictive test sandbox because Vision and NSPanel tests require real macOS services:

```bash
swift test --disable-sandbox
bash scripts/build-app.sh
codesign --verify --strict --verbose=2 build/AI秘书.app
git diff --check
```

Expected: all Runtime and Core tests pass; the Release build succeeds; codesign reports `valid on disk` and `satisfies its Designated Requirement`; diff check prints nothing.

- [ ] **Step 5: Perform an independent code review**

Review the complete diff against the design, focusing on OCR evidence preservation, no dropped blocks, old JSON, inference indicators, edit lifecycle, key-window behavior, panel bounds, no result-window creation, and privacy boundaries. Fix every Critical or Important finding with a new failing test before proceeding.

- [ ] **Step 6: Commit release-facing changes**

```bash
git add README.md docs/verification.md Resources/Info.plist Tests/CopilotRuntimeTests/RecognitionDocumentationTests.swift
git commit -m "docs: document inline structured messages"
```

- [ ] **Step 7: Install with a recoverable backup and verify**

After the user authorizes replacing the installed app:

1. Quit the current `/Applications/AI秘书.app`.
2. Create a unique `${TMPDIR}/ai-secretary-before-0.5.0.XXXXXX` directory with `mktemp -d`.
3. Move the installed bundle into that directory; do not delete it.
4. Copy `build/AI秘书.app` into `/Applications/AI秘书.app` and launch it.
5. Verify version/build with `plutil`, signature with `codesign`, and byte-level bundle equality with `diff -qr`.
6. Expect macOS to require renewed Accessibility permission because ad-hoc re-signing changes the designated-requirement cdhash; never claim live attachment until the running app reports permission and attaches.

- [ ] **Step 8: Run real UI acceptance**

Using a user-approved non-sensitive or synthetic chat:

- confirm a single and a group chat render all visible OCR messages inline;
- confirm person/time/content grouping and question-mark icons;
- edit one inferred person and one inferred time, confirm icon removal, then re-recognize and confirm corrections reset;
- resize width below/above bounds and confirm clamping to 300/520pt;
- use a long visible message set and confirm the panel height never exceeds the WeChat main window while only the message list scrolls;
- collapse and re-recognize to confirm automatic re-expansion;
- confirm automatic expansion does not steal focus and explicit text editing can receive input;
- confirm no separate result window appears from the panel or menu.

Record any real-layout mismatch as an observed fixture and adjust only the parser thresholds needed to cover it with a regression test.

---

## Final Success Criteria

- Every visible OCR content block is represented in one structured message without duplication.
- The inline panel shows person, time, and content immediately after recognition, with explicit visual uncertainty and optional current-result-only correction.
- The user can resize width within 300–520pt; expanded height never exceeds the WeChat main window or visible screen.
- Results require no separate window, and automatic behavior never steals WeChat focus.
- Old JSON, existing capture/OCR, automatic/manual recognition, pinned-window behavior, cancellation, permissions, and privacy tests remain green.
- The signed `0.5.0 (7)` app is installed only after full verification and explicit authorization, with a recoverable previous bundle.
