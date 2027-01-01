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
            "snowfall": [0.4, 0.7, 0, 0, null],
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

    // MARK: - Snow

    /// Real rows for Tignes and Val d'Isère, zipped as Météo-France does, with
    /// a midday reading added at the end
    private let frenchSnow = Data(base64Encoded: """
        H4sICAAAAAAC/25pdm9fMjAyNi5jc3YAtZTNjpswEMfvfYp9gaDxt82cemzPqx5yQWxwEqTEpOBsdt++YxtSdleqVHULAo+HwZ4f/xlObcTTEP
        Dgh6bvmtt5wK+n2Mdr5+++/jBMGNqzx9Hv/ejDzjexp2kfJj/GYj+3p77r42uZdR3u9xgxdnjF2w1vDG8cA4andsJjuu1OuDvj7ojjyCXGwDjd
        kvWSrBeyjrEJvj94nKb92PZ48eNiHX2YLp4tBq0cru2BHMsrPraLeRmHfTMNgYByUEOZ0r7tNPk5oiVP0/lpNxbz4MN4917aMRbbv1yGYo399P
        OaIJuWvhWRlnFJuMyKmfLdHT1GH/x1bHx7xQO5QnMZfTec50kYzk+0ZZl0PX3qOOJxOA+Uiu+jx3PzPJzK6l+kqqRUqCtnLNMGjXQWmVUSYcMV
        bGBjhAApQeKP9vTQPXwjlfzD94GG9hWRA9cbxjfcPoKrwdZKb984Ta1MDbBFB8grurSqrKJBVhytRcinwHwABSwRyI2ohCKfcvnBxjk02qJgkK
        NMxSmKTJXf5TgPtBYjBMhs2gohEh5kwzgC4WBhhcedlrTiY38IfnpPpEQt+PadkxUiyGmldCGlAGhob43zwbWodMZQKVGoDE/xbM3BUpjOYcQh
        FwBGq8IdhuNnqsR0UonZN0yM18KtmQxLOSc0JlGLWSXA38dvWRSB0/VBFvggyyeCuEeiSFKw7RunSYolEM6XetMVSyisMhYNyzIBVchdpiwPIf
        PK/aHaZHr6AUvM1ebg09AEW9BWnZScppb6jmaySrxShGagEhKpZQraXIG29JJN9BRjUpFCpTXd2LoIWSpCWmLGm7GywvTzRJc+FRHCv/ZTQnA1
        lzWw7TsnwJ2LyRksaZL+D7QH2rVYkHEyFvVUFsus1TIFRxUcO/PkcoBiu/UP4n9KRm0l4d8ls4mRl0b7S8l+Afx52p6SBwAA
        """, options: .ignoreUnknownCharacters)!

    func testReadsMeasuredSnowInFrance() throws {
        let readings = try SnowReading.parseFrance(frenchSnow)
        XCTAssertEqual(readings["7904"], SnowReading(time: try date("2026-12-31T09:00:00Z"), depth: 79, new: 7))
        // The midday depth, with the morning's figure for a full day's new snow
        XCTAssertEqual(readings["7498"], SnowReading(time: try date("2026-12-31T12:40:00Z"), depth: 68, new: 11))

        XCTAssertThrowsError(try SnowReading.parseFrance(Data("<html>".utf8)))
        XCTAssertThrowsError(try SnowReading.parseFrance(frenchSnow.prefix(200)))
    }

    /// In Arpa Piemonte's form, with the gap its stations sometimes have
    private let italianSnow = Data("""
        {"page": 1, "data": [
            {"station_code": "257", "date": "2026-12-31T12:00:00+01:00", "snow_height": 60},
            {"station_code": "257", "date": "2026-12-31T13:00:00+01:00", "snow_height": 62},
            {"station_code": "257", "date": "2027-01-01T13:00:00+01:00", "snow_height": 67},
            {"station_code": "257", "date": "2027-01-01T14:00:00+01:00", "snow_height": null}]}
        """.utf8)

    func testReadsMeasuredSnowInItaly() throws {
        XCTAssertEqual(
            try SnowReading.parsePiedmont(italianSnow),
            SnowReading(time: try date("2027-01-01T12:00:00Z"), depth: 67, dayBefore: 62)
        )
        XCTAssertThrowsError(try SnowReading.parsePiedmont(Data(#"{"data": []}"#.utf8)))
    }

    func testFindsLastYearsSnowInTheNewYearButNotOldSnow() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            FakeServers.replies = [:]
            try? FileManager.default.removeItem(at: folder)
        }
        // There is no nivo_2027.csv.gz yet
        FakeServers.replies = ["nivo_2026.csv.gz": frenchSnow, "utility.arpa.piemonte.it": italianSnow]
        func depths(_ area: SkiArea, _ now: String) async throws -> [String: Int] {
            let found = await SnowReading.load(
                area.snowStations, now: try date(now), session: FakeServers.session(), folder: folder
            )
            return Dictionary(uniqueKeysWithValues: found.map { ($0.key.name, $0.value.depth) })
        }
        let tignes = try await depths(SkiArea.all[0], "2027-01-01T16:00:00Z")
        XCTAssertEqual(tignes, ["Tignes": 79, "Val d'Isère": 68])
        // Montgenèvre isn't in this file, and is left out rather than guessed
        let milkyWay = try await depths(SkiArea.all[1], "2027-01-01T16:00:00Z")
        XCTAssertEqual(milkyWay.count, 3)
        XCTAssertNil(milkyWay["Montgenèvre"])

        // Kept for when there is no signal, until it is a week old
        FakeServers.replies = [:]
        let kept = try await depths(SkiArea.all[0], "2027-01-03T16:00:00Z")
        XCTAssertEqual(kept, tignes)
        let old = try await depths(SkiArea.all[0], "2027-01-08T16:00:00Z")
        XCTAssertTrue(old.isEmpty)
    }

    private func date(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text)) }

    func testAddsUpTheSnowForecast() throws {
        let start = Date(timeIntervalSince1970: 1_798_740_000)
        func forecast(_ snow: [Double?]) -> Forecast {
            Forecast(timeZone: .current, steps: snow.enumerated().map { index, snow in
                Forecast.Step(time: start.addingTimeInterval(Double(index) * 3 * 3600), weatherCode: nil, temperature: nil, gust: nil, snow: snow)
            }, days: [])
        }
        let full = forecast(Array(repeating: 2, count: 24))
        let now = start.addingTimeInterval(1800)
        XCTAssertEqual(full.snow(inNext: 24, from: now), 16)
        XCTAssertEqual(full.snow(inNext: 72, from: now), 48)
        XCTAssertEqual(full.steps(inNext: 48, from: now).count, 16)
        // An old copy, or a gap, would look like less snow
        XCTAssertNil(full.snow(inNext: 72, from: start.addingTimeInterval(6 * 3600)))
        XCTAssertNil(forecast([2, nil] + Array(repeating: 2, count: 22)).snow(inNext: 24, from: now))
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
