import Foundation
import CoreGraphics

struct WindowCaptureTarget: Equatable {
    let pid: pid_t
    let identity: UUID
    let appName: String
    let bundleID: String
    let title: String
    let frame: CGRect
}

struct CaptureCandidate {
    let id: UInt32
    let pid: pid_t
    let title: String?
    let frame: CGRect
}

enum ContextFailure: Error, Equatable {
    case permission, noWindow, ambiguousWindow, capture, layout, recognition, empty, header, sessionRegistry

    var message: String {
        switch self {
        case .permission: return "需要屏幕录制权限；授权后若仍不可用，请重启 AI秘书。"
        case .noWindow: return "目标窗口已变化或不可用，请回到微信后重试。"
        case .ambiguousWindow: return "无法唯一确定目标窗口，本次未截图。"
        case .capture: return "窗口截图失败，请检查权限并重试。"
        case .layout: return "无法可靠识别聊天区域，请手动校准后重试。"
        case .recognition: return "本地文字识别失败，请重试。"
        case .empty: return "没有识别到文字，请确认窗口中有清晰可见的文字。"
        case .header: return "没有可靠识别到当前会话名称，请手动确认。"
        case .sessionRegistry: return "本地会话记录无法读取；为避免错配，原文件未被覆盖。"
        }
    }
}

enum WindowMatcher {
    static func match(target: WindowCaptureTarget, candidates: [CaptureCandidate]) throws -> UInt32 {
        let sameFrame = candidates.filter { candidate in
            guard candidate.pid == target.pid, candidate.frame.width > 0, candidate.frame.height > 0 else { return false }
            let a = candidate.frame, b = target.frame
            guard abs(a.minX - b.minX) <= 2, abs(a.minY - b.minY) <= 2,
                  abs(a.width - b.width) <= 2, abs(a.height - b.height) <= 2 else { return false }
            return true
        }
        let matches = sameFrame.filter { candidate in
            guard let title = candidate.title, !title.isEmpty, !target.title.isEmpty,
                  target.title != "未提供窗口标题" else { return true }
            return title == target.title
        }
        // WeChat can update its ScreenCaptureKit title after AX pinned the same main window.
        // A unique PID+geometry candidate is still safe; never guess among multiple windows.
        if matches.isEmpty, target.bundleID == "com.tencent.xinWeChat", sameFrame.count == 1 {
            return sameFrame[0].id
        }
        guard !matches.isEmpty else { throw ContextFailure.noWindow }
        guard matches.count == 1 else { throw ContextFailure.ambiguousWindow }
        return matches[0].id
    }
}
