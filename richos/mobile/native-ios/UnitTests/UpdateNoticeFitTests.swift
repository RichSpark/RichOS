import RichOSCore
import SwiftUI
import Testing
import UIKit
@testable import RichOSNative

/// However long its message (the update-notice service allows 1,200 characters), an update notice stays
/// within the smallest supported screen, the iPhone SE's 375 x 667 pt, so its buttons stay reachable:
/// the dialog scrolls to them, and the banner's Update sits beside a message that scrolls inside it
/// (review rv-20261212T231922Z-4ea84e21-db18, finding 1).
@Suite("Update notice fit")
@MainActor
struct UpdateNoticeFitTests {
    static let screen = CGSize(width: 375, height: 667)

    /// 1,200 characters, the service's limit.
    static let longMessage: String = {
        let sentence = "This update fixes how voice messages are sent and keeps your drafts safe. "
        return String(String(repeating: sentence, count: 1200 / sentence.count + 1).prefix(1200))
    }()

    static let cases: [(Appearance, DynamicTypeSize)] = [
        (.light, .large), (.dark, .large), (.light, .accessibility5), (.dark, .accessibility5),
    ]

    @Test(arguments: 0..<cases.count)
    func theDialogStaysOnTheScreen(_ index: Int) {
        let (appearance, size) = Self.cases[index]
        let dialog = DialogView(dialog: .update(version: "1.1", message: Self.longMessage), send: { _ in })
        let height = Self.height(of: dialog, width: Self.screen.width, appearance: appearance, size: size)
        #expect(height <= Self.screen.height,
                "\(appearance), \(size): the update dialog is \(height) pt tall on a \(Self.screen.height) pt screen")
    }

    @Test(arguments: 0..<cases.count)
    func theBannerLeavesRoomForTheConversation(_ index: Int) {
        let (appearance, size) = Self.cases[index]
        let banner = UpdateBannerView(banner: .init(version: "1.1", message: Self.longMessage), send: { _ in })
        // As RootView places it: 12 pt from each edge.
        let height = Self.height(of: banner, width: Self.screen.width - 24, appearance: appearance, size: size)
        #expect(height <= Self.screen.height / 3,
                "\(appearance), \(size): the update banner is \(height) pt tall on a \(Self.screen.height) pt screen")
    }

    private static func height<V: View>(of view: V, width: CGFloat, appearance: Appearance,
                                        size: DynamicTypeSize) -> CGFloat {
        let host = UIHostingController(rootView: view
            .environment(\.palette, Palette.for(appearance))
            .environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: width, height: screen.height)).height
    }
}
