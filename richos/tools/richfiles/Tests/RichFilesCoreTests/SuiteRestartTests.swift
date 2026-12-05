@testable import RichFilesCore
import XCTest

final class SuiteRestartTests: XCTestCase {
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
