import Foundation
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// Pure CoreGraphics + ImageIO + CoreText 600×600 PNG playlist cover generator (zero AppKit).
/// Port of `mediasage-roon/backend/covers.py`: 2×2 album-art collage with a dark bottom band,
/// bold title, and optional subtitle. Compiles cleanly on both macOS 14 and iOS 17.
public enum PlaylistCoverRenderer {

    public static let size = 600

    public static func render(images: [Data], title: String, subtitle: String = "") -> Data? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Background fill (#1E1E24)
        ctx.setFillColor(red: 30.0 / 255.0, green: 30.0 / 255.0, blue: 36.0 / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        // Decode up to 4 album art images
        let cgImages = images.compactMap { data -> CGImage? in
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }

        if cgImages.count >= 4 {
            let half = CGFloat(size) / 2.0
            let rects = [
                CGRect(x: 0, y: half, width: half, height: half),     // top-left
                CGRect(x: half, y: half, width: half, height: half),  // top-right
                CGRect(x: 0, y: 0, width: half, height: half),        // bottom-left
                CGRect(x: half, y: 0, width: half, height: half),     // bottom-right
            ]
            for (img, rect) in zip(cgImages.prefix(4), rects) {
                ctx.draw(img, in: rect)
            }
        } else if let single = cgImages.first {
            ctx.draw(single, in: CGRect(x: 0, y: 0, width: size, height: size))
        }

        // Bottom dark gradient band (170px tall in bottom-up CoreGraphics coordinates)
        let bandColors = [
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.85),
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.0),
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: bandColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: 185),
                options: []
            )
        }

        // Draw title with auto-shrinking font size
        let maxWidth = CGFloat(size - 60)
        var fontSize: CGFloat = 52
        var titleLine = makeLine(text: title, fontSize: fontSize, bold: true)
        while fontSize > 26 && CTLineGetTypographicBounds(titleLine, nil, nil, nil) > maxWidth {
            fontSize -= 4
            titleLine = makeLine(text: title, fontSize: fontSize, bold: true)
        }
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 30, y: subtitle.isEmpty ? 38 : 54)
        CTLineDraw(titleLine, ctx)

        if !subtitle.isEmpty {
            let subLine = makeLine(text: subtitle, fontSize: 22, bold: false, alpha: 0.86)
            ctx.textPosition = CGPoint(x: 32, y: 24)
            CTLineDraw(subLine, ctx)
        }

        guard let outImage = ctx.makeImage() else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(dest, outImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private static func makeLine(text: String, fontSize: CGFloat, bold: Bool, alpha: CGFloat = 1.0) -> CTLine {
        let name = bold ? "Helvetica-Bold" : "Helvetica"
        let font = CTFontCreateWithName(name as CFString, fontSize, nil)
        let color = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: alpha)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        return CTLineCreateWithAttributedString(attrStr)
    }
}
#else
public enum PlaylistCoverRenderer {
    public static let size = 600
    public static func render(images: [Data], title: String, subtitle: String = "") -> Data? { nil }
}
#endif
