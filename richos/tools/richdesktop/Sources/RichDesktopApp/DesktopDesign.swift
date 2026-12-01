import AppKit
import CoreText
import SwiftUI

struct DesktopDesign {
    let light: Bool

    init(_ appearance: NSAppearance) {
        light = appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
    }

    var world: NSColor { color(0xDDD8CA, 0x060A13) }
    var ground: NSColor { color(0xEAE6DD, 0x0C1322) }
    var raised: NSColor { color(0xF7F5EF, 0x141E34) }
    var selectedEdge: NSColor { color(0x8F7A48, 0x7D6F48) }
    var good: NSColor { color(0x3A5C46, 0x7FB894) }
    var card: NSColor { color(0xFDFCF8, 0x182440) }
    var ink: NSColor { color(0x0C1322, 0xDFE4EE) }
    var soft: NSColor { ink.withAlphaComponent(light ? 0.70 : 0.66) }
    var line: NSColor { color(0x3C465F, 0x4C6087).withAlphaComponent(light ? 0.24 : 0.30) }
    var control: NSColor { color(0x767C8D, 0x6B7EA8) }
    var place: NSColor { color(0x5A6173, 0x6B7EA8) }
    var gold: NSColor { color(0x9C7C34, 0xC2A35C) }
    var goldText: NSColor { color(0x715715, 0xC2A35C) }
    var edgeTabDepthMark: NSColor { light ? Self.rgb(0x685013) : goldText }
    var onGold: NSColor { Self.rgb(0x0C1322) }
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

enum DesktopFonts {
    private static let registered: Void = {
        for name in ["Inter-Variable", "Newsreader-Regular"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "woff2") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    static func text(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        _ = registered
        let name: String
        switch weight {
        case .medium: name = "InterVariable-Medium"
        case .semibold: name = "InterVariable-SemiBold"
        case .bold: name = "InterVariable-Bold"
        default: name = "InterVariable"
        }
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    static func title(_ size: CGFloat) -> NSFont {
        _ = registered
        if let font = NSFont(name: "Newsreader16pt-Regular", size: size) { return font }
        let descriptor = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif)
        return descriptor.flatMap { NSFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size)
    }

    static func swiftText(_ size: CGFloat, weight: NSFont.Weight = .regular) -> Font { Font(text(size, weight: weight)) }
    static func swiftTitle(_ size: CGFloat) -> Font { Font(title(size)) }
}
