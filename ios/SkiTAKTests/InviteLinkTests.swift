import XCTest
@testable import SkiTAK

final class InviteLinkTests: XCTestCase {

    private let token = "abcDEF123_-abcDEF123_-abcDEF123_-"

    func testWebLink() throws {
        let invite = try InviteLink.parse(" https://ski.example/join/\(token)\n").get()
        XCTAssertEqual(invite, InviteLink(host: "ski.example", port: nil, token: token))
        XCTAssertEqual(
            invite.enrollmentURL?.absoluteString,
            "https://ski.example/api/skitak/enroll/\(token)"
        )
    }

    func testAppLinkNamingItsServer() throws {
        let invite = try InviteLink.parse("skitak://join/\(token)?server=ski.example:8443").get()
        XCTAssertEqual(invite, InviteLink(host: "ski.example", port: 8443, token: token))
    }

    func testAppLinkWithoutServerNeedsAKnownOne() throws {
        let link = "skitak://join/\(token)"
        XCTAssertEqual(InviteLink.parse(link), .failure(.missingServer))
        XCTAssertEqual(try InviteLink.parse(link, knownServer: "ski.example").get().host, "ski.example")
    }

    func testRejectsEverythingElse() {
        for text in [
            "", "hello", "http://ski.example/join/\(token)", "https://ski.example/\(token)",
            "https://ski.example/join/short", "skitak://leave/\(token)?server=ski.example",
            "skitak://join/\(token)?server=ski.example/evil",
            "skitak://join/\(token)?server=good.example@evil.example",
            "https://good.example@evil.example/join/\(token)",
        ] {
            XCTAssertEqual(InviteLink.parse(text), .failure(.notAnInvite), text)
        }
    }
}
