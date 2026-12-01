import RichFilesCore
import XCTest
@testable import RichGlance

final class GlanceHelperSessionTests: XCTestCase {
    func testLoginStateRequiresAnEnabledItemAndABackgroundHelper() {
        typealias State = GlanceHelperControl.LoginState
        XCTAssertEqual(State(.notRegistered, wanted: true, backgroundRunning: false), .unavailable)
        XCTAssertEqual(State(.notFound, wanted: true, backgroundRunning: false), .unavailable)
        XCTAssertEqual(State(.notRegistered, wanted: false, backgroundRunning: false), .off)
        XCTAssertEqual(State(.requiresApproval, wanted: true, backgroundRunning: false), .approval)
        XCTAssertEqual(State(.requiresApproval, wanted: false, backgroundRunning: true), .approval)
        XCTAssertEqual(State(.enabled, wanted: true, backgroundRunning: false), .stopped)
        XCTAssertEqual(State(.enabled, wanted: false, backgroundRunning: true), .on)
    }

    func testDisabledLoginItemFallsBackToTheRichOSSession() {
        let optedIn = GlanceHelper.Preferences.initial.settingBackground(true, firstUse: true)
        XCTAssertTrue(GlanceHelperControl.shouldRunSession(optedIn, loginEnabled: false))
        XCTAssertFalse(GlanceHelperControl.shouldRunSession(optedIn, loginEnabled: true))

        var shortcutOff = optedIn
        shortcutOff.enabled = false
        XCTAssertFalse(GlanceHelperControl.shouldRunSession(shortcutOff, loginEnabled: false))
        XCTAssertTrue(GlanceHelperControl.shouldRunSession(optedIn.settingBackground(false, firstUse: false),
                                                         loginEnabled: false))
    }
}
