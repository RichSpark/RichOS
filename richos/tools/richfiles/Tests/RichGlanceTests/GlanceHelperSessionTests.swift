import RichFilesCore
import ServiceManagement
import XCTest
@testable import RichGlance

final class GlanceHelperSessionTests: XCTestCase {
    func testLoginStateRequiresAnEnabledItemAndABackgroundHelper() {
        typealias State = GlanceHelperControl.LoginState
        XCTAssertEqual(State(.notRegistered, wanted: true, backgroundRunning: false), .unavailable)
        XCTAssertEqual(State(.notFound, wanted: true, backgroundRunning: false), .unavailable)
        XCTAssertEqual(State(.notRegistered, wanted: false, backgroundRunning: false), .off)
        XCTAssertEqual(State(.requiresApproval, wanted: true, backgroundRunning: false), .approval)
        XCTAssertEqual(State(.requiresApproval, wanted: false, backgroundRunning: true), .approval)
        XCTAssertEqual(State(.enabled, wanted: true, backgroundRunning: false), .stopped)
        XCTAssertEqual(State(.enabled, wanted: false, backgroundRunning: true), .on)
    }

    func testDisabledLoginItemFallsBackToTheRichOSSession() {
        let optedIn = GlanceHelper.Preferences.initial.settingBackground(true, firstUse: true)
        XCTAssertTrue(GlanceHelperControl.shouldRunSession(optedIn, loginEnabled: false))
        XCTAssertFalse(GlanceHelperControl.shouldRunSession(optedIn, loginEnabled: true))

        var shortcutOff = optedIn
        shortcutOff.enabled = false
        XCTAssertFalse(GlanceHelperControl.shouldRunSession(shortcutOff, loginEnabled: false))
        XCTAssertTrue(GlanceHelperControl.shouldRunSession(optedIn.settingBackground(false, firstUse: false),
                                                         loginEnabled: false))
    }

    func testRestoreCompletesInterruptedDisableWithShortcutOff() throws {
        let store = makeStore()
        let savedOff = GlanceHelper.Preferences.initial.settingBackground(false, firstUse: false)
        try store.write(savedOff)
        let item = LoginItemFixture(.enabled)

        let refresh = {
            try GlanceHelperControl.restore(store: store, item: item, enableBackground: { record in
                XCTFail("Refresh attempted to turn saved Off back On")
                try store.write(record.preferences.settingBackground(true, firstUse: false, userChoice: false))
            }, startSession: {
                XCTFail("Refresh started a session with the shortcut off")
            })
        }
        try refresh()
        try refresh()

        XCTAssertEqual(try store.read().preferences, savedOff)
        XCTAssertEqual(item.status, .notRegistered)
        XCTAssertEqual(item.unregisterCount, 1)
    }

    func testRestoreCompletesInterruptedDisableBeforeStartingShortcutSession() throws {
        let store = makeStore()
        var savedOff = GlanceHelper.Preferences.initial.settingBackground(false, firstUse: false)
        savedOff.enabled = true
        try store.write(savedOff)
        let item = LoginItemFixture(.requiresApproval)
        var sessionStarts = 0

        try GlanceHelperControl.restore(store: store, item: item, enableBackground: { _ in
            XCTFail("Refresh attempted to turn saved Off back On")
        }, startSession: {
            XCTAssertEqual(item.status, .notRegistered)
            sessionStarts += 1
        })

        XCTAssertEqual(try store.read().preferences, savedOff)
        XCTAssertEqual(item.unregisterCount, 1)
        XCTAssertEqual(sessionStarts, 1)
    }

    func testRestoreRetriesUnregisterWithoutChangingSavedOff() throws {
        let store = makeStore()
        let savedOff = GlanceHelper.Preferences.initial.settingBackground(false, firstUse: false)
        try store.write(savedOff)
        let item = LoginItemFixture(.enabled)
        item.unregisterError = GlanceHelper.Problem("Unregister failed")

        let refresh = {
            try GlanceHelperControl.restore(store: store, item: item, enableBackground: { _ in
                XCTFail("Refresh attempted to turn saved Off back On")
            }, startSession: {
                XCTFail("Refresh started a session with the shortcut off")
            })
        }
        try refresh()
        XCTAssertEqual(try store.read().preferences, savedOff)
        XCTAssertEqual(item.status, .enabled)

        item.unregisterError = nil
        try refresh()
        XCTAssertEqual(try store.read().preferences, savedOff)
        XCTAssertEqual(item.status, .notRegistered)
        XCTAssertEqual(item.unregisterCount, 2)
    }

    func testRestoreRecoversAStoppedBackgroundHelperWhenOnWasSaved() throws {
        let store = makeStore()
        let savedOn = GlanceHelper.Preferences.initial.settingBackground(true, firstUse: false)
        try store.write(savedOn)
        let item = LoginItemFixture(.enabled)
        var recoveries = 0

        try GlanceHelperControl.restore(store: store, item: item, enableBackground: { record in
            XCTAssertEqual(record.preferences, savedOn)
            XCTAssertFalse(record.firstUse)
            recoveries += 1
        }, startSession: {
            XCTFail("Refresh started a session in place of the saved On background helper")
        })

        XCTAssertEqual(try store.read().preferences, savedOn)
        XCTAssertEqual(item.unregisterCount, 0)
        XCTAssertEqual(recoveries, 1)
    }

    private func makeStore() -> GlanceHelper.Store {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return GlanceHelper.Store(support: folder)
    }

    private final class LoginItemFixture: GlanceHelperControl.LoginItem {
        private(set) var status: SMAppService.Status
        private(set) var unregisterCount = 0
        var unregisterError: (any Error)?

        init(_ status: SMAppService.Status) {
            self.status = status
        }

        func unregister() throws {
            unregisterCount += 1
            if let unregisterError { throw unregisterError }
            status = .notRegistered
        }
    }
}
