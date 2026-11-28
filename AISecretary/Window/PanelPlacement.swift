import Foundation
import CoreGraphics

public struct Placement {
    public let frame: CGRect
    public let compact: Bool
}

public enum PanelPlacement {
    public static func screen(for target: CGRect, screens: [CGRect]) -> CGRect? {
        guard target.width > 0, target.height > 0,
              [target.minX, target.minY, target.maxX, target.maxY].allSatisfy({ $0.isFinite }),
              let screen = screens.filter({ $0.width > 0 && $0.height > 0 }).max(by: {
                  let a = target.intersection($0), b = target.intersection($1)
                  let areaA = a.isNull ? 0 : a.width * a.height
                  let areaB = b.isNull ? 0 : b.width * b.height
                  if areaA == areaB {
                      return distance(target, $0) > distance(target, $1)
                  }
                  return areaA < areaB
              }) else { return nil }
        return screen
    }

    public static func place(target: CGRect, screens: [CGRect],
                             panelSize: CGSize = CGSize(width: 320, height: 220)) -> Placement? {
        guard let screen = screen(for: target, screens: screens),
              panelSize.width.isFinite, panelSize.height.isFinite,
              panelSize.width > 0, panelSize.height > 0 else { return nil }

        let gap: CGFloat = 0
        let width = min(PanelSizePolicy.clampedWidth(panelSize.width), screen.width)
        let rightFits = target.maxX + gap + width <= screen.maxX
        let leftFits = target.minX - gap - width >= screen.minX
        let compact = (!rightFits && !leftFits) || screen.height < 220 || screen.width < 320
        let height = min(panelSize.height, target.height, screen.height)
        let compactHeight = compact && panelSize.height <= PanelSizePolicy.collapsedHeight
        let size = CGSize(width: width, height: compactHeight ? min(height, 112) : height)
        let x: CGFloat
        if compact { x = target.maxX - size.width - gap }
        else if rightFits { x = target.maxX + gap }
        else { x = target.minX - gap - size.width }

        let frame = CGRect(x: min(max(x, screen.minX), screen.maxX - size.width),
                           y: min(max(target.maxY - size.height, screen.minY), screen.maxY - size.height),
                           width: size.width, height: size.height)
        return Placement(frame: frame, compact: compact)
    }

    public static func fromAX(_ frame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = a.midX - b.midX, dy = a.midY - b.midY
        return dx * dx + dy * dy
    }
}
