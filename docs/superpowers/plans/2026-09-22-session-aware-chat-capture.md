# Session-Aware Chat Capture Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bind a locally identified WeChat session name to OCR text from only the visible chat body, without reading WeChat internals.

**Architecture:** Keep the existing one-shot ScreenCaptureKit capture. Add a deterministic image-layout stage that produces normalized header/message/composer regions, crop those regions before Vision OCR, then require a local session resolution before publishing `WorkContext`. Low-confidence layouts pause on an in-memory calibration model; session metadata persists locally but screenshots and message text do not.

**Tech Stack:** Swift 5.9, SwiftUI/AppKit, ScreenCaptureKit, Vision, XCTest; no new dependency.

## Global Constraints

- Do not inject into WeChat, read its databases, modify its client, or use private protocols.
- Do not silently fall back to whole-window OCR.
- Do not persist screenshots, OCR message text, or chat content.
- Keep the existing window-following and permission behavior unchanged.
- Use generated fixtures only; do not add real chat screenshots.
- The working directory is not a Git repository, so commit steps are intentionally omitted.

---

### Task 1: Layout model, detection, and cropping

**Files:**
- Create: `AISecretary/Context/ChatLayout.swift`
- Create: `AISecretary/Context/ChatLayoutDetector.swift`
- Create: `AISecretary/Context/ImageCropper.swift`
- Test: `Tests/CopilotRuntimeTests/ChatLayoutTests.swift`

**Interfaces:**
- Produces: `ChatLayout`, `ChatLayoutDetector.detect(_:)`, and `ImageCropper.crop(_:to:)`.

- [ ] Write generated-image tests for variable sidebar widths and message-region cropping.
- [ ] Run the focused tests and verify they fail because the types do not exist.
- [ ] Implement the normalized layout model, conservative edge detector, and coordinate-safe cropper.
- [ ] Run the focused tests and the existing runtime suite.

### Task 2: Session title parsing and local registry

**Files:**
- Create: `AISecretary/Context/SessionDescriptor.swift`
- Create: `AISecretary/Context/SessionRegistry.swift`
- Test: `Tests/CopilotRuntimeTests/SessionIdentityTests.swift`

**Interfaces:**
- Produces: `SessionTitleParser.parse(blocks:)`, `SessionRegistry.matches`, `SessionRegistry.create`, and `SessionRegistry.bindAlias`.

- [ ] Write tests for group-title suffix removal, unknown classification, exact reuse, same-name conflicts, aliases, external IDs, and corrupt-file protection.
- [ ] Run the focused tests and verify expected compile failures.
- [ ] Implement the minimum parser and atomic JSON registry needed by those tests.
- [ ] Run focused and full tests.

### Task 3: Session-aware capture state machine

**Files:**
- Modify: `AISecretary/Context/ContextManager.swift`
- Modify: `AISecretary/Context/WindowCaptureTarget.swift`
- Modify: `AISecretary/Context/WorkContext.swift`
- Test: `Tests/CopilotRuntimeTests/ContextManagerTests.swift`
- Test: `Tests/CopilotRuntimeTests/ContextTests.swift`

**Interfaces:**
- Consumes: `ChatLayout`, region cropping, title parsing, and registry records.
- Produces: calibration/resolution pending state, explicit confirmation methods, and session-bearing `WorkContext` JSON.

- [ ] Add failing tests proving header and body are recognized separately, layout failure pauses instead of whole-window OCR, confirmation is required, stale work is rejected, and legacy JSON still decodes.
- [ ] Run the tests and confirm behavior failures.
- [ ] Add the minimum state transitions and backward-compatible Codable model.
- [ ] Run focused and full tests.

### Task 4: Calibration and identity confirmation UI

**Files:**
- Modify: `AISecretary/App/CopilotModel.swift`
- Modify: `AISecretary/App/SecretaryView.swift`
- Modify: `AISecretary/App/ContextResultView.swift`
- Create: `AISecretary/App/ChatCalibrationView.swift`
- Create: `AISecretary/App/SessionResolutionView.swift`
- Test: `Tests/CopilotRuntimeTests/ContextResultTests.swift`

**Interfaces:**
- Consumes: pending screenshot/layout and pending session draft from `ContextManager`.
- Produces: user-confirmed boundaries and session identity without automatic focus stealing.

- [ ] Add failing lifecycle tests for actionable calibration/resolution states and background non-activation.
- [ ] Run focused tests and verify failures.
- [ ] Add boundary controls, masked preview, session type/name/external-ID fields, and existing/new-session choices.
- [ ] Update all privacy copy to state that only header and chat body are OCR'd.
- [ ] Run focused and full tests.

### Task 5: Build and acceptance verification

**Files:**
- Modify: `README.md`
- Modify: `docs/verification.md`

- [ ] Document the new local-session semantics and the absence of internal WeChat IDs.
- [ ] Run `swift test` and `swift build -c release`.
- [ ] Build the `.app` bundle with `scripts/build-app.sh` without installing over the existing application.
- [ ] Record which generated-fixture checks passed and which real-WeChat checks still require the user.
