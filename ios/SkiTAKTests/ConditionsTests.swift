import XCTest
@testable import SkiTAK

final class ConditionsTests: XCTestCase {

    // MARK: - Avalanche

    /// The real bulletin for 31 December 2026, unchanged
    private func bulletinFile() throws -> Data {
        let file = Bundle(for: Self.self).url(forResource: "IT-21_en_CAAMLv6", withExtension: "json")
        return try Data(contentsOf: XCTUnwrap(file))
    }

    func testReadsTheBulletinForTheMilkyWay() throws {
        let region = try XCTUnwrap(SkiArea.all[1].italianRegion)
        let bulletin = try Bulletin.parse(bulletinFile(), region: region)
        // As drawn on the bulletin's own map. The next region along is all "low".
        XCTAssertEqual(bulletin.dangerRatings.map(\.level?.number), [1, 2])
        XCTAssertEqual(bulletin.dangerRatings.map(\.place), ["Below 2000 m", "Above 2000 m"])

        let problems = try XCTUnwrap(bulletin.avalancheProblems)
        XCTAssertEqual(problems.map(\.name), ["New snow", "Persistent weak layers"])
        XCTAssertEqual(problems[0].place, "All directions · Above 2000 m")
        XCTAssertEqual(problems[1].place, "Slopes facing N, NE, E, SE, NW · Above 2300 m")

        let activity = try XCTUnwrap(bulletin.avalancheActivity?.plain)
        XCTAssertTrue(activity.hasPrefix("In particular along the border with France"))
        XCTAssertFalse(activity.contains("<"))
    }

    func testAnOldBulletinIsExpired() throws {
        let bulletin = try Bulletin.parse(bulletinFile(), region: "IT-21-TO-03")
        XCTAssertEqual(bulletin.timing(at: bulletin.validTime.startTime.addingTimeInterval(-1)), .upcoming)
        XCTAssertEqual(bulletin.timing(at: bulletin.validTime.startTime), .current)
        XCTAssertEqual(bulletin.timing(at: bulletin.validTime.endTime), .expired)
    }

    func testAMissingRatingIsNeverShownAsLow() throws {
        XCTAssertThrowsError(try Bulletin.parse(bulletinFile(), region: "IT-21-XX-99"))
        for value in ["no_rating", "no_snow", "something new"] {
            let rating = Bulletin.Rating(mainValue: value, elevation: nil, validTimePeriod: nil)
            XCTAssertNil(rating.level)
        }
    }

    // MARK: - Weather

    /// In the form Open-Meteo documents, with a gap in the data
    private let forecastReply = Data("""
        {"timezone": "Europe/Paris", "elevation": 2700,
         "hourly": {"time": [1798740000, 1798743600, 1798747200, 1798750800, 1798754400],
            "temperature_2m": [-8.4, -8.0, -7.5, -7.0, -7.0], "wind_gusts_10m": [40.3, 61.6, 55, 30, null],
            "snowfall": [0.4, 0.7, 0, 0, null], "freezing_level_height": [900, 950, 980, null, null],
            "weather_code": [3, 73, 3, null, null]},
         "daily": {"time": [1798671600], "temperature_2m_max": [-6.1], "temperature_2m_min": [-11.2],
            "wind_gusts_10m_max": [72], "snowfall_sum": [12.3], "weather_code": [75]}}
        """.utf8)

    func testAddsUpThreeHoursAtATime() throws {
        let forecast = try Forecast.parse(forecastReply)
        XCTAssertEqual(forecast.timeZone.identifier, "Europe/Paris")
        XCTAssertEqual(forecast.steps.count, 2)
        XCTAssertEqual(forecast.steps[0].temperature, -8.4)
        XCTAssertEqual(forecast.steps[0].gust, 61.6)
        XCTAssertEqual(try XCTUnwrap(forecast.steps[0].snow), 1.1, accuracy: 0.001)
        XCTAssertEqual(Forecast.weather(forecast.steps[0].weatherCode).name, "Snow")
        // Part of the total is missing, so there is no total
        XCTAssertNil(forecast.steps[1].snow)
        XCTAssertNil(forecast.steps[1].gust)
        XCTAssertEqual(forecast.days[0].lowest, -11.2)
    }

    func testAsksForTheHeightOnTheMountain() throws {
        let url = Forecast.url(for: ForecastPoint(latitude: 45.44804, longitude: 6.943, height: 2700.4))
        let query = try XCTUnwrap(url.query)
        XCTAssertTrue(query.contains("latitude=45.448&longitude=6.943&elevation=2700&"))
    }

    // MARK: - Without signal

    func testKeepsTheLastCopyForWhenThereIsNoSignal() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            FakeServers.replies = [:]
            try? FileManager.default.removeItem(at: folder)
        }
        func load() async throws -> Feed<Forecast> {
            try await Feed.load(
                URL(string: "https://weather.example/")!, keepAs: "forecast.json",
                session: FakeServers.session(), folder: folder, parse: Forecast.parse
            )
        }
        FakeServers.replies = ["weather.example": forecastReply]
        let fresh = try await load()
        XCTAssertNil(fresh.savedAt)

        // Neither an error page nor no signal may replace the kept copy
        for replies in [["weather.example": Data("<html>".utf8)], [:]] {
            FakeServers.replies = replies
            let kept = try await load()
            XCTAssertNotNil(kept.savedAt)
            XCTAssertEqual(kept.content.steps.count, 2)
        }
    }
}
