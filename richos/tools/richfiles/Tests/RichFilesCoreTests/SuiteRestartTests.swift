@testable import RichFilesCore
import XCTest

final class SuiteRestartTests: XCTestCase {
    @MainActor
    func testNestedHelperFollowsAnUpdateToTheCurrentUsersApplicationsFolder() {
        let home = URL(fileURLWithPath: "/Users/guest")
        let system = URL(fileURLWithPath: "/Applications/RichOS.app")
        let user = home.appendingPathComponent("Applications/RichOS.app")
        let relative = "Contents/Applications/RichFiles.app/Contents/Library/LoginItems/RichFiles Window Gestures.app"
        let helper = system.appendingPathComponent(relative)
        XCTAssertEqual(SuiteRestart.replacementBundle(helper, enclosing: system, publication: user, home: home),
                       user.appendingPathComponent(relative))
        XCTAssertNil(SuiteRestart.replacementBundle(helper, enclosing: system,
                                                    publication: URL(fileURLWithPath: "/Users/other/Applications/RichOS.app"),
                                                    home: home))
    }

    @MainActor
    func testCaptureHelperReopenCanRetryWithoutUserInteraction() {
        let token = UUID()
        let session = ["--richos-session", "123"]
        let configuration = SuiteRestart.reopenConfiguration(presentation: "background", token: token,
                                                             relaunchArguments: session)

        XCTAssertFalse(configuration.promptsUserIfNeeded)
        XCTAssertFalse(configuration.activates)
        XCTAssertFalse(configuration.addsToRecentItems)
        XCTAssertEqual(configuration.arguments,
                       ["--suite-restore", token.uuidString, "-ApplePersistenceIgnoreState", "YES"] + session)
    }
}
