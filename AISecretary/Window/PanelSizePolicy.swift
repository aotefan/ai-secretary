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
