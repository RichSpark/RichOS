import AppKit

/// The viewfinder from RichGlance's app icon, for the places that stand for the app itself.
public enum GlanceViewfinder {
    /// The menu bar item's size in points, the same 18 points as RichScribe's item.
    public static let menuBarPoints: CGFloat = 18

    /// The viewfinder in black on clear, which macOS tints as a template for a light or dark menu bar.
    public static func templateImage(points: CGFloat = menuBarPoints) -> NSImage {
        let image = NSImage(size: NSSize(width: points, height: points), flipped: true) { rect in
            NSColor.black.setFill()
            path(fitting: rect).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "RichGlance"
        return image
    }

    /// The icon's viewfinder (a cross between four corner brackets, 256 units square), drawn
    /// 16 points wide in an 18-point `rect`: every bar is then 2 points wide and covers whole
    /// pixels at 1x and 2x.
    static func path(fitting rect: NSRect) -> NSBezierPath {
        let viewfinder = NSBezierPath()
        for (x, y) in [(1, 1), (-1, 1), (1, -1), (-1, -1)] as [(CGFloat, CGFloat)] {
            let corner = topLeftCorner()
            // Mirrored about the drawing's center for the other three corners.
            var mirror = AffineTransform(translationByX: 128, byY: 128)
            mirror.scale(x: x, y: y)
            mirror.translate(x: -128, y: -128)
            corner.transform(using: mirror)
            viewfinder.append(corner)
        }
        viewfinder.append(cross())
        var transform = AffineTransform(translationByX: rect.midX, byY: rect.midY)
        transform.scale(rect.width * 16 / 18 / 256)
        transform.translate(x: -128, y: -128)
        viewfinder.transform(using: transform)
        return viewfinder
    }

    private static func topLeftCorner() -> NSBezierPath {
        let p = { (x: CGFloat, y: CGFloat) in NSPoint(x: x, y: y) }
        let corner = NSBezierPath()
        corner.move(to: p(72, 0))
        corner.line(to: p(17, 0))
        corner.curve(to: p(0, 17), controlPoint1: p(8.8, 0), controlPoint2: p(0, 7.7))
        corner.line(to: p(0, 72))
        corner.curve(to: p(8, 80), controlPoint1: p(0, 76.4), controlPoint2: p(3.6, 80))
        corner.line(to: p(24, 80))
        corner.curve(to: p(32, 72), controlPoint1: p(28.4, 80), controlPoint2: p(32, 76.4))
        corner.line(to: p(32, 37))
        corner.curve(to: p(37, 32), controlPoint1: p(32, 32.4), controlPoint2: p(32.4, 32))
        corner.line(to: p(72, 32))
        corner.curve(to: p(80, 24), controlPoint1: p(76.4, 32), controlPoint2: p(80, 28.4))
        corner.line(to: p(80, 8))
        corner.curve(to: p(72, 0), controlPoint1: p(80, 3.6), controlPoint2: p(76.4, 0))
        corner.close()
        return corner
    }

    private static func cross() -> NSBezierPath {
        let p = { (x: CGFloat, y: CGFloat) in NSPoint(x: x, y: y) }
        let cross = NSBezierPath()
        cross.move(to: p(184, 112))
        cross.line(to: p(144, 112))
        cross.line(to: p(144, 72))
        cross.curve(to: p(136, 64), controlPoint1: p(144, 67.6), controlPoint2: p(140.4, 64))
        cross.line(to: p(120, 64))
        cross.curve(to: p(112, 72), controlPoint1: p(115.6, 64), controlPoint2: p(112, 67.6))
        cross.line(to: p(112, 112))
        cross.line(to: p(72, 112))
        cross.curve(to: p(64, 120), controlPoint1: p(67.6, 112), controlPoint2: p(64, 115.6))
        cross.line(to: p(64, 136))
        cross.curve(to: p(72, 144), controlPoint1: p(64, 140.4), controlPoint2: p(67.6, 144))
        cross.line(to: p(112, 144))
        cross.line(to: p(112, 184))
        cross.curve(to: p(120, 192), controlPoint1: p(112, 188.4), controlPoint2: p(115.6, 192))
        cross.line(to: p(136, 192))
        cross.curve(to: p(144, 184), controlPoint1: p(140.4, 192), controlPoint2: p(144, 188.4))
        cross.line(to: p(144, 144))
        cross.line(to: p(184, 144))
        cross.curve(to: p(192, 136), controlPoint1: p(188.4, 144), controlPoint2: p(192, 140.4))
        cross.line(to: p(192, 120))
        cross.curve(to: p(184, 112), controlPoint1: p(192, 115.6), controlPoint2: p(188.4, 112))
        cross.close()
        return cross
    }
}
