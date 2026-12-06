import AppKit
import XCTest
@testable import RichDesktopApp

final class DesktopUpdateTests: XCTestCase {
    func testHandoffFollowsAnUpdateToTheCurrentUsersApplicationsFolder() {
        let home = URL(fileURLWithPath: "/Users/guest")
        let system = URL(fileURLWithPath: "/Applications/RichOS.app")
        let user = home.appendingPathComponent("Applications/RichOS.app")
        let desktop = system.appendingPathComponent("Contents/Applications/RichDesktop.app")
        XCTAssertEqual(DesktopUpdate.replacementBundle(app: desktop, owner: system, publication: user, home: home),
                       user.appendingPathComponent("Contents/Applications/RichDesktop.app"))
        XCTAssertNil(DesktopUpdate.replacementBundle(app: desktop, owner: system,
                                                       publication: URL(fileURLWithPath: "/Users/other/Applications/RichOS.app"),
                                                       home: home))
    }

    func testFailedBackgroundOpenRetriesQuietly() throws {
        let version = "2.0.0"
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let contents = bundle.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["RichOSSuiteVersion": version], format: .xml, options: 0
        )
        try plist.write(to: contents.appendingPathComponent("Info.plist"))

        var attempts = 0
        let reopened = DesktopUpdate.reopen(bundle: bundle, waitingFor: .max, version: version,
                                           open: { url, configuration, _ in
            XCTAssertEqual(url, bundle)
            XCTAssertFalse(configuration.promptsUserIfNeeded)
            XCTAssertFalse(configuration.activates)
            XCTAssertFalse(configuration.addsToRecentItems)
            attempts += 1
            return attempts == 2
        }, wait: { _ in })

        XCTAssertTrue(reopened)
        XCTAssertEqual(attempts, 2)
    }
}
