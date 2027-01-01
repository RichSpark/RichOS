import XCTest

#if targetEnvironment(simulator)
@MainActor
final class ChatJourneyTests: XCTestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func tap(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = element(app, id)
        XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing \(id)", file: file, line: line)
        button.tap()
    }

    private func field(_ app: XCUIApplication) -> XCUIElement {
        app.textFields["composer.field"].exists ? app.textFields["composer.field"] : app.textViews["composer.field"]
    }

    func testChats() {
        for theme in ["light", "dark"] {
            let app = Screen.launch("chats-list", appearance: theme, interactive: true, mac: "chats", notifications: "not-asked")
            XCTAssertTrue(app.staticTexts["Chats"].waitForExistence(timeout: 8))
            keepScreenshot(app, name: theme + "-first")
            app.buttons["Not now"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["You can turn this on in Settings."].waitForNonExistence(timeout: 5))
            keepScreenshot(app, name: theme + "-list")
            tap(app, "company.north")
            keepScreenshot(app, name: theme + "-company")
            tap(app, "company.all")
            tap(app, "chats.new")
            let composer = field(app)
            XCTAssertTrue(composer.waitForExistence(timeout: 5))
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            keepScreenshot(app, name: theme + "-which")
            composer.tap()
            composer.typeText("Turn the page")
            tap(app, "composer.send")
            XCTAssertTrue(app.staticTexts["composer.toast"].waitForExistence(timeout: 4))
            XCTAssertEqual(composer.value as? String, "Turn the page")
            keepScreenshot(app, name: theme + "-choose")
            tap(app, "choose.north")
            keepScreenshot(app, name: theme + "-new")
            tap(app, "composer.send")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Turn the page")).firstMatch.waitForExistence(timeout: 5))
            keepScreenshot(app, name: theme + "-sent")
            tap(app, "chat.back")
            XCTAssertTrue(element(app, "chat.new-thread").waitForExistence(timeout: 5))
            tap(app, "company.north")
            XCTAssertFalse(element(app, "chat.lease").exists)
            tap(app, "chats.search")
            let query = app.textFields["chats.query"]
            query.tap()
            query.typeText("de")
            XCTAssertTrue(element(app, "chat.delivery").waitForExistence(timeout: 5))
            keepScreenshot(app, name: theme + "-find")
            query.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "lease")
            XCTAssertTrue(element(app, "chat.archive").waitForExistence(timeout: 5))
            keepScreenshot(app, name: theme + "-archive")
            tap(app, "chat.lease")
            _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
            keepScreenshot(app, name: theme + "-chat")
            field(app).tap()
            field(app).typeText("Rent")
            tap(app, "chat.back")
            tap(app, "chat.insurer")
            field(app).tap()
            field(app).typeText("Claim")
            tap(app, "chat.back")
            tap(app, "company.all")
            tap(app, "chat.lease")
            XCTAssertEqual(field(app).value as? String, "Rent")
            tap(app, "chat.back")
            tap(app, "chat.insurer")
            XCTAssertEqual(field(app).value as? String, "Claim")
        }
    }

    func testOtherJobStates() {
        for theme in ["light", "dark"] {
            for phase in ["paused", "question", "lost", "second"] {
                let app = Screen.launch("chats-" + phase, appearance: theme, interactive: phase == "second", mac: "chats")
                let id = phase == "second" ? "okay.yes" : "job.stop"
                XCTAssertTrue(element(app, id).waitForExistence(timeout: 6))
                keepScreenshot(app, name: theme + "-" + phase)
                if phase == "second" {
                    tap(app, "okay.yes")
                    XCTAssertTrue(app.staticTexts["You approved the email"].waitForExistence(timeout: 5))
                    keepScreenshot(app, name: theme + "-approved")
                }
                if phase == "lost" {
                    tap(app, id)
                    XCTAssertTrue(app.staticTexts["Stop has not reached your Mac yet"].waitForExistence(timeout: 3))
                    keepScreenshot(app, name: theme + "-loststop")
                }
            }
        }
    }

    func testCompanyCountsAndLegacy() {
        for theme in ["light", "dark"] {
            let app = Screen.launch("chats-legacy", appearance: theme)
            XCTAssertTrue(app.staticTexts["This Mac needs a newer RichOS app."].waitForExistence(timeout: 6))
            XCTAssertFalse(element(app, "chats.new").exists)
            keepScreenshot(app, name: theme + "-legacy")
            tap(app, "chat.lease")
            XCTAssertTrue(app.staticTexts["No company"].firstMatch.exists || element(app, "chat.back").label.contains("No company"))
            XCTAssertFalse(element(app, "chat.new").exists)
            Thread.sleep(forTimeInterval: 0.4) // Finish the slide from Chats before taking the picture.
            keepScreenshot(app, name: theme + "-legacy-chat")
            let waiting = Screen.launch("chats-share", appearance: theme)
            guard element(waiting, "choose.north").waitForExistence(timeout: 6) else { return XCTFail("Waiting file hid the company picker") }
            XCTAssertTrue(element(waiting, "row.share").label.contains("Lease.pdf"))
            keepScreenshot(waiting, name: theme + "-share")
            tap(waiting, "choose.north")
            XCTAssertFalse(element(waiting, "choose.north").exists)
            XCTAssertTrue(element(waiting, "row.share").label.contains("Lease.pdf"))
            for count in ["one", "many"] {
                let list = Screen.launch("chats-" + count, appearance: theme)
                XCTAssertTrue(element(list, "chats.new").waitForExistence(timeout: 6))
                keepScreenshot(list, name: theme + "-" + count + "-list")
                tap(list, "chats.new")
                XCTAssertTrue(field(list).waitForExistence(timeout: 6))
                XCTAssertEqual(element(list, "choose.harbor").exists, count == "many")
                keepScreenshot(list, name: theme + "-" + count + "-new")
            }
        }
    }

    func testOffline() {
        for theme in ["light", "dark"] {
            let app = Screen.launch("chats-away", appearance: theme)
            XCTAssertTrue(element(app, "chat.menu").waitForExistence(timeout: 8))
            keepScreenshot(app, name: theme + "-away")
            tap(app, "chat.menu")
            XCTAssertTrue(app.staticTexts["Not on this phone yet"].waitForExistence(timeout: 5))
            keepScreenshot(app, name: theme + "-far")
            tap(app, "chat.back")
            tap(app, "company.north")
            tap(app, "chats.new")
            field(app).tap()
            field(app).typeText("A new claim")
            tap(app, "composer.send")
            let queued = NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS %@", "waiting to send", "A new claim")
            XCTAssertTrue(app.descendants(matching: .any).matching(queued).firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(element(app, "card.tryNow").exists)
            keepScreenshot(app, name: theme + "-waiting")
        }
    }

    func testShortReplyControl() {
        for theme in ["light", "dark"] {
            let app = Screen.launch("chats-short", appearance: theme)
            let hear = app.buttons["Hear Rich's reply"].firstMatch
            XCTAssertTrue(hear.waitForExistence(timeout: 8))
            keepScreenshot(app, name: theme + "-short")
            XCTAssertGreaterThan(hear.frame.width, 90)
            XCTAssertGreaterThanOrEqual(hear.frame.height, 44)
            XCTAssertLessThan(hear.frame.height, 54)
        }
    }

    func testFullMacPermission() {
        for theme in ["light", "dark"] {
            let app = Screen.launch("chats-job-full", appearance: theme, interactive: true, mac: "chats")
            XCTAssertTrue(element(app, "okay.changeTime").waitForExistence(timeout: 8))
            let foot = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "You can stop me from here.")).firstMatch
            XCTAssertTrue(foot.exists)
            keepScreenshot(app, name: theme + "-long-permission")
            tap(app, "okay.changeTime")
            tap(app, "okay.minutes")
            XCTAssertTrue(element(app, "okay.time").label.contains("2 minutes"))
            tap(app, "okay.time")
            XCTAssertTrue(element(app, "job.stop").waitForExistence(timeout: 6))
        }
    }

    func testJobs() {
        for theme in ["light", "dark"] {
            for choice in ["once", "always", "time"] {
                let app = Screen.launch("chats-job", appearance: theme, interactive: true, mac: "chats")
                XCTAssertTrue(element(app, "okay." + choice).waitForExistence(timeout: 8))
                if choice == "time" {
                    tap(app, "okay.changeTime")
                    tap(app, "okay.increase")
                    XCTAssertTrue(element(app, "okay.time").label.contains("3 hours"))
                    tap(app, "okay.minutes")
                    XCTAssertTrue(element(app, "okay.time").label.contains("3 minutes"))
                    keepScreenshot(app, name: theme + "-minutes")
                    tap(app, "okay.hours")
                    XCTAssertTrue(element(app, "okay.time").label.contains("3 hours"))
                    keepScreenshot(app, name: theme + "-time")
                } else if choice == "once" {
                    keepScreenshot(app, name: theme + "-okay")
                }
                tap(app, "okay." + choice)
                XCTAssertTrue(element(app, "job.stop").waitForExistence(timeout: 6))
                keepScreenshot(app, name: theme + "-working-" + choice)
                tap(app, "job.stop")
                XCTAssertTrue(app.staticTexts["Stopped. Your Mac is yours again."].waitForExistence(timeout: 4))
                keepScreenshot(app, name: theme + "-stopped-" + choice)
            }
            let app = Screen.launch("chats-picture", appearance: theme, interactive: true, mac: "chats")
            XCTAssertTrue(element(app, "richfile.warehouse").waitForExistence(timeout: 8))
            keepScreenshot(app, name: theme + "-picture")
            tap(app, "richfile.warehouse")
            XCTAssertTrue(element(app, "viewer.close").waitForExistence(timeout: 6))
            keepScreenshot(app, name: theme + "-viewer")
            tap(app, "viewer.close")
        }
    }
}
#endif
