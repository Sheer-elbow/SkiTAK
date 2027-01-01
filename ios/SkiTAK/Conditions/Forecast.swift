import Foundation

struct ForecastPoint: Hashable, Identifiable {
    let latitude: Double
    let longitude: Double
    /// Metres. The forecast is for this height, not for the nearest village.
    let height: Double

    var id: Self { self }
}

/// A mountain forecast from Open-Meteo: free for non-commercial use, no key.
struct Forecast {
    let timeZone: TimeZone
    /// The next 72 hours, three hours at a time
    let steps: [Step]
    let days: [Step]

    struct Step: Identifiable {
        let time: Date
        let weatherCode: Int?
        /// The lowest is only given for days
        var lowest: Double?
        let temperature: Double?
        /// The strongest in the period, in km/h
        let gust: Double?
        /// Fallen in the period, in cm
        let snow: Double?

        var id: Date { time }
    }

    static func url(for point: ForecastPoint) -> URL {
        func text(_ value: Double, _ places: Int) -> String {
            String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            // About 100 m: as close as the forecast needs, and no closer
            URLQueryItem(name: "latitude", value: text(point.latitude, 3)),
            URLQueryItem(name: "longitude", value: text(point.longitude, 3)),
            URLQueryItem(name: "elevation", value: text(point.height, 0)),
            // Not its freezing level, which contradicts its own temperatures over the Alps
            URLQueryItem(name: "hourly", value: "temperature_2m,wind_gusts_10m,snowfall,weather_code"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,wind_gusts_10m_max,snowfall_sum,weather_code"),
            URLQueryItem(name: "forecast_hours", value: "72"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
        ]
        return components.url!
    }

    static func parse(_ data: Data) throws -> Forecast {
        struct Reply: Decodable {
            let timezone: String
            let hourly: Hourly
            let daily: Daily
        }
        struct Hourly: Decodable {
            let time: [Date]
            let temperature_2m, wind_gusts_10m, snowfall: [Double?]
            let weather_code: [Int?]
        }
        struct Daily: Decodable {
            let time: [Date]
            let temperature_2m_max, temperature_2m_min, wind_gusts_10m_max, snowfall_sum: [Double?]
            let weather_code: [Int?]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let reply = try decoder.decode(Reply.self, from: data)
        let hourly = reply.hourly, daily = reply.daily
        guard [hourly.temperature_2m, hourly.wind_gusts_10m, hourly.snowfall]
                .allSatisfy({ $0.count == hourly.time.count }), hourly.weather_code.count == hourly.time.count,
              [daily.temperature_2m_max, daily.temperature_2m_min, daily.wind_gusts_10m_max, daily.snowfall_sum]
                .allSatisfy({ $0.count == daily.time.count }), daily.weather_code.count == daily.time.count
        else { throw URLError(.cannotParseResponse) }

        return Forecast(
            timeZone: TimeZone(identifier: reply.timezone) ?? .current,
            steps: stride(from: 0, to: hourly.time.count, by: 3).map { start in
                let hours = start..<min(start + 3, hourly.time.count)
                // Part of the three hours would look like less snow or wind
                func complete(_ values: [Double?]) -> [Double]? {
                    let known = values[hours].compactMap { $0 }
                    return known.count == hours.count ? known : nil
                }
                return Step(
                    time: hourly.time[start],
                    // Higher codes are worse weather
                    weatherCode: hourly.weather_code[hours].compactMap { $0 }.max(),
                    temperature: hourly.temperature_2m[start],
                    gust: complete(hourly.wind_gusts_10m)?.max(),
                    snow: complete(hourly.snowfall)?.reduce(0, +)
                )
            },
            days: daily.time.indices.map { day in
                Step(
                    time: daily.time[day],
                    weatherCode: daily.weather_code[day],
                    lowest: daily.temperature_2m_min[day],
                    temperature: daily.temperature_2m_max[day],
                    gust: daily.wind_gusts_10m_max[day],
                    snow: daily.snowfall_sum[day]
                )
            }
        )
    }

    /// The steps in the next so many hours, with the one under way
    func steps(inNext hours: Int, from now: Date) -> [Step] {
        steps.filter { $0.time > now.addingTimeInterval(-3 * 3600) && $0.time <= now.addingTimeInterval(Double(hours - 3) * 3600) }
    }

    /// New snow forecast, in cm. Nil if any of it isn't known, as in an old copy.
    func snow(inNext hours: Int, from now: Date) -> Double? {
        let known = steps(inNext: hours, from: now).compactMap(\.snow)
        return known.count == hours / 3 ? known.reduce(0, +) : nil
    }

    /// What a WMO weather code looks like, and its name
    static func weather(_ code: Int?) -> (symbol: String, name: String) {
        switch code {
        case 0?:                 return ("sun.max", "Clear")
        case 1?, 2?:             return ("cloud.sun", "Some cloud")
        case 3?:                 return ("cloud", "Cloudy")
        case 45?, 48?:           return ("cloud.fog", "Fog")
        case 51?, 53?, 55?, 61?, 63?, 65?, 80?, 81?, 82?: return ("cloud.rain", "Rain")
        case 56?, 57?, 66?, 67?: return ("cloud.sleet", "Freezing rain")
        case 71?, 73?, 75?, 77?, 85?, 86?: return ("cloud.snow", "Snow")
        case 95?, 96?, 99?:      return ("cloud.bolt", "Thunderstorm")
        default:                 return ("questionmark", "Not known")
        }
    }
}
