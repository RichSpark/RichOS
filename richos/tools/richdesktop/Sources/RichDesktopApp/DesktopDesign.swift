import AppKit

struct DesktopDesign {
    let light: Bool

    init(_ appearance: NSAppearance) {
        light = appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
    }

    var world: NSColor { color(0xDDD8CA, 0x060A13) }
    var ground: NSColor { color(0xEAE6DD, 0x0C1322) }
    var card: NSColor { color(0xFDFCF8, 0x182440) }
    var ink: NSColor { color(0x0C1322, 0xDFE4EE) }
    var soft: NSColor { color(0x555C6D, 0xB3BDCF) }
    var line: NSColor { color(0xC8C3B7, 0x374864) }
    var control: NSColor { color(0x767C8D, 0x6B7EA8) }
    var place: NSColor { color(0x5A6173, 0x6B7EA8) }
    var gold: NSColor { Self.rgb(0xC2A35C) }
    var goldText: NSColor { color(0x715715, 0xD6BA79) }
    var onGold: NSColor { Self.rgb(0x17120A) }
    var selection: NSColor { color(0xF3ECDA, 0x1B2335) }
    var attention: NSColor { color(0x8C4A1B, 0xE09A55) }
    var hover: NSColor { ink.withAlphaComponent(light ? 0.10 : 0.16) }
    var veil: NSColor { ground.withAlphaComponent(light ? 0.55 : 0.5) }

    func glass(solid: Bool, reduceTransparency: Bool) -> NSColor {
        color(0xFDFCF8, 0x141E34).withAlphaComponent(
            reduceTransparency ? 1 : solid ? (light ? 0.88 : 0.84) : (light ? 0.24 : 0.20))
    }

    func glassEdge(solid: Bool) -> NSColor {
        ink.withAlphaComponent(solid ? (light ? 0.40 : 0.34) : 0.20)
    }

    private func color(_ lightValue: UInt32, _ darkValue: UInt32) -> NSColor {
        Self.rgb(light ? lightValue : darkValue)
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
