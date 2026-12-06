import AppKit
import XCTest
@testable import RichDesktopApp

final class DesktopUpdateTests: XCTestCase {
    func testFailedBackgroundOpenRetriesQuietly() throws {
        let version = "1.3.13-nightly.20261205.141"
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
