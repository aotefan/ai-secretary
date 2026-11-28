import CoreGraphics

enum ImageCropper {
    /// `region` uses Vision coordinates: normalized values with an origin at bottom left.
    static func crop(_ image: CGImage, to region: CGRect) -> CGImage? {
        let normalized = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !normalized.isNull, normalized.width > 0, normalized.height > 0 else { return nil }

        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let minX = floor(normalized.minX * width)
        let maxX = ceil(normalized.maxX * width)
        let minY = floor((1 - normalized.maxY) * height)
        let maxY = ceil((1 - normalized.minY) * height)
        let pixels = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return image.cropping(to: pixels)
    }
}
