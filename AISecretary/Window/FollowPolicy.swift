public enum FollowMode: String, CaseIterable {
    case weChat
    case activeApp
}

public enum FollowPolicy {
    public static func accepts(bundleID: String?, ownBundleID: String, mode: FollowMode) -> Bool {
        guard let bundleID, bundleID != ownBundleID else { return false }
        let excluded = ["com.apple.systempreferences", "com.apple.SecurityAgent", "com.apple.loginwindow", "com.apple.notificationcenterui"]
        guard !excluded.contains(bundleID) else { return false }
        return mode == .activeApp || bundleID == "com.tencent.xinWeChat"
    }
}
