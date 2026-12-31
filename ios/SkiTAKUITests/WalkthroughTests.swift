import XCTest

/// Uses the app as a new member of a group would, from pasting an invite to
/// cancelling an SOS, saving a picture of each screen. Needs
/// `ios/test-server.py`, as set up in .github/workflows/ios-walkthrough.yml.
final class WalkthroughTests: XCTestCase {

    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var pictureCount = 0

    override func setUp() {
        continueAfterFailure = false
    }

    func testJoiningSharingAndSOS() throws {
        guard let invite = ProcessInfo.processInfo.environment["SKITAK_INVITE"] else {
            throw XCTSkip("Needs ios/test-server.py")
        }
        app.launch()
        let linkField = app.textFields.firstMatch
        XCTAssertTrue(linkField.waitForExistence(timeout: 60))
        picture("welcome")

        linkField.tap()
        linkField.typeText(invite)
        picture("invite-pasted")
        app.buttons["Join"].firstMatch.tap()
        let confirmation = app.alerts["Join this group?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 20))
        picture("confirm-server")
        confirmation.buttons["Join"].tap()

        answerPermissionQuestions()
        XCTAssertTrue(app.staticTexts["Live"].waitForExistence(timeout: 90))
        XCTAssertTrue(gpsRow(contains: "Within").waitForExistence(timeout: 60))
        picture("sharing-live")

        // Keeps sharing while another app, or none, is on screen
        XCUIDevice.shared.press(.home)
        pause(3)
        picture("in-the-background")
        pause(15)
        app.activate()
        XCTAssertTrue(app.staticTexts["Live"].waitForExistence(timeout: 30))

        app.buttons["SOS"].firstMatch.tap()
        let send = app.buttons["Send SOS"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 20))
        picture("confirm-sos")
        send.tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'SOS sent at'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 60))
        picture("sos-sent")

        app.buttons["Cancel SOS"].tap()
        XCTAssertTrue(app.buttons["SOS"].firstMatch.waitForExistence(timeout: 20))

        let sharing = app.switches.firstMatch
        sharing.switches.firstMatch.exists ? sharing.switches.firstMatch.tap() : sharing.tap()
        XCTAssertTrue(app.staticTexts["Paused"].firstMatch.waitForExistence(timeout: 30))
        picture("paused")
    }

    // MARK: - Helpers

    private func gpsRow(contains text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// iOS asks about notifications and location, in no fixed order
    private func answerPermissionQuestions() {
        let deadline = Date().addingTimeInterval(40)
        var answered = 0
        while answered < 2, Date() < deadline {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 5) else { continue }
            picture("permission")
            let answers = ["Allow While Using App", "Change to Always Allow", "Allow"]
            guard let answer = answers.map({ alert.buttons[$0] }).first(where: \.exists) else { return }
            answer.tap()
            answered += 1
            pause(1)
        }
    }

    /// Holds each screen long enough to follow on the recording
    private func picture(_ name: String) {
        pause(2)
        pictureCount += 1
        guard let folder = ProcessInfo.processInfo.environment["SKITAK_PICTURES"] else { return }
        let file = URL(fileURLWithPath: folder)
            .appendingPathComponent("\(pictureCount)-\(name).png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}
