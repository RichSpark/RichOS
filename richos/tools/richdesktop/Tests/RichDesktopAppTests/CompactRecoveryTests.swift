import RichDesktopCore
import XCTest
@testable import RichDesktopApp

final class CompactRecoveryTests: XCTestCase {
    private let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let safe = CGRect(x: 0, y: 25, width: 1920, height: 1005)
    private let stranded = CGRect(x: -619, y: 980, width: 620, height: 358)
    private let normal = CGRect(x: 120, y: 180, width: 540, height: 320)
    private let launch = Date(timeIntervalSinceReferenceDate: 100)
    private var identity: WindowIdentity { WindowIdentity(process: 8, launched: launch, number: 1) }

    private var opening: CompactRecovery.Visit { .init(process: identity.process, date: launch) }

    private var record: DesktopGestures.CompactRecord {
        .init(identity: .init(process: 7, launched: .distantPast, number: 2), original: normal,
              minimum: normal.size, home: .init(id: UUID(), frame: main, scale: 1),
              frame: CGRect(x: 80, y: 70, width: 44, height: 44), parkingX: stranded.minX,
              observed: stranded, bundle: "test.window")
    }

    private func recover(_ frames: [CGRect], screens: [CGRect]? = nil,
                         records: [DesktopGestures.CompactRecord] = [],
                         compact: Set<WindowIdentity> = []) -> [CompactRecovery] {
        let rows = frames.enumerated().map {
            WindowOrderEntry(number: UInt32($0.offset + 1), process: identity.process, frame: $0.element)
        }
        return CompactRecovery.candidates(rows: rows, launch: launch, opening: opening, displays: screens ?? [main],
                                          records: records, compact: compact)
    }

    func testLockAnimationCannotRetireAStillParkedWindow() {
        let parked = CGRect(x: -793, y: 943, width: 794, height: 610)
        let scaled = CGRect(x: -618, y: 902, width: 715, height: 550)
        func row(_ frame: CGRect) -> WindowOrderEntry {
            WindowOrderEntry(number: identity.number, process: identity.process, frame: frame)
        }
        XCTAssertGreaterThan(scaled.intersection(main).width, 1)
        XCTAssertFalse(DesktopGestures.confirmedReopen(row(scaled), native: parked, current: row(scaled)))
        XCTAssertFalse(DesktopGestures.confirmedReopen(row(scaled), native: nil, current: row(scaled)))
        XCTAssertFalse(DesktopGestures.confirmedReopen(row(normal), native: normal, current: row(parked)))
        XCTAssertFalse(DesktopGestures.confirmedReopen(row(normal), native: normal, current: nil))
        let other = WindowOrderEntry(number: 2, process: identity.process, frame: normal)
        XCTAssertFalse(DesktopGestures.confirmedReopen(row(normal), native: normal, current: other))
        XCTAssertTrue(DesktopGestures.confirmedReopen(row(normal), native: normal, current: row(normal)))
    }

    func testOnlyANewUnpresentedOwnerCanRecoverWithoutARecord() {
        let row = WindowOrderEntry(number: identity.number, process: identity.process, frame: stranded)
        func candidates(_ context: CompactRecovery.Visit?,
                        records: [DesktopGestures.CompactRecord] = []) -> [CompactRecovery] {
            CompactRecovery.candidates(rows: [row], launch: launch, opening: context, displays: [main],
                                       records: records, compact: [])
        }
        XCTAssertTrue(candidates(nil).isEmpty)
        XCTAssertTrue(candidates(.init(process: 9, date: launch)).isEmpty)
        XCTAssertTrue(candidates(.init(process: identity.process, date: .distantPast)).isEmpty)
        var context = opening
        context.presented.insert(2) // A normal sibling appeared first.
        XCTAssertEqual(candidates(context).count, 1)
        context.presented.insert(identity.number)
        XCTAssertTrue(candidates(context).isEmpty)
        XCTAssertEqual(candidates(nil, records: [record]).count, 1)
    }

    func testRunningAppOnlyRecoversAnUnownedInitialWindowWithoutAUsableSibling() throws {
        let row = WindowOrderEntry(number: identity.number, process: identity.process, frame: stranded)
        var visit = CompactRecovery.Visit(entry: .activation([identity.number]), process: identity.process, date: launch)
        func recover(_ compact: Set<WindowIdentity> = []) -> [CompactRecovery] {
            CompactRecovery.candidates(rows: [row], launch: launch, opening: visit, displays: [main],
                                       records: [], compact: compact)
        }
        XCTAssertTrue(recover([identity]).isEmpty)
        let candidate = try XCTUnwrap(recover().first)
        XCTAssertTrue(candidate.accepts(focused: true))
        XCTAssertFalse(candidate.accepts(focused: false))
        visit.presented.insert(2)
        XCTAssertTrue(recover().isEmpty)
        visit = .init(entry: .activation([2]), process: identity.process, date: launch)
        XCTAssertTrue(recover().isEmpty)
    }

    func testFocusedCornerReopensWithoutARecordEvenAfterAReachableSiblingAppears() throws {
        XCTAssertTrue(recover([normal]).isEmpty)
        let candidates = recover([normal, stranded])
        XCTAssertEqual(candidates.map { $0.row.frame }, [stranded])
        let candidate = try XCTUnwrap(candidates.first)
        XCTAssertTrue(candidate.accepts(focused: true))
        XCTAssertFalse(candidate.accepts(focused: false))
        let origin = candidate.origin(on: main, safe: safe)
        XCTAssertTrue(safe.contains(CGRect(origin: origin, size: stranded.size)))
    }

    func testEveryParkingOriginHasARecoveryPathWithoutHistory() throws {
        let secondary = CGRect(x: -1280, y: -240, width: 1280, height: 800)
        for screens in [[main], [main, secondary]] {
            for size in [CGSize(width: 300, height: 200), CGSize(width: 1343, height: 748)] {
                let corners = NativeFocus.desktopParkingOrigins(for: size, displays: screens)
                XCTAssertEqual(corners.count, 2)
                for corner in corners {
                    for dx in [CGFloat(0), 14, 39] {
                        let x = corner.x + (corner.x < 0 ? dx : -dx)
                        for dy in [CGFloat(0), 99, 170] {
                            let frame = CGRect(x: x, y: corner.y - dy, width: size.width, height: size.height)
                            let recovered = recover([frame], screens: screens)
                            if dx != 0 {
                                XCTAssertTrue(recovered.isEmpty)
                                continue
                            }
                            let candidate = try XCTUnwrap(recovered.first)
                            let display = try XCTUnwrap(candidate.cornerDisplay)
                            XCTAssertEqual(display, corner.x < 0 ? screens.last : main)
                            XCTAssertEqual(display.intersection(frame).width, 1 + dx)
                            let area = display.insetBy(dx: 0, dy: 30)
                            let origin = candidate.origin(on: display, safe: area)
                            let fitted = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
                            XCTAssertTrue(area.contains(CGRect(origin: origin, size: fitted)))
                        }
                    }
                }
            }
        }
    }

    func testExactRecordRestoresHomeAndChangedGeometryRequiresFocus() throws {
        let exact = try XCTUnwrap(recover([stranded], records: [record]).first)
        XCTAssertTrue(exact.accepts(focused: false))
        XCTAssertEqual(exact.origin(on: main.offsetBy(dx: -1920, dy: -50), safe: safe), CGPoint(x: -1840, y: 20))
        var changed = stranded.offsetBy(dx: 0, dy: 20)
        changed.size.height += 10
        let fallback = try XCTUnwrap(recover([changed], records: [record]).first)
        XCTAssertNil(fallback.record)
        XCTAssertTrue(fallback.accepts(focused: true))
        XCTAssertFalse(fallback.accepts(focused: false))
    }

    func testLiveTilesAndAmbiguousWindowsAreNeverReclaimed() {
        for records in [[], [record]] {
            XCTAssertTrue(recover([stranded], records: records, compact: [identity]).isEmpty)
            XCTAssertTrue(recover([stranded, stranded], records: records).isEmpty)
        }
    }

    func testLeaveOrdinaryOverhangsAndWindowsOnAnotherDisplayAlone() {
        let other = main.offsetBy(dx: -main.width, dy: 0)
        XCTAssertTrue(recover([stranded], screens: [main, other]).isEmpty)
        for frame in [normal, stranded.offsetBy(dx: 100, dy: 0), stranded.offsetBy(dx: 0, dy: -600),
                      stranded.offsetBy(dx: -200, dy: 0), CGRect(x: 0, y: 980, width: 20, height: 50)] {
            XCTAssertTrue(recover([frame]).isEmpty)
        }
    }
}
