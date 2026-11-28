# Automatic Chat Recognition Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add click-triggered automatic WeChat OCR while preserving an always-visible, independent manual-recognition control.

**Architecture:** A small AppKit event monitor reports global left-click coordinates, a pure hit-test limits automatic work to the left 30% of the current visible WeChat window, and `CopilotModel` owns debounce and automatic/manual task coordination. `ContextManager` keeps the existing ScreenCaptureKit and Vision pipeline but resolves layouts and local sessions automatically instead of entering confirmation states.

**Tech Stack:** Swift 5.9, SwiftUI, AppKit, Accessibility API, ScreenCaptureKit, Vision, XCTest; existing AXSwift dependency only.

## Global Constraints

- Do not read the WeChat database, cache, or private protocol.
- Do not inject, Hook, or modify the WeChat client.
- Do not monitor keyboard input.
- Automatic recognition triggers only after a left click in the current WeChat window's left 30% conversation-list region.
- New messages, timers, window movement, window resizing, and minimized windows must not trigger OCR.
- Turning automatic recognition off must keep the floating panel visible and attached; manual recognition remains available.
- Do not save screenshots or upload OCR content.
- Add no third-party dependency.

---

### Task 1: Conversation Click Boundary and Event Monitor

**Files:**
- Create: `AISecretary/Context/ConversationClickMonitor.swift`
- Create: `Tests/CopilotRuntimeTests/ConversationClickMonitorTests.swift`

**Interfaces:**
- Produces: `ConversationClickRegion.contains(_:windowFrame:sidebarFraction:) -> Bool`
- Produces: `ConversationClickMonitoring.start(handler:)` and `stop()`
- Produces: `ConversationClickMonitor`, the AppKit global-left-click implementation

- [ ] **Step 1: Write the failing hit-test tests**

```swift
import XCTest
@testable import CopilotRuntime

final class ConversationClickMonitorTests: XCTestCase {
    private let frame = CGRect(x: 100, y: 80, width: 600, height: 500)

    func testConversationListIncludesOnlyLeftThirtyPercentOfWindow() {
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 150, y: 200), windowFrame: frame))
        XCTAssertTrue(ConversationClickRegion.contains(CGPoint(x: 279, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 281, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 99, y: 200), windowFrame: frame))
        XCTAssertFalse(ConversationClickRegion.contains(CGPoint(x: 150, y: 581), windowFrame: frame))
    }

    func testInvalidWindowCannotMatchAConversationClick() {
        XCTAssertFalse(ConversationClickRegion.contains(.zero, windowFrame: .zero))
    }
}
```

- [ ] **Step 2: Run the focused test and verify RED**

Run: `swift test --filter ConversationClickMonitorTests`

Expected: compilation fails because `ConversationClickRegion` does not exist.

- [ ] **Step 3: Add the minimal pure hit-test and monitor**

```swift
import AppKit

enum ConversationClickRegion {
    static func contains(_ point: CGPoint, windowFrame: CGRect,
                         sidebarFraction: CGFloat = 0.30) -> Bool {
        guard windowFrame.width > 0, windowFrame.height > 0,
              windowFrame.contains(point) else { return false }
        return point.x < windowFrame.minX + windowFrame.width * sidebarFraction
    }
}

protocol ConversationClickMonitoring: AnyObject {
    func start(handler: @escaping (CGPoint) -> Void)
    func stop()
}

final class ConversationClickMonitor: ConversationClickMonitoring {
    private var token: Any?

    func start(handler: @escaping (CGPoint) -> Void) {
        stop()
        token = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let point = event.cgEvent?.location else { return }
            handler(point)
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    deinit { stop() }
}
```

- [ ] **Step 4: Run the focused test and verify GREEN**

Run: `swift test --filter ConversationClickMonitorTests`

Expected: 2 tests pass, 0 failures.

- [ ] **Step 5: Commit the tested unit**

```bash
git add AISecretary/Context/ConversationClickMonitor.swift Tests/CopilotRuntimeTests/ConversationClickMonitorTests.swift
git commit -m "feat: detect WeChat conversation clicks"
```

### Task 2: Remove Recognition Confirmation States From the Normal Pipeline

**Files:**
- Modify: `AISecretary/Context/ContextManager.swift`
- Modify: `Tests/CopilotRuntimeTests/ContextManagerTests.swift`

**Interfaces:**
- Consumes: existing `ChatLayout.manualSuggestion`, `LayoutCalibrationStore`, and `SessionRegistry`
- Produces: `ContextManager.start(_:)` that always selects a layout and resolves a local session without application-level confirmation

- [ ] **Step 1: Replace confirmation expectations with failing automatic-resolution tests**

Replace the unreliable-layout test with:

```swift
@MainActor func testUnreliableLayoutUsesDefaultCropWithoutConfirmation() async {
    let image = OCRFixture.image()
    var call = 0
    let manager = ContextManager(
        capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
        detectLayout: { _ in nil },
        recognize: { _ in
            defer { call += 1 }
            return [RecognizedBlock(text: call == 0 ? "项目群（8）" : "正文",
                                    confidence: 0.9, bounds: .zero)]
        }, registry: SessionRegistry(fileURL: temporaryRegistryURL()))

    await manager.start(target)?.value
    XCTAssertEqual(manager.state, .ready)
    XCTAssertFalse(manager.requiresUserAction)
    XCTAssertEqual(manager.result?.session?.displayName, "项目群")
    XCTAssertEqual(manager.result?.content, "正文")
}
```

Replace the duplicate-name confirmation test with:

```swift
@MainActor func testDuplicateNameUsesMostRecentlyUpdatedSession() async throws {
    let image = OCRFixture.image()
    let registry = SessionRegistry(fileURL: temporaryRegistryURL())
    let old = try registry.create(displayName: "项目群", type: .group, externalID: "A",
                                  now: Date(timeIntervalSince1970: 1))
    let recent = try registry.create(displayName: "项目群", type: .group, externalID: "B",
                                     now: Date(timeIntervalSince1970: 2))
    var call = 0
    let manager = ContextManager(
        capture: { _ in CapturedWindow(image: image, timestamp: Date()) },
        detectLayout: { _ in Self.layout },
        recognize: { _ in
            defer { call += 1 }
            return [RecognizedBlock(text: call == 0 ? "项目群（8）" : "正文",
                                    confidence: 0.9, bounds: .zero)]
        }, registry: registry)

    await manager.start(target)?.value
    XCTAssertNotEqual(old.localSessionID, recent.localSessionID)
    XCTAssertEqual(manager.state, .ready)
    XCTAssertEqual(manager.result?.session?.localSessionID, recent.localSessionID)
    XCTAssertFalse(manager.requiresUserAction)
}
```

Change the first-session test to expect `.ready` and an automatically created local session instead of `.resolvingSession`.

- [ ] **Step 2: Run the focused tests and verify RED**

Run: `swift test --filter ContextManagerTests`

Expected: tests fail because the manager enters `.calibrating` or `.resolvingSession`.

- [ ] **Step 3: Select a layout without prompting**

In `start(_:)`, replace the calibration branches with:

```swift
let detected = detectLayout(captured.image)
let saved = try calibrations.layout(for: target.bundleID)
let layout = detected ?? saved ?? .manualSuggestion
try await process(captured: captured, target: target, layout: layout, generation: current)
```

- [ ] **Step 4: Resolve the local session automatically**

Replace the final match branch in `process` with:

```swift
let matches = try registry.matches(displayName: title.displayName, type: title.type)
let record = try matches.max(by: { $0.updatedAt < $1.updatedAt })
    ?? registry.create(displayName: title.displayName, type: title.type, externalID: nil)
let session = SessionDescriptor(type: record.type, displayName: title.displayName,
                                localSessionID: record.localSessionID,
                                externalID: record.externalID,
                                identitySource: .screenHeader,
                                confidence: title.confidence)
result = WorkContext(target: target, capturedAt: captured.timestamp,
                     session: session, blocks: messageBlocks)
state = .ready
```

- [ ] **Step 5: Run tests and commit**

Run: `swift test --filter ContextManagerTests && swift test --filter CopilotRuntimeTests`

Expected: all selected tests pass with 0 failures.

```bash
git add AISecretary/Context/ContextManager.swift Tests/CopilotRuntimeTests/ContextManagerTests.swift
git commit -m "feat: resolve captured chats automatically"
```

### Task 3: Coordinate Automatic and Manual Recognition

**Files:**
- Modify: `AISecretary/App/CopilotModel.swift`
- Modify: `Tests/CopilotRuntimeTests/RecoveryTests.swift`

**Interfaces:**
- Consumes: `ConversationClickMonitoring` and `ConversationClickRegion.contains`
- Produces: `automaticRecognitionEnabled`, `toggleAutomaticRecognition()`, `handleConversationClick(at:)`, and immediate `recognizeCurrentWindow()`

- [ ] **Step 1: Add a fake monitor and failing coordinator tests**

Add this helper to `RecoveryTests.swift`:

```swift
private final class FakeConversationClickMonitor: ConversationClickMonitoring {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var handler: ((CGPoint) -> Void)?

    func start(handler: @escaping (CGPoint) -> Void) {
        startCount += 1
        self.handler = handler
    }
    func stop() { stopCount += 1; handler = nil }
    func click(_ point: CGPoint) { handler?(point) }
}
```

Add `testConversationListClickAutomaticallyStartsRecognition`: create a `ContextManager` whose capture closure fulfills an expectation and whose OCR returns `项目群（8）` then `正文`; inject PID `42`, zero delay, and the fake monitor; deliver a `600 x 500` WeChat snapshot at `(100, 80)`; call `handleConversationClick(at: CGPoint(x: 150, y: 200))`; assert capture starts once and the final context is `.ready` with `正文`.

Add `testTurningOffAutomaticRecognitionKeepsPanelAndManualTarget`: deliver the same snapshot, show the panel, call `toggleAutomaticRecognition()`, then assert `automaticRecognitionEnabled == false`, `panel.isVisible == true`, and `captureTarget != nil`.

Add an inverted-expectation test proving these inputs do not capture: a click at `x: 400`, a nil snapshot representing a minimized window, and automatic recognition disabled. Add a rapid-click test using a 50 ms delay and assert two clicks before the delay produce one capture.

- [ ] **Step 2: Run the focused tests and verify RED**

Run: `swift test --filter RecoveryTests`

Expected: compilation fails because the injected monitor, automatic state, and click handler do not exist.

- [ ] **Step 3: Inject state and dependencies**

Extend `CopilotModel` with:

```swift
private let clickMonitor: ConversationClickMonitoring
private let frontmostPID: () -> pid_t?
private let automaticDelayNanoseconds: UInt64
private var pendingAutomaticRecognition: Task<Void, Never>?
@Published var automaticRecognitionEnabled = true

init(context: ContextManager? = nil,
     screenCaptureAllowed: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
     clickMonitor: ConversationClickMonitoring = ConversationClickMonitor(),
     frontmostPID: @escaping () -> pid_t? = {
         NSWorkspace.shared.frontmostApplication?.processIdentifier
     },
     automaticDelayNanoseconds: UInt64 = 350_000_000) {
    self.context = context ?? ContextManager()
    self.screenCaptureAllowed = screenCaptureAllowed
    self.clickMonitor = clickMonitor
    self.frontmostPID = frontmostPID
    self.automaticDelayNanoseconds = automaticDelayNanoseconds
}
```

Start or stop the monitor through a private `syncClickMonitor()` whenever the app starts, trust changes, or the automatic toggle changes. The monitor handler must use `Task { @MainActor in ... }` before touching the model.

- [ ] **Step 4: Implement debounce and strict trigger checks**

```swift
func handleConversationClick(at point: CGPoint) {
    guard automaticRecognitionEnabled, trusted,
          let snapshot, snapshot.bundleID == "com.tencent.xinWeChat",
          frontmostPID() == snapshot.pid,
          ConversationClickRegion.contains(point, windowFrame: snapshot.axFrame) else { return }
    pendingAutomaticRecognition?.cancel()
    context.invalidate()
    let identity = snapshot.identity
    pendingAutomaticRecognition = Task { [weak self] in
        guard let self else { return }
        try? await Task.sleep(nanoseconds: automaticDelayNanoseconds)
        guard !Task.isCancelled, automaticRecognitionEnabled,
              let current = snapshot, current.identity == identity,
              current.bundleID == "com.tencent.xinWeChat",
              frontmostPID() == current.pid else { return }
        startRecognition()
    }
}

func toggleAutomaticRecognition() {
    automaticRecognitionEnabled.toggle()
    pendingAutomaticRecognition?.cancel()
    pendingAutomaticRecognition = nil
    if !automaticRecognitionEnabled { context.invalidate() }
    syncClickMonitor()
}
```

The delayed task must recheck that the snapshot still exists, so a hidden or minimized window cannot capture.

- [ ] **Step 5: Make manual recognition immediate and independent**

Delete `captureExplained` and the `NSAlert`. Implement:

```swift
func recognizeCurrentWindow() {
    pendingAutomaticRecognition?.cancel()
    pendingAutomaticRecognition = nil
    context.invalidate()
    startRecognition()
}

private func startRecognition() {
    guard let target = captureTarget, !context.isProcessing else { return }
    guard screenCaptureAllowed() else { context.fail(.permission); return }
    context.start(target)
}
```

Remove the existing `enabled` checks from `captureTarget`, `reconnect()`, and `receive(_:)`. Turning off automatic recognition must never call `reconnect()`, hide the panel, or disable the manual capture target. `stop()` remains application-termination cleanup and must stop the monitor and pending task.

- [ ] **Step 6: Run tests and commit**

Run: `swift test --filter RecoveryTests && swift test --filter CopilotRuntimeTests`

Expected: all selected tests pass with 0 failures.

```bash
git add AISecretary/App/CopilotModel.swift Tests/CopilotRuntimeTests/RecoveryTests.swift
git commit -m "feat: automate recognition on chat selection"
```

### Task 4: Expose Separate Automatic and Manual Controls

**Files:**
- Modify: `AISecretary/App/SecretaryView.swift`
- Modify: `AISecretary/App/AppDelegate.swift`
- Modify: `AISecretary/App/ContextResultView.swift`
- Modify: `README.md`
- Modify: `Resources/Info.plist`
- Test: `Tests/CopilotRuntimeTests/RecoveryTests.swift`

**Interfaces:**
- Consumes: `automaticRecognitionEnabled`, `toggleAutomaticRecognition()`, and `recognizeCurrentWindow()`
- Produces: distinct floating-panel and menu-bar controls

- [ ] **Step 1: Add and run a failing UI-copy regression test**

```swift
func testSecretaryViewSourceKeepsDistinctAutomaticAndManualControls() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("AISecretary/App/SecretaryView.swift"))
    XCTAssertTrue(source.contains("手动识别"))
    XCTAssertTrue(source.contains("自动开启"))
    XCTAssertTrue(source.contains("自动关闭"))
}
```

Run: `swift test --filter RecoveryTests/testSecretaryViewSourceKeepsDistinctAutomaticAndManualControls`

Expected: FAIL because the labels are absent.

- [ ] **Step 2: Update floating-panel controls and copy**

Show a primary `手动识别` button plus a separate bordered automatic button labeled `自动开启` or `自动关闭`. Disable only manual recognition when there is no capture target or `context.isProcessing`. Remove the `requiresUserAction` branch.

Use this status ordering:

```swift
if !model.trusted { return "仅获取应用和窗口位置。请在系统设置中允许辅助功能。" }
if context.isProcessing { return context.state.message }
if model.captureTarget == nil { return model.status }
if !model.automaticRecognitionEnabled { return "自动识别已关闭 · 可手动识别" }
if context.result != nil { return "文字已识别 · 点击微信会话可更新" }
return "点击微信会话后自动识别"
```

- [ ] **Step 3: Update menu, result help, README, and version**

Change the menu item to `关闭自动识别` / `开启自动识别` and route it to `toggleAutomaticRecognition()`. Keep `恢复吸附位置` independent. Change result help from “只在点击时” to “自动或手动触发时”, and the idle message to `点击微信会话自动识别，或点击“手动识别”。`.

Document both modes, the minimized-window rule, and the local-ID limitation in README. Set `CFBundleShortVersionString` to `0.4.0` and `CFBundleVersion` to `6`.

- [ ] **Step 4: Run full verification**

Run:

```bash
swift test
bash scripts/build-app.sh
codesign --verify --strict --verbose=2 build/AI秘书.app
git diff --check
```

Expected: all tests pass, the release build succeeds, codesign reports `valid on disk` and `satisfies its Designated Requirement`, and `git diff --check` prints nothing.

- [ ] **Step 5: Commit the release-facing changes**

```bash
git add AISecretary/App/SecretaryView.swift AISecretary/App/AppDelegate.swift AISecretary/App/ContextResultView.swift Tests/CopilotRuntimeTests/RecoveryTests.swift README.md Resources/Info.plist
git commit -m "feat: add automatic and manual recognition modes"
```

### Task 5: Install and Perform Privacy-Safe Acceptance

**Files:**
- Verify: `build/AI秘书.app`
- Install: `/Applications/AI秘书.app`

**Interfaces:**
- Consumes: verified 0.4.0 bundle
- Produces: recoverable installation with the previous app backed up under `${TMPDIR}`

- [ ] **Step 1: Back up, install, and launch**

Create `${TMPDIR}/ai-secretary-before-0.4.0.XXXXXX`, quit the current app, move the installed bundle into that directory, copy `build/AI秘书.app` to `/Applications/AI秘书.app`, and launch it.

- [ ] **Step 2: Verify the installed artifact**

Run `plutil` for both version keys, `codesign --verify --strict --verbose=2 /Applications/AI秘书.app`, and `diff -qr build/AI秘书.app /Applications/AI秘书.app`.

Expected: version `0.4.0`, build `6`, valid signature, and no bundle differences.

- [ ] **Step 3: Inspect controls without reading chat content**

Confirm through the installed app's accessibility tree that the panel exposes `手动识别` and the automatic toggle. Toggle automatic recognition off and on and confirm the panel remains visible. Do not trigger OCR against a real chat; hand the final click-to-recognize check to the user.

- [ ] **Step 4: Confirm repository state**

Run: `git status --short && git log -5 --oneline`

Expected: clean working tree and all implementation commits visible on `main`.
