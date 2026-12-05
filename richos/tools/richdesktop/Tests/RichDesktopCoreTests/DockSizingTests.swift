import XCTest
@testable import RichDesktopCore

final class DockSizingTests: XCTestCase {
    let a = UUID(), b = UUID()
    let safe = CGRect(x: 0, y: 25, width: 1280, height: 700)
    var pair: DockLayout {
        DockLayout(frame: CGRect(x: 60, y: 80, width: 900, height: 520),
                   tree: .split(horizontal: true, share: 0.5, first: .window(a), second: .window(b)))
    }

    func testObservedAnswersAndContraryEvidence() {
        var facts = DockSizing()
        facts.observe(CGSize(width: 750, height: 510))
        facts.observe(CGSize(width: 735, height: 448), requested: CGSize(width: 735, height: 431))
        XCTAssertNil(facts.height.step)
        XCTAssertEqual(facts.height.proposal(431), 448)
        XCTAssertEqual(facts.height.proposal(520), 520)
        facts.observe(CGSize(width: 735, height: 431))
        XCTAssertEqual(facts.height.proposal(431), 431)
    }

    func testCellHintRequiresIndependentAnswersAndFailsClosedOnContradiction() {
        var facts = DockSizing()
        facts.observe(CGSize(width: 585, height: 371), cell: CGSize(width: 7, height: 14))
        XCTAssertNil(facts.height.step)
        facts.observe(CGSize(width: 732, height: 427), requested: CGSize(width: 735, height: 431))
        XCTAssertEqual(facts.height.step, 14)
        XCTAssertEqual(facts.height.proposal(452), 455)
        facts.observe(CGSize(width: 732, height: 452))
        XCTAssertNil(facts.height.step)
        XCTAssertEqual(facts.height.proposal(452), 452)
    }

    func testLearnedGridAlignsEvenAOnePointSeamBeforeRelease() throws {
        var facts = DockSizing()
        facts.observe(CGSize(width: 450, height: 520))
        facts.observe(CGSize(width: 457, height: 520), requested: CGSize(width: 458, height: 520),
                      cell: CGSize(width: 7, height: 14))
        let proposed = try XCTUnwrap(pair.dividing([], at: CGPoint(x: 518, y: 100)))
        let shown = try XCTUnwrap(proposed.aligned(from: pair, divider: [], sizing: [a: facts], inside: safe, scale: 1))
        XCTAssertEqual(shown.frame, pair.frame)
        XCTAssertEqual(shown.plan()?.frames[a]?.width, 457)
        XCTAssertEqual(shown.plan()?.frames[b]?.minX, 517)
        XCTAssertEqual(facts.correctionLimit.width, 7)
    }

    func testLaterRefusalRetiresAnEarlierExactSizeAndItsSubstitutions() {
        var facts = DockSizing()
        facts.observe(CGSize(width: 500, height: 420), requested: CGSize(width: 490, height: 420))
        XCTAssertEqual(facts.width.proposal(490), 500)
        facts.observe(CGSize(width: 530, height: 420), requested: CGSize(width: 500, height: 420))
        XCTAssertEqual(facts.width.proposal(500), 530)
        XCTAssertEqual(facts.width.proposal(490), 530)
        facts.observe(CGSize(width: 500, height: 420))
        XCTAssertEqual(facts.width.proposal(500), 500)
    }

    func testRecallSkipsOnlyDemonstratedRefusalsUntilContradicted() {
        var sizes = DockSizing()
        let wanted = CGSize(width: 500, height: 400)
        let wider = CGSize(width: 574, height: 400)
        sizes.observe(wider, requested: wanted)
        XCTAssertEqual(sizes.refused(wanted), wider)
        XCTAssertNil(sizes.refused(CGSize(width: 499, height: 400)))
        sizes.observe(CGSize(width: 680, height: 420), requested: CGSize(width: 680, height: 400))
        XCTAssertEqual(sizes.refused(wanted), CGSize(width: 574, height: 420))
        sizes.observe(wider)
        XCTAssertEqual(sizes.refused(wanted), wider)
        sizes.observe(wanted)
        XCTAssertNil(sizes.refused(wanted))
    }

    func testSingleRefusalDoesNotFreezeOtherSizes() {
        var facts = DockSizing()
        facts.observe(CGSize(width: 585, height: 371))
        facts.observe(CGSize(width: 585, height: 427), requested: CGSize(width: 585, height: 431))
        XCTAssertEqual(facts.height.proposal(431), 427)
        XCTAssertEqual(facts.height.proposal(620), 620)
    }

    func testMixedCornerAndClampRoundTrip() throws {
        let inner = try XCTUnwrap(pair.adjusting(b, side: .left, to: 580, inside: safe))
        let outer = try XCTUnwrap(inner.adjusting(b, side: .below, to: 710, inside: safe))
        XCTAssertEqual(outer.frame.minY, pair.frame.minY)
        XCTAssertEqual(outer.plan()?.frames[a]?.maxX, 580)
        XCTAssertEqual(outer.plan()?.frames[b]?.minX, 580)
        XCTAssertEqual(outer.plan()?.frames[a]?.maxY, 710)
        let limits = [b: CGSize(width: 390, height: 100)]
        let smaller = try XCTUnwrap(outer.adjusting(b, side: .right, to: 710, inside: safe, limits: limits))
        XCTAssertEqual(smaller.plan()?.frames[b]?.width, 390)
        XCTAssertEqual(smaller.plan()?.frames, smaller.plan(limits: limits)?.frames)
    }

    func testOnlyLocalBoundedCorrection() throws {
        let fixed = try XCTUnwrap(pair.settling(a, side: .right, observed: 447, step: 7, inside: safe))
        XCTAssertEqual(fixed.frame, pair.frame)
        XCTAssertEqual(fixed.plan()?.frames[a]?.width, 447)
        XCTAssertEqual(fixed.plan()?.frames[b]?.minX, 507)
        XCTAssertNil(pair.settling(a, side: .right, observed: 458, step: 7, inside: safe))
        XCTAssertNil(pair.settling(a, side: .right, observed: 475, step: nil, inside: safe))
    }
}
