import Foundation

/// One region's official avalanche bulletin. It comes in CAAML v6, the form
/// Europe's avalanche services share. The app only repeats what it says, and
/// never works out a danger level of its own.
struct Bulletin: Decodable {
    let publicationTime: Date
    let validTime: Period
    let dangerRatings: [Rating]
    let avalancheProblems: [Problem]?
    let avalancheActivity: Text?
    let snowpackStructure: Text?
    let tendency: [Text]?
    private let regions: [Region]

    struct Period: Decodable {
        let startTime: Date
        let endTime: Date
    }

    struct Rating: Decodable {
        let mainValue: String
        let elevation: Elevation?
        let validTimePeriod: String?

        /// Nil for "no rating" and anything else that isn't one of the five
        var level: DangerLevel? { DangerLevel.all.first { $0.value == mainValue } }
        var place: String { [elevation?.text ?? "All heights", timeOfDay(validTimePeriod)].compactMap { $0 }.joined(separator: ", ") }
    }

    struct Problem: Decodable {
        let problemType: String
        let elevation: Elevation?
        let aspects: [String]?
        let validTimePeriod: String?

        var name: String { problemType.replacingOccurrences(of: "_", with: " ").capitalizedFirst }
        var place: String {
            let compass = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
            let named = compass.filter { aspects?.contains($0) ?? false }
            let slopes = named.isEmpty ? nil
                : named.count == compass.count ? "All directions" : "Slopes facing " + named.joined(separator: ", ")
            return [slopes, elevation?.text, timeOfDay(validTimePeriod)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    struct Elevation: Decodable {
        let lowerBound: String?
        let upperBound: String?

        var text: String? {
            switch (lowerBound.map(Self.name), upperBound.map(Self.name)) {
            case (let low?, let high?): return "\(low) to \(high)"
            case (let low?, nil):       return "Above \(low)"
            case (nil, let high?):      return "Below \(high)"
            case (nil, nil):            return nil
            }
        }

        private static func name(_ bound: String) -> String {
            bound == "treeline" ? "the tree line" : "\(bound) m"
        }
    }

    struct Text: Decodable {
        let highlights: String?
        let comment: String?

        /// Without the bulletin's few HTML tags
        var plain: String {
            [highlights, comment].compactMap { $0 }.joined(separator: "\n\n")
                .replacingOccurrences(of: "(\\s*<br ?/?>\\s*)+", with: "\n\n", options: .regularExpression)
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        }
    }

    private struct Region: Decodable { let regionID: String }

    // MARK: - Reading it

    enum Timing { case current, upcoming, expired }

    func timing(at now: Date) -> Timing {
        now >= validTime.endTime ? .expired : now < validTime.startTime ? .upcoming : .current
    }

    static func url(forItalianRegion region: String) -> URL {
        // IT-21-TO-03 is in the bulletin for IT-21, Piedmont
        let country = region.split(separator: "-").prefix(2).joined(separator: "-")
        return URL(string: "https://bollettini.aineva.it/albina_files/latest/\(country)_en_CAAMLv6.json")!
    }

    static func parse(_ data: Data, region: String) throws -> Bulletin {
        struct File: Decodable { let bulletins: [Bulletin] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let found = try decoder.decode(File.self, from: data).bulletins
            .first { $0.regions.contains { $0.regionID == region } }
        guard let found else { throw CocoaError(.coderValueNotFound) }
        return found
    }
}

/// The European danger scale, in its official colours
struct DangerLevel: Equatable {
    let number: Int
    let value: String
    let colour: UInt32

    var name: String { value.replacingOccurrences(of: "_", with: " ").capitalizedFirst }

    static let all = [
        DangerLevel(number: 1, value: "low", colour: 0xCCFF66),
        DangerLevel(number: 2, value: "moderate", colour: 0xFFFF00),
        DangerLevel(number: 3, value: "considerable", colour: 0xFF9900),
        DangerLevel(number: 4, value: "high", colour: 0xFF0000),
        DangerLevel(number: 5, value: "very_high", colour: 0xFF0000),
    ]
}

private func timeOfDay(_ period: String?) -> String? {
    switch period {
    case "earlier": return "earlier in the day"
    case "later":   return "later in the day"
    default:        return nil
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
