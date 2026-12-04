import XCTest
@testable import RichDesktopCore

final class DockOrderTests: XCTestCase {
    func testLowerClickRecipientCannotBecomeTargetThroughAVisibleDocument() {
        let covering = ["moving", "handle", "browser", "note"]
        func target(_ hit: String?) -> String? {
            DockOrder.destination(covering: covering, hit: hit, moving: "moving", overlays: ["handle"])
        }
        XCTAssertEqual(target("note"), "browser")
        XCTAssertEqual(target("browser"), "browser")
        XCTAssertEqual(target("handle"), "browser")
        XCTAssertNil(target("popup"))
        XCTAssertNil(target(nil))
        XCTAssertNil(DockOrder.destination(covering: ["moving"], hit: "handle", moving: "moving", overlays: ["handle"]))
    }

    func testExplicitRaiseEndsAtDeepestMemberAndPreservesInterveningPeers() {
        let live = ["note", "a", "peer", "b", "other", "setup"]
        XCTAssertEqual(DockOrder.raiseDepth(["b", "a"], in: live), 4)
        XCTAssertEqual(DockOrder.raises(from: Array(live.prefix(4)), to: ["b", "a", "note", "peer"], visited: ["a", "b"]), ["a", "b"])
        XCTAssertNil(DockOrder.raiseDepth(["missing", "a"], in: live))
        XCTAssertNil(DockOrder.raiseDepth(["a", "a"], in: live))
        XCTAssertNil(DockOrder.raiseDepth(["a", "b"], in: ["a", "a", "b"]))
    }

    func testInterleavedPassiveNoteAndPeer() {
        let parent = ["a", "note", "peer", "pdf"]
        let live = ["pdf", "a", "note", "peer"]
        XCTAssertEqual(DockOrder.raises(from: live, to: parent, visited: ["a","pdf"]), ["peer","note","a"])
        XCTAssertEqual(DockOrder.raises(from: parent, to: parent, visited: ["a"]), [])
        XCTAssertNil(DockOrder.raises(from: ["pdf","peer","note","a"], to: parent, visited: ["a","pdf"]))
        XCTAssertNil(DockOrder.raises(from: ["a","note","other","pdf"], to: parent, visited: ["a","pdf"]))
    }

    func testMinimumRaisesForEveryFourWindowOrder() throws {
        let target = [1,2,3,4]
        for a in target {
            for b in target where b != a {
                for c in target where c != a && c != b {
                    let live = [a,b,c] + target.filter { ![a,b,c].contains($0) }
                    let raises = try XCTUnwrap(DockOrder.raises(from: live, to: target, visited: Set(target)))
                    func applying(_ steps: [Int]) -> [Int] {
                        steps.reduce(live) { stack, id in [id] + stack.filter { $0 != id } }
                    }
                    XCTAssertEqual(applying(raises), target)
                    for id in raises { XCTAssertNotEqual(applying(raises.filter { $0 != id }), target) }
                }
            }
        }
    }
}
