import XCTest
@testable import RichDesktopCore

final class RestingDesktopTests: XCTestCase {
    private let a = UUID(), b = UUID(), pair = UUID()
    private let display = RestingDesktop.Display(id: UUID(), frame: CGRect(x: -1440, y: 0, width: 1440, height: 900), scale: 2)
    private let start = Date(timeIntervalSinceReferenceDate: 800_123_456.123456)

    private var group: RestingDesktop.Group {
        let layout = DockLayout(frame: CGRect(x: -1270, y: 50, width: 900, height: 560),
                                tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
        let actual = [a: CGRect(x: -1270, y: 50, width: 450.5, height: 560),
                      b: CGRect(x: -819.5, y: 50, width: 449.5, height: 560)]
        return .init(display: display, layout: layout,
                     owners: [a: .init(process: 340, launched: start, number: 91),
                              b: .init(process: 340, launched: start, number: 92)],
                     observed: actual, looseSizes: [a: CGSize(width: 500, height: 470)])
    }

    func testOnlySameCompleteLivePairAtObservedEdgesCanResume() {
        let g = group
        XCTAssertTrue(g.matches(display: display, owners: g.owners, frames: g.observed))
        XCTAssertFalse(g.matches(display: display, owners: g.owners, frames: g.layout.plan(scale: 2)!.frames))
        XCTAssertFalse(g.matches(display: display, owners: g.owners, frames: [a: g.observed[a]!]))
        var replaced = g.owners
        replaced[b] = .init(process: 340, launched: start.addingTimeInterval(1), number: 92)
        XCTAssertFalse(g.matches(display: display, owners: replaced, frames: g.observed))
        replaced[b] = .init(process: 340, launched: start, number: 93)
        XCTAssertFalse(g.matches(display: display, owners: replaced, frames: g.observed))
        XCTAssertFalse(g.matches(display: .init(id: UUID(), frame: display.frame, scale: 2), owners: g.owners, frames: g.observed))
    }

    func testFirstCanvasReadsOnlyCompleteUnchangedLinksBeforeMonitoringStarts() throws {
        var receipt = RestingDesktop()
        receipt.groups[pair] = group
        let decoded = try JSONDecoder().decode(RestingDesktop.self, from: JSONEncoder().encode(receipt))
        var frames = group.observed
        frames[UUID()] = display.frame
        func canvas() -> DockArrangement {
            decoded.confirmed(on: display, owners: group.owners, frames: frames, active: .init())
        }
        XCTAssertEqual(canvas().groups[pair], group.layout)
        XCTAssertEqual(canvas().looseSizes, group.looseSizes)
        frames[b]?.origin.x += 0.5
        XCTAssertTrue(canvas().groups.isEmpty)
        frames[b] = nil
        XCTAssertTrue(canvas().looseSizes.isEmpty)
    }

    func testFilledCanvasUsesTheCurrentSplitAtNormalSizeAndValidatesTheRealFrames() throws {
        var receipt = RestingDesktop()
        receipt.groups[pair] = group
        let tree = DockTree.split(horizontal: true, share: 0.6, first: .window(a), second: .window(b))
        let filled = DockArrangement(groups: [pair: .init(frame: display.frame, tree: tree)],
                                     filledFrom: [pair: group.layout.frame])
        let live = filled.frames(scale: display.scale)
        let canvas = receipt.confirmed(on: display, owners: group.owners, frames: live, active: filled)
        XCTAssertEqual(canvas.groups, filled.resting().groups)
        XCTAssertTrue(canvas.filledFrom.isEmpty)
        let normal = canvas.frames(scale: display.scale)
        XCTAssertEqual(normal[a]?.width, 540)
        XCTAssertEqual(normal[b]?.maxX, group.layout.frame.maxX)
        XCTAssertNotEqual(normal, live)
        XCTAssertTrue(receipt.confirmed(on: display, owners: group.owners, frames: normal, active: filled).groups.isEmpty)
    }

    func testPrivateAtomicReplacementRemovalAndInvalidInput() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("rest.json")
        var record = RestingDesktop()
        XCTAssertEqual(RestingDesktop.read(file), record)
        record.groups[pair] = group
        try record.write(file)
        XCTAssertEqual(RestingDesktop.read(file), record)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        var duplicate = record
        duplicate.groups[UUID()] = group
        XCTAssertThrowsError(try duplicate.write(file))
        XCTAssertEqual(RestingDesktop.read(file), record)
        try RestingDesktop().write(file)
        XCTAssertTrue(RestingDesktop.read(file).groups.isEmpty)
        try Data("invalid".utf8).write(to: file)
        XCTAssertTrue(RestingDesktop.read(file).groups.isEmpty)
        try Data(#"{"version":5,"groups":[]}"#.utf8).write(to: file)
        XCTAssertTrue(RestingDesktop.read(file).groups.isEmpty)
    }
}
