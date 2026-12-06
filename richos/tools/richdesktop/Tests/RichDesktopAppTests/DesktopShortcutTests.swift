import Carbon
import XCTest
@testable import RichDesktopApp

final class DesktopShortcutTests: XCTestCase {
    func testCommonAppCommandsKeepTheirShiftedVariants() {
        XCTAssertTrue(shortcut(kVK_ANSI_Z, cmdKey | shiftKey, "z").usesCommonAppCommand)
        XCTAssertTrue(shortcut(kVK_ANSI_C, cmdKey, "c").usesCommonAppCommand)
        XCTAssertFalse(shortcut(kVK_ANSI_Z, controlKey | optionKey, "z").usesCommonAppCommand)
    }

    func testProjectSearchCannotTakeRichOSCommands() {
        let taken = [
            shortcut(kVK_ANSI_N, cmdKey, "n"),
            shortcut(kVK_ANSI_S, cmdKey | shiftKey, "s"),
            shortcut(kVK_ANSI_O, controlKey | shiftKey, "o"),
            shortcut(kVK_ANSI_T, cmdKey | shiftKey, "t"),
            shortcut(kVK_ANSI_J, cmdKey, "j"),
            shortcut(kVK_ANSI_Q, cmdKey, "q"),
            shortcut(kVK_ANSI_Z, cmdKey | shiftKey, "z"),
        ]
        XCTAssertTrue(taken.allSatisfy(\.usedByRichOS))
        XCTAssertFalse(shortcut(kVK_ANSI_J, cmdKey | shiftKey, "j").usedByRichOS)
        XCTAssertFalse(shortcut(kVK_ANSI_K, cmdKey, "k").usedByRichOS)
    }

    func testProjectNavigationKeysMatchWebKitCodes() {
        let keys = [
            (kVK_Home, "\u{f729}", "Home"),
            (kVK_End, "\u{f72b}", "End"),
            (kVK_PageUp, "\u{f72c}", "PageUp"),
            (kVK_PageDown, "\u{f72d}", "PageDown"),
        ]
        for (code, character, webCode) in keys {
            XCTAssertEqual(shortcut(code, controlKey | optionKey, character).webCode, webCode)
        }
    }

    func testCanvasAndGlobalShortcutsFindEachOther() async {
        let key = shortcut(kVK_F6, 0, "\u{f709}")
        await MainActor.run {
            let overview = DesktopShortcuts.Command.overview
            let stepOut = DesktopShortcuts.Command.canvasStepOut
            XCTAssertEqual(DesktopShortcuts.otherOwner(of: key, than: stepOut, in: [overview.rawValue: .key(key)]), overview)
            XCTAssertEqual(DesktopShortcuts.otherOwner(of: key, than: overview, in: [stepOut.rawValue: .key(key)]), stepOut)
        }
    }

    private func shortcut(_ code: Int, _ modifiers: Int, _ key: String) -> DesktopShortcut {
        DesktopShortcut(code: UInt32(code), modifiers: UInt32(modifiers), key: key)
    }
}
