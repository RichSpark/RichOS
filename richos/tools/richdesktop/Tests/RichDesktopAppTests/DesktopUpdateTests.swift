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

    func testEarlierImageRequiresThisJournalAndTheDisplacedVersion() throws {
        let journal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: journal) }
        let transaction = journal.appendingPathComponent(String(repeating: "a", count: 64))
        let incoming = transaction.appendingPathComponent("incoming.app")
        let retiring = transaction.appendingPathComponent("retiring.app")
        let executable = "Contents/Applications/RichDesktop.app/Contents/MacOS/RichDesktop"
        let oldVersion = "1.3.13-nightly.20261205.138"
        let contents = incoming.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let image = incoming.appendingPathComponent(executable)
        let plist = contents.appendingPathComponent("Info.plist")
        func stamp(_ version: String) throws {
            let value = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0
            )
            try value.write(to: plist)
        }

        try stamp(oldVersion)
        XCTAssertFalse(DesktopUpdate.earlierImage(image.path, in: journal.path))
        let receipt = try JSONEncoder().encode(["version": oldVersion])
        try receipt.write(to: transaction.appendingPathComponent("previous.json"))
        XCTAssertTrue(DesktopUpdate.earlierImage(image.path, in: journal.path))
        XCTAssertFalse(DesktopUpdate.earlierImage(image.path, in: journal.path + "-other"))

        try stamp("1.3.13-nightly.20261205.141")
        XCTAssertFalse(DesktopUpdate.earlierImage(image.path, in: journal.path))
        try stamp(oldVersion)
        try FileManager.default.moveItem(at: incoming, to: retiring)
        XCTAssertTrue(DesktopUpdate.earlierImage(retiring.appendingPathComponent(executable).path, in: journal.path))
    }
}
