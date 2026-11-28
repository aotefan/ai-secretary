# 可见聊天近 24 小时同步与全量归档 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用户手动启动当前微信会话的近 24 小时可见窗口同步；逐条加密保存读到的消息，跨页、跨次增量去重，并准确报告覆盖程度。

**Architecture:** 在现有 `ScreenProvider`/`ChatLayoutDetector`/`OCRProvider`/`ChatMessageParser` 旁建立独立 `ChatSyncCoordinator`；原有单屏自动/手动识别保持不变。同步器只操作已验证的微信主窗口，按“最新页→重叠向上滚动→边界或锚点”的状态机扫描；逐页解析后由纯函数拼接，事务写入 SQLCipher 归档。`SessionRegistry` 的 UUID 是本地身份，不当作微信 ID。

**Tech Stack:** Swift 6.4 toolchain；项目 `Package.swift` 最低 macOS 14 / Swift tools 5.9；SwiftUI、ScreenCaptureKit、Vision、AppKit、Security/Keychain、官方 SQLCipher.swift Community Edition、XCTest。

## Global Constraints

- 不注入/Hook/修改微信，不读微信数据库、缓存、协议或 AX 聊天正文；仅在用户启动同步后操作当前可见且未最小化的微信主窗口。
- 截图、OCR 和媒体像素仅在本机内存；不保存截图或媒体二进制，本计划无 Jev/GPT 请求。
- 用户可取消；会话/主窗口变化、微信失焦/隐藏/最小化、权限撤销或用户操作微信时停止；不能验证恢复位置时不盲滚。
- “近 24 小时”以同步开始时刻为终点；缺少可靠时间边界只能报告部分完成。
- 每条读到的消息原文须归档；图片、视频、链接只保留类型标签，内部文案不作为消息正文。
- 不将同名标题或单条相同文本当成唯一 ID；歧义时请求用户选本地会话，不能静默合并完整历史。
- SQLCipher 集成不成功就停止归档阶段，不回退为明文持久化；计划采用 2026-09-23 官方 `SQLCipher.swift` 的 `4.19.0`，许可证文本和动态库打包须复核。

---

## 文件结构

`AISecretary/Sync/` 放同步状态机、媒体分类/遮罩、跨页拼接和时间边界；`AISecretary/Archive/` 放记录模型、Keychain 密钥及 SQLCipher 存储。仅在接线任务修改 `CopilotModel.swift`、`SecretaryView.swift`、`ContextManager.swift`；原有识别入口不重写。新测试分别放 `Tests/CopilotRuntimeTests/ChatSync*Tests.swift`、`ArchiveStoreTests.swift`。`Package.swift`、`scripts/build-app.sh`、`THIRD_PARTY_NOTICES.md` 仅在 SQLCipher 任务修改。

### Task 1: 官方 SQLCipher 可运行的加密归档底座

**Files:** Modify `Package.swift`, `Package.resolved`, `scripts/build-app.sh`, `THIRD_PARTY_NOTICES.md`; create `AISecretary/Archive/ArchiveKeyStore.swift`, `AISecretary/Archive/ArchiveStore.swift`, `Tests/CopilotRuntimeTests/ArchiveStoreTests.swift`。

**Interfaces:** `ArchiveKeyStore.loadOrCreate() throws -> Data`；`ArchiveStore.init(url:key:) throws`；`ArchiveStore.verify() throws`；`ArchiveStore.execute(_ sql: String) throws`（仅用于 schema 与测试，消息值必须 prepared bind）；`ArchiveStore.close()`。存储文件在 Application Support/AI秘书，测试允许注入临时 URL 与固定 32 字节密钥。`ArchiveStore` 串行化 SQLite 访问，不在日志输出密钥/聊天内容。

- [ ] **Step 1: 先写加密与错误密钥的失败测试。** 测试创建库、写入测试字符串、关闭并检查文件不含明文，再以错误密钥打开原路径，断言抛错且文件字节不变；Keychain 密钥丢失但数据库存在时不得生成新密钥覆盖原库。测试骨架：

```swift
let url = temporaryDirectory.appendingPathComponent("archive.sqlite")
let key = Data(repeating: 0x2a, count: 32)
let store = try ArchiveStore(url: url, key: key)
try store.verify()
try store.execute("CREATE TABLE probe (value TEXT NOT NULL)")
try store.execute("INSERT INTO probe VALUES ('private-fixture-text')")
store.close()
let originalEncryptedBytes = try Data(contentsOf: url)
XCTAssertNil(originalEncryptedBytes.range(of: Data("private-fixture-text".utf8)))
XCTAssertThrowsError(try ArchiveStore(url: url, key: Data(repeating: 0x7b, count: 32)))
XCTAssertEqual(try Data(contentsOf: url), originalEncryptedBytes)
```

- [ ] **Step 2: 运行 `swift test --filter ArchiveStoreTests`，确认 RED 是缺少归档接口，而非测试环境无权限。**
- [ ] **Step 3: 在 `Package.swift` 加官方 `https://github.com/sqlcipher/SQLCipher.swift.git` 的 `exact: "4.19.0"` 依赖和 `CopilotRuntime` 产品依赖；为 C 接口设 `SQLITE_HAS_CODEC`。** 不用不受维护的 fork；检查其最低 Swift 与当前工具链兼容。Keychain 用 `SecItemCopyMatching`、`SecItemAdd`，库已存在但 Keychain 无密钥时返回专门错误。SQLCipher 以 `sqlite3_key` 设置密钥后立即执行 `PRAGMA cipher_integrity_check`/读 `sqlite_master`；错误密钥不能触发建新库。
- [ ] **Step 4: 运行 `swift test --filter ArchiveStoreTests`、`bash scripts/build-app.sh`、`codesign --verify --strict build/AI秘书.app`；检查 `.app` 内 SQLCipher 动态库实际可加载、加密文件不含测试明文，且 `THIRD_PARTY_NOTICES.md` 载入 BSD-style 许可证全文。** 若任何一项失败，保留失败证据并停在本任务，不继续明文归档。
- [ ] **Step 5: `git add Package.swift Package.resolved scripts/build-app.sh THIRD_PARTY_NOTICES.md AISecretary/Archive Tests/CopilotRuntimeTests/ArchiveStoreTests.swift` 并提交 `feat: add encrypted chat archive foundation`。**

### Task 2: 原始消息、观察证据与事务化归档

**Files:** Create `AISecretary/Archive/ArchivedMessage.swift`, `AISecretary/Archive/ArchiveRepository.swift`, `Tests/CopilotRuntimeTests/ArchiveRepositoryTests.swift`; modify `AISecretary/Archive/ArchiveStore.swift`。

**Interfaces:** `ArchivedMessage` 含 `id`, `sessionID`, `direction`, `senderRaw`, `senderCorrection`, `timeRaw`, `timeConfirmed`, `capturedAt`, `contentRaw`, `kind`, `sourcePage`, `sourceBlockIndexes`, `dedupeState`, `firstSeenAt`, `lastSeenAt`；`MessageKind = text|image|video|link|unknownMedia`。`ArchiveRepository.insertPage(_:sessionID:syncID:) throws -> [UUID]` 在同一事务写入整页并返回新增 ID；`messages(sessionID:) throws -> [ArchivedMessage]`；`message(id:) throws -> ArchivedMessage?`；`deleteSession(_:) throws`。

- [ ] **Step 1: 写失败测试：两条相同“收到”都保留；一页写入中故意失败则零条新增；人工修正不覆盖原始 OCR；删会话只删对应会话的消息。**

```swift
XCTAssertEqual(try repository.messages(sessionID: first).map(\.contentRaw), ["收到", "收到"])
XCTAssertEqual(try repository.messages(sessionID: second).count, 1)
XCTAssertEqual(try repository.message(id: correctedID)?.senderRaw, "未确定人物")
XCTAssertEqual(try repository.message(id: correctedID)?.senderCorrection, "张总")
```

- [ ] **Step 2: 运行 `swift test --filter ArchiveRepositoryTests`，确认 RED。**
- [ ] **Step 3: 用 SQLCipher C API 的 prepared statements 和事务实现 `session`、`message`、`sync_run`、`observation` 表；UUID 唯一，`session_id + order_index` 有索引。** JSON 编码只用于明确可扩展的证据字段，不用字符串拼接 SQL；schema 版本迁移前复制原库并验证可读，迁移失败保留原件。
- [ ] **Step 4: 运行该测试和 `swift test`，确认重复文本、事务回滚和原始值保存通过；提交 `feat: persist observed chat messages transactionally`。**

### Task 3: 媒体区域先分类遮罩，正文后 OCR

**Files:** Create `AISecretary/Sync/VisibleMediaDetector.swift`, `AISecretary/Sync/MaskedMessagePage.swift`, `Tests/CopilotRuntimeTests/VisibleMediaDetectorTests.swift`; modify `AISecretary/Context/ChatMessage.swift`, `AISecretary/Context/ChatMessageParser.swift`, `AISecretary/Context/WorkContext.swift`, `Tests/CopilotRuntimeTests/ChatMessageParserTests.swift`。

**Interfaces:** `VisibleMediaDetector.detect(in: CGImage) -> [MediaRegion]`，`MediaRegion(kind: MessageKind, bounds: CGRect, evidence: MediaEvidence)`，`MediaEvidence = playControl|imageCard|linkCard|uncertainCard`；`MaskedMessagePage.make(image:regions:) -> CGImage`。坐标为消息裁剪图左下原点；只在有可靠视觉证据时给 `image/video/link`，否则 `unknownMedia`。`ChatMessage.kind` 解码旧 JSON 时默认为 `text`。

- [ ] **Step 1: 用用户提供截图的匿名化/合成 fixture 写失败测试：视频海报的“路演大会/10月3日/11:17”不出现在消息正文；图片内部文案和链接预览内部文案同理；普通气泡仍完整；不确定卡片是 `unknownMedia`。** 不把用户临时绝对路径写入测试。
- [ ] **Step 2: 运行 `swift test --filter VisibleMediaDetectorTests` 与相关 `ChatMessageParserTests`，确认 RED。**
- [ ] **Step 3: 复用 `GrayPixels`、Vision 的矩形/文字观察与现有气泡几何；以可见卡片边界和明确的播放/链接样式分类，先在副本上遮罩整块卡片，再 OCR 剩余正文。** 媒体记录只生一个标签；检测不确定时选择 `unknownMedia`，不猜正文或说话人。将现有单屏识别也接到同一遮罩顺序，避免旧入口继续把海报文字当消息。
- [ ] **Step 4: 运行 `swift test --filter VisibleMediaDetectorTests`、`swift test --filter ChatMessageParserTests` 与全量 `swift test`；手工对照三张脱敏截图后提交 `feat: label visible media without OCRing previews`。**

### Task 4: 跨屏重叠、连续锚点与 24 小时边界

**Files:** Create `AISecretary/Sync/PageStitcher.swift`, `AISecretary/Sync/SyncBoundary.swift`, `Tests/CopilotRuntimeTests/PageStitcherTests.swift`, `Tests/CopilotRuntimeTests/SyncBoundaryTests.swift`。

**Interfaces:** `ObservedPage(id: UUID, capturedAt: Date, messages: [ArchivedMessage], confirmedTimeLabels: [String], imageSignature: Data)`；`PageStitcher.append(_ page: ObservedPage) -> StitchResult`；`StitchResult` 保留 `newMessages: [ArchivedMessage]`、有序候选、重叠证据及疑似重复标记；`SyncBoundary.evaluate(pages:archived:startedAt:) -> BoundaryDecision` 返回 `.continue`, `.complete(reason:)`, `.partial(reason:)`，其中 `coverage = complete|partial`。时间由可见时间标签解析，不把采集时间冒充消息时间。

- [ ] **Step 1: 写 RED 测试：两页重叠同消息只增一次；同人两次“收到”不可凭文本哈希折叠；新消息超过一屏仍从最新页追到旧连续锚点；单条锚点不够可靠；无可靠时间时只报部分完成。**

```swift
XCTAssertEqual(stitcher.append(overlappingPage).newMessages.count, 1)
XCTAssertEqual(stitcher.messages.filter { $0.contentRaw == "收到" }.count, 2)
XCTAssertEqual(boundaryWithoutConfirmedTime.coverage, .partial)
```

- [ ] **Step 2: 运行 `swift test --filter PageStitcherTests` 和 `swift test --filter SyncBoundaryTests`，确认 RED。**
- [ ] **Step 3: 只用连续多条顺序、方向/确定人物、可见时间、内容/媒体类型和相邻页重叠位置建立锚点；不可唯一匹配时保留候选并标记 `possibleDuplicate`。** 24 小时边界只接受可归属具体日期的可靠时间或会话顶部；“昨天 23:06”等相对标签按同步开始日期解释，歧义则部分完成。跨次重叠只更新 `lastSeenAt`，不重写原值/人工修正。
- [ ] **Step 4: 运行两个聚焦测试和全量 `swift test`，提交 `feat: stitch visible pages with conservative anchors`。**

### Task 5: 有界、可取消的微信可见区滚动状态机

**Files:** Create `AISecretary/Sync/ChatSyncCoordinator.swift`, `AISecretary/Sync/ChatScroller.swift`, `Tests/CopilotRuntimeTests/ChatSyncCoordinatorTests.swift`; modify `AISecretary/Context/ScreenProvider.swift` only if reusable capture API needs an injected seam。

**Interfaces:** `ChatSyncCoordinator.start(target: WindowCaptureTarget, startedAt: Date) -> Task<SyncReport, Never>?`；`cancel()`；`SyncReport(sessionID, insertedCount, scannedPages, coverage, reason)`。`ChatScroller` 只向现有 `ChatLayout.messageRegion` 内的屏幕坐标发送 CGEvent 滚轮事件，不遍历 AX 聊天正文；采集/窗口状态/用户输入均可注入测试。

- [ ] **Step 1: 用假的 capture、OCR、scroll 和窗口状态写 RED 测试：从历史页无法证实回到最新则失败；每页不足一页滚动且画面有重叠；换会话、失焦、最小化、撤权、用户操作、取消均停止；无画面进展只报部分完成；扫描最多 200 页且最长 120 秒。**
- [ ] **Step 2: 运行 `swift test --filter ChatSyncCoordinatorTests`，确认 RED。**
- [ ] **Step 3: 实现单任务状态机：开始时验证 `snapshot.isMainWindow`、Bundle ID、frontmost PID、唯一窗口匹配与权限；先通过受控向下滚动和画面变化证实最新位置，再向上每次不超过正文区高度的 70%，每页等待稳定并复验状态。** 通过全局鼠标/滚轮/键盘事件监测用户操作微信（不记录按键内容）；200 页/120 秒作为安全上限，到限为部分完成。只记录本任务发出的滚动位移；仅当窗口身份、会话和画面连续性仍可验证时尝试恢复，否则提示位置未恢复。
- [ ] **Step 4: 接入 Task 3 的先遮罩后 OCR、Task 4 的拼接/边界及 Task 2 的归档事务；只把拼接后最终有序候选提交，不把单页暂定 `newMessages` 直接永久写入。** 若取消/失败，仍将已读且无法消歧的候选以 `possibleDuplicate` 状态事务保存，不静默丢弃；已提交消息保持可读，覆盖状态不写 `complete`。已归档锚点的 `lastSeenAt` 更新须在同一事务落库，不覆盖原始 OCR 或人工修正。
- [ ] **Step 5: 运行聚焦测试和 `swift test`；提交 `feat: scan current visible chat with bounded scrolling`。**

### Task 6: 会话歧义、同步按钮与结果呈现

**Files:** Modify `AISecretary/App/CopilotModel.swift`, `AISecretary/App/SecretaryView.swift`, `AISecretary/App/SessionResolutionView.swift`, `AISecretary/Context/SessionRegistry.swift`, `README.md`; create `Tests/CopilotRuntimeTests/ChatSyncPresentationTests.swift`。

**Interfaces:** `CopilotModel.start24HourSync()`, `cancel24HourSync()`, `@Published private(set) var syncReport: SyncReport?`。独立于 `automaticRecognitionEnabled`；同名多候选/类型未知时复用现有确认视图，只有用户选旧记录或新建后才开始完整归档。

- [ ] **Step 1: 写 RED 测试：同名两群不自动合并；同步按钮不受自动识别开关影响；同步中可取消；`完整/部分完成/取消/失败` 与新增条数、页数准确；清除单屏识别结果不删除归档。**
- [ ] **Step 2: 运行 `swift test --filter ChatSyncPresentationTests`，确认 RED。**
- [ ] **Step 3: UI 加“同步近 24 小时”及“取消同步”，同步前显示滚动提示；报告显示扫描页数、新增数、覆盖范围、部分原因和未恢复位置。** 会话确认沿用 `SessionResolutionView` 的可见交互样式，但同步必须有自己的待确认状态，不复用目前不会触发的 `ContextManager.pendingSession`；确认时保留原始 OCR 标题。删除归档给主动操作入口及二次确认。保留现有“手动识别/自动关闭”语义和浮窗跟随，不把每次点击会话变成自动滚动。
- [ ] **Step 4: 运行聚焦测试、全量 `swift test`、`bash scripts/build-app.sh`、`codesign --verify --strict build/AI秘书.app`；手工在非敏感测试会话核验滚动/边界/重复同步/取消/恢复位置，未验收项写入 `docs/verification.md`。提交 `feat: expose deliberate 24-hour chat sync`。**

## 完成条件与交接

所有 Task 的 RED→GREEN 记录、全量测试、Release 构建、签名和真实微信手工验收分别记录。完成 Task 1 前不可宣称归档已加密；未做真实微信手工验收不可宣称自动滚动可靠。不要自动安装或替换 `/Applications/AI秘书.app`；先保存旧版并征得用户对安装测试的明确同意。AI 调用由下一份计划实现，不在本计划中偷接云端服务。
