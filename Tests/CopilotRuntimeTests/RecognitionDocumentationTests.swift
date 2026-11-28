import XCTest

final class RecognitionDocumentationTests: XCTestCase {
    func testReadmeDescribesCurrentTriggerLayoutAndIdentityRules() throws {
        let readme = try source("README.md")
        for phrase in ["默认开启自动识别", "当前可见且未最小化的微信主窗口", "左侧 30% 会话列表",
                       "左键", "手动识别", "没有应用内首次确认", "自动检测 → 已保存布局 → 默认布局",
                       "同名同类型", "最近更新", "真实微信 group ID", "锁定最初识别到的微信主窗口",
                       "图片、视频或小程序辅助窗口"] {
            XCTAssertTrue(readme.contains(phrase), "Missing documented rule: \(phrase)")
        }
        for stale in ["首次本进程识别会解释范围", "绝不静默合并", "同名会话存在冲突时必须手动选择",
                      "用户点击识别后才截取", "定位不可靠时点击感叹号气泡", "可暂停、恢复"] {
            XCTAssertFalse(readme.contains(stale), "Outdated instruction: \(stale)")
        }
    }

    func testPermissionExplanationDisclosesBothTriggersAndGPTImageUploadConsent() throws {
        let permission = try source("AISecretary/Permission/PermissionManager.swift")
        for phrase in ["自动识别默认开启", "当前可见且未最小化的微信主窗口左侧 30% 会话列表内左键点击",
                       "手动识别", "没有应用内首次确认", "默认只在本机处理，不上传或保存截图",
                       "单独开启 GPT 图片识别", "当前可见消息区域图像会通过本机已登录的 Codex CLI 交给模型分类"] {
            XCTAssertTrue(permission.contains(phrase), "Missing permission disclosure: \(phrase)")
        }
        XCTAssertFalse(permission.contains("只在你点击识别时"))
    }

    func testReadmeSeparatesTitleInvalidationFromCancellingPendingClicks() throws {
        let readme = try source("README.md")
        XCTAssertTrue(readme.contains("同一窗口的标题变化不会独立触发识别"))
        XCTAssertTrue(readme.contains("有效点击已进入防抖时保留该等待，并在延迟结束后识别最新标题对应的窗口"))
        XCTAssertTrue(readme.contains("标题变化仍会作废已经开始的识别任务"))
        XCTAssertFalse(readme.contains("切换应用/窗口或窗口标题变化会取消旧等待"))
    }

    func testReadmeDescribesInlineStructuredRecognitionResults() throws {
        let readme = try source("README.md")
        for phrase in ["已加密保存并按顺序拼接的文字", "同一列表", "推断信息使用问号图标",
                       "已归档文字的人工修改会写回加密归档", "高度不超过微信主窗口",
                       "宽度可在 300–520pt 调整"] {
            XCTAssertTrue(readme.contains(phrase), "Missing inline-result documentation: \(phrase)")
        }
    }

    func testBundleVersionIsZeroPointFiveThreeBuildFiftyFive() throws {
        let data = try Data(contentsOf: sourceURL("Resources/Info.plist"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "0.5.3")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "57")
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: sourceURL(path))
    }

    private func sourceURL(_ path: String) -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent(path)
    }
}
