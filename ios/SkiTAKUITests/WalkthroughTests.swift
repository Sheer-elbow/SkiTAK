import CoreLocation
import XCTest

/// Uses the app as a new member of a group would: joining, the map, chat, routes, an SOS, saving a picture of each screen. Needs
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
        let status = app.buttons["status"]
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        waitForLabel(of: status, toContain: "Live", timeout: 90)
        waitForLabel(of: status, toContain: "2 others", timeout: 60)
        pause(8)  // for the map's pictures to load
        picture("map-with-group")

        chatAndShareAPoint()
        drawAndShareARoute()
        chooseLayers()
        showIn3D(as: "tignes")
        lookUpAPoint(named: "height-and-slope")
        visitItaly()
        readConditions()

        // Keeps sharing while another app, or none, is on screen
        XCUIDevice.shared.press(.home)
        picture("in-the-background")
        pause(8)
        app.activate()
        waitForLabel(of: status, toContain: "Live", timeout: 30)

        app.buttons["SOS"].firstMatch.tap()
        let send = app.buttons["Send SOS to my group"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["my-position"].waitForExistence(timeout: 20))
        picture("get-help")
        send.tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'SOS sent at'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 60))
        picture("get-help-sos-sent")
        pause(6)  // until the notification stops covering Close
        app.buttons["Close"].firstMatch.tap()
        pause(1)
        picture("sos-sent")
        app.buttons["Cancel SOS"].firstMatch.tap()

        let theirs = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'SOS from BoldFox7'")).firstMatch
        XCTAssertTrue(theirs.waitForExistence(timeout: 30))
        theirs.tap()
        pause(3)
        picture("sos-from-someone-else")
        let confirm = app.buttons["Confirmed OK"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 20))
        confirm.tap()
        let clear = app.buttons["Clear SOS"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 20))
        picture("confirm-someone-is-ok")
        clear.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: theirs)
        wait(for: [gone], timeout: 30)
        picture("sos-cleared")
        app.buttons["Close"].firstMatch.tap()

        status.tap()
        let sharing = app.switches.firstMatch
        XCTAssertTrue(sharing.waitForExistence(timeout: 20))
        picture("status")
        sharing.switches.firstMatch.exists ? sharing.switches.firstMatch.tap() : sharing.tap()
        XCTAssertTrue(app.staticTexts["Paused"].firstMatch.waitForExistence(timeout: 30))
        picture("paused")
    }

    /// Runs second, by name, as the same person. 3D has to start from nothing, where the heights may have gaps.
    func testOpening3DAfterARestart() throws {
        guard ProcessInfo.processInfo.environment["SKITAK_INVITE"] != nil else {
            throw XCTSkip("Needs ios/test-server.py")
        }
        // For this test only: the area's own map, slope colours on, and sharing, which the first test paused
        app.launchArguments = [
            "-skitak.map.base", "", "-skitak.map.slopes", "<true/>", "-skitak.sharing", "<true/>",
        ]
        for (name, latitude, longitude, isInUK) in [
            ("cairn-gorm", 57.1166, -3.6436, true), ("ben-nevis", 56.7969, -5.0036, true),
            ("tignes", 45.4680, 6.9058, false),
        ] {
            app.terminate()
            XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: latitude, longitude: longitude))
            app.launch()
            pause(8)
            app.buttons["Show my position"].tap()  // in case the phone first gave its last place
            let noColours = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No slope colours'")).firstMatch
            XCTAssertTrue((isInUK ? noColours : app.staticTexts["over 45°"]).waitForExistence(timeout: 40), name)
            XCTAssertEqual(noColours.exists, isInUK, name)

            app.buttons["Show in 3D"].tap()
            let you = app.webViews["map-3d"].images["You"]
            XCTAssertTrue(you.waitForExistence(timeout: 40), "3D didn't start at \(name): \(app.debugDescription)")
            pause(35)  // it gives up after 30 seconds if it hasn't really started
            XCTAssertTrue(you.exists, "3D stopped at \(name)")
            XCTAssertEqual(noColours.exists, isInUK, name)
            picture(name + "-3d-after-a-restart")
        }
    }

    private func chatAndShareAPoint() {
        app.buttons["Chat"].tap()
        XCTAssertTrue(app.staticTexts["Lunch at one?"].waitForExistence(timeout: 20))
        let message = app.descendants(matching: .any)["message"].firstMatch
        message.tap()
        message.typeText("See you there")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["See you there"].waitForExistence(timeout: 20))
        picture("chat")
        XCTAssertFalse(app.buttons["Not confirmed. Try again"].exists)
        // The map's own SOS button is still there, underneath
        XCTAssertTrue(app.buttons.matching(identifier: "SOS").allElementsBoundByIndex.contains(where: \.isHittable))
        app.buttons["Map"].firstMatch.tap()

        let place = app.otherElements["map"].firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45))
        place.tap()
        let share = app.buttons["Share this point"]
        XCTAssertTrue(share.waitForExistence(timeout: 20))
        share.tap()
        let food = app.buttons["Food"]
        XCTAssertTrue(food.waitForExistence(timeout: 20))
        food.tap()
        let name = app.textFields["Name, such as Lunch"]
        name.tap()
        name.typeText("Meet here")
        picture("share-a-point")
        let family = app.buttons["Share with Family"]
        if !family.isHittable { app.swipeUp() }
        family.tap()
        pause(3)
        place.tap()  // now on the new point
        let remove = app.buttons["Remove for everyone"]
        XCTAssertTrue(remove.waitForExistence(timeout: 20))
        picture("shared-point")
        remove.tap()
    }

    private func drawAndShareARoute() {
        app.buttons["Routes"].tap()
        let shared = app.buttons["Shared"]
        XCTAssertTrue(shared.waitForExistence(timeout: 20))
        shared.tap()
        let theirs = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Morning loop'")).firstMatch
        XCTAssertTrue(theirs.waitForExistence(timeout: 20))
        picture("routes")
        theirs.tap()
        let hide = app.buttons["Hide"]
        XCTAssertTrue(hide.waitForExistence(timeout: 20))
        pause(4)
        picture("shared-route")
        hide.tap()

        app.buttons["Routes"].tap()
        app.buttons["Draw a route"].tap()
        let next = app.buttons["Next"]
        XCTAssertTrue(next.waitForExistence(timeout: 20))
        pause(1)
        let map = app.otherElements["map"].firstMatch
        for (x, y) in [(0.25, 0.35), (0.45, 0.45), (0.6, 0.38)] {
            map.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            pause(1)
        }
        picture("drawing-a-route")
        next.tap()
        let name = app.textFields["Name, such as Morning loop"]
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        name.tap()
        name.typeText("After lunch")
        app.buttons["People and teams I choose"].tap()
        let family = app.switches["Family"]
        for _ in 0..<4 where !(family.exists && family.isHittable) { app.swipeUp() }
        family.switches.firstMatch.exists ? family.switches.firstMatch.tap() : family.tap()
        picture("share-a-route")
        app.buttons["Save"].tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Shared with Family'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Export"].exists)
        pause(4)
        picture("saved-route")
        XCTAssertFalse(app.buttons["Not saved on the server yet. Try again"].exists)
        app.buttons["Delete"].firstMatch.tap()
        let confirm = app.buttons["Delete for everyone"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 20))
        confirm.tap()
        app.buttons["Show my position"].tap()
        pause(3)
    }

    private func chooseLayers() {
        app.buttons["Map layers"].tap()
        let slopes = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Slope angle'")).firstMatch
        let french = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'IGN'")).firstMatch
        XCTAssertTrue(french.waitForExistence(timeout: 20))
        picture("layers")
        french.tap()
        for _ in 0..<4 where !(slopes.exists && slopes.isHittable) { app.swipeUp() }
        slopes.switches.firstMatch.exists ? slopes.switches.firstMatch.tap() : slopes.tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["over 45°"].waitForExistence(timeout: 20))
        pause(8)
        picture("french-map-with-slopes")
    }

    private func showIn3D(as name: String, tapping places: [(x: Double, y: Double)] = [(0.3, 0.45)]) {
        app.buttons["Show in 3D"].tap()
        let map = app.webViews["map-3d"]
        XCTAssertTrue(map.waitForExistence(timeout: 20))
        // It goes back to the flat map by itself if 3D can't start
        XCTAssertTrue(map.images["You"].waitForExistence(timeout: 40), "3D didn't start: \(app.debugDescription)")
        pause(12)
        picture(name + "-3d")
        let details = app.descendants(matching: .any)["point-details"]
        var unanswered: [String] = []
        for (x, y) in places {
            if details.exists {
                app.buttons["Close"].firstMatch.tap()
                pause(1)
            }
            map.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            if !details.waitForExistence(timeout: 20) {
                unanswered.append("\(x), \(y)")
                picture(name + "-3d-no-answer")
            }
        }
        // The app's log, printed by the workflow, says how far each tap got
        XCTAssertEqual(unanswered, [], "Taps on the 3D map without an answer")
        XCTAssertTrue(app.buttons["SOS"].firstMatch.isHittable)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)).press(
            forDuration: 0.1, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45))
        )
        pause(6)
        picture(name + "-3d-moved")
        app.buttons["Close"].firstMatch.tap()
        app.buttons["Show flat map"].tap()
        XCTAssertTrue(app.otherElements["map"].firstMatch.waitForExistence(timeout: 20))
    }

    private func visitItaly() {
        goToItaly(with: "Piste map")
        picture("milky-way-piste-map")
        goToItaly(with: "OpenTopoMap")
        picture("milky-way")
        showIn3D(as: "milky-way", tapping: [(0.3, 0.45), (0.7, 0.4), (0.5, 0.5), (0.2, 0.35), (0.8, 0.5), (0.45, 0.3)])
        lookUpAPoint(named: "milky-way-height-and-slope")
        app.buttons["Show my position"].tap()
        pause(3)
    }

    private func goToItaly(with map: String) {
        app.buttons["Map layers"].tap()
        let choice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", map)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 20))
        choice.tap()
        let italy = app.buttons["Milky Way (Via Lattea)"]
        // To the end of the list: after one swipe the row can sit at the very
        // bottom of the screen, where a tap is lost
        for _ in 0..<2 { app.swipeUp() }
        pause(1)
        italy.tap()
        pause(8)
        XCTAssertFalse(italy.exists, "The layers didn't close")
    }

    private func readConditions() {
        app.buttons["Weather and avalanche"].tap()
        let italy = app.buttons["Milky Way (Via Lattea)"].firstMatch
        XCTAssertTrue(italy.waitForExistence(timeout: 20))
        pause(6)
        picture("conditions-tignes")
        italy.tap()
        pause(6)
        picture("conditions-milky-way")
        app.swipeUp()
        picture("conditions-milky-way-weather")
        app.buttons["Done"].firstMatch.tap()
    }

    private func lookUpAPoint(named name: String) {
        app.otherElements["map"].firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45)).tap()
        // Either a height or the reason there isn't one: this part needs their servers
        XCTAssertTrue(app.descendants(matching: .any)["point-details"].waitForExistence(timeout: 20))
        pause(5)
        picture(name)
        // Only there if the height was found
        let forecast = app.buttons["Forecast here"]
        if forecast.exists {
            forecast.tap()
            pause(6)
            picture(name + "-forecast")
            app.buttons["Done"].firstMatch.tap()
        }
        app.buttons["Close"].firstMatch.tap()
    }

    // MARK: - Helpers

    private func waitForLabel(of element: XCUIElement, toContain text: String, timeout: TimeInterval) {
        let contains = expectation(
            for: NSPredicate(format: "label CONTAINS %@", text), evaluatedWith: element
        )
        wait(for: [contains], timeout: timeout)
    }

    /// iOS asks about notifications and location, in no fixed order
    private func answerPermissionQuestions() {
        let deadline = Date().addingTimeInterval(40)
        var answered = 0
        while answered < 2, Date() < deadline {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 5) else { continue }
            picture("permission")
            let answers = ["Allow While Using App", "Allow"]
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
