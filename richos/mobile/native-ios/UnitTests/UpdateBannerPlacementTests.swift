import Foundation
import RichOSCore
import Testing
@testable import RichOSNative

/// The update banner reaches a person on the pairing screens too, not only in the conversation
/// (review rv-20261212T204724Z-a298598f-6004, finding 3).
@Suite("Update banner placement")
struct UpdateBannerPlacementTests {
    private static let banner = UpdateNotice(prominence: .banner, version: "1.1", message: "Faster voice messages.")

    @Test func aBannerShowsOverThePairingScreens() {
        var s = AppState()
        s.update = Self.banner
        let model = ScreenModel(state: s)
        #expect(model.takeover == .pairIntro(problem: nil))
        #expect(model.takeoverBanner == ScreenModel.UpdateBanner(version: "1.1", message: "Faster voice messages."))
    }

    @Test func notOverTheCameraNorInTheConversationTwice() {
        var scanning = AppState()
        scanning.update = Self.banner
        scanning.scanner = .looking
        #expect(ScreenModel(state: scanning).takeoverBanner == nil)

        var paired = AppState()
        paired.pairing = .paired
        paired.consentGiven = true
        paired.update = Self.banner
        let model = ScreenModel(state: paired)
        #expect(model.takeover == nil && model.takeoverBanner == nil && model.banner != nil)
    }

    /// The update dialog's "Check again" asks the policy again in place; Settings' row opens the App
    /// Store (review rv-20261212T214742Z-29fafafa-b2cd, finding 2).
    @Test func checkAgainIsNotTheAppStore() {
        #expect(Intent.checkAgain.action() == .recheckUpdate)
        #expect(Intent.checkForUpdates.action() == .checkForUpdates)
    }
}
