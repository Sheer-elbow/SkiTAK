import Foundation

/// Somewhere the depth of snow is measured, and published without a key
struct SnowStation: Hashable, Identifiable {
    enum Source: Hashable {
        /// By the station's number in Météo-France's mountain network
        case meteoFrance(String)
        /// By the station's code at Arpa Piemonte
        case piedmont(String)
    }

    let name: String
    /// Metres
    let height: Int
    let source: Source

    var id: Self { self }
}

/// A measured depth. Forecast models also give one, but at these stations they
/// were out by up to ten times (31 December 2026), so the app doesn't show it.
struct SnowReading: Equatable {
    let time: Date
    /// Centimetres, like the rest
    let depth: Int
    /// Fallen in the 24 hours to that morning's reading. France only.
    var new: Int?
    /// The depth 24 hours earlier. Italy only.
    var dayBefore: Int?

    /// An older one says too little about today
    func isRecent(at now: Date) -> Bool { time > now.addingTimeInterval(-7 * 24 * 3600) }

    /// The stations with no reading to show are left out
    static func load(
        _ stations: [SnowStation], now: Date = Date(), session: URLSession = .shared,
        folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    ) async -> [SnowStation: SnowReading] {
        var found: [SnowStation: SnowReading] = [:]
        var french: [String: SnowStation] = [:]
        // All at once, so that a poor signal is waited for once
        await withTaskGroup(of: (SnowStation, SnowReading?).self) { group in
            for station in stations {
                switch station.source {
                case .meteoFrance(let number):
                    french[number] = station
                case .piedmont(let code):
                    group.addTask {
                        (station, try? await Feed.load(
                            piedmontURL(code, now: now), keepAs: "snow-\(code).json", session: session, folder: folder, parse: parsePiedmont
                        ).content)
                    }
                }
            }
            for await (station, reading) in group { found[station] = reading }
        }
        // Each year has its own file, which starts late: on 1 January 2027 there
        // was none, and a station isn't in it until its first reading.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let year = utc.component(.year, from: now)
        for year in [year, year - 1] where !french.isEmpty {
            let readings = try? await Feed.load(
                franceURL(year), keepAs: "snow-\(year).csv.gz", session: session, folder: folder, parse: parseFrance
            ).content
            for (number, station) in french {
                guard let reading = readings?[number] else { continue }
                found[station] = reading
                french[number] = nil
            }
        }
        return found.filter { $0.value.isRecent(at: now) }
    }

    // MARK: - Italy

    static func piedmontURL(_ code: String, now: Date) -> URL {
        let day = ISO8601DateFormatter()
        day.formatOptions = .withFullDate
        let from = day.string(from: now.addingTimeInterval(-2 * 24 * 3600))
        return URL(string: "https://utility.arpa.piemonte.it/api_realtime/data_pie?station_code=\(code)&date_from=\(from)")!
    }

    static func parsePiedmont(_ data: Data) throws -> SnowReading {
        struct Reply: Decodable { let data: [Hour] }
        struct Hour: Decodable {
            let date: Date
            let snow_height: Double?
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let depths = try decoder.decode(Reply.self, from: data).data
            .compactMap { hour in hour.snow_height.flatMap { $0 >= 0 ? (time: hour.date, depth: Int($0.rounded())) : nil } }
        guard let last = depths.max(by: { $0.time < $1.time }) else { throw CocoaError(.coderValueNotFound) }
        let dayBefore = depths.first { $0.time == last.time.addingTimeInterval(-24 * 3600) }
        return SnowReading(time: last.time, depth: last.depth, dayBefore: dayBefore?.depth)
    }

    // MARK: - France

    static func franceURL(_ year: Int) -> URL {
        URL(string: "https://meteofrance.s3.sbg.io.cloud.ovh.net/data/OBS/NIVOSE/nivo_\(year).csv.gz")!
    }

    /// Every station's last reading, by its number
    static func parseFrance(_ data: Data) throws -> [String: SnowReading] {
        let lines = String(decoding: try unzip(data), as: UTF8.self).split(whereSeparator: \.isNewline)
        let names = lines.first?.components(separatedBy: ";") ?? []
        guard let number = names.firstIndex(of: "geo_id_wmo"), let time = names.firstIndex(of: "validity_time"),
              let depth = names.firstIndex(of: "ht_neige"), let new = names.firstIndex(of: "ssfrai"),
              let period = names.firstIndex(of: "perssfrai")
        else { throw CocoaError(.fileReadCorruptFile) }

        // Times are all in one form, so they sort as text
        var last: [String: [String]] = [:]
        var lastNew: [String: [String]] = [:]
        for line in lines.dropFirst() {
            let row = line.components(separatedBy: ";")
            guard row.count == names.count else { continue }
            func keep(_ row: [String], in rows: inout [String: [String]]) {
                if (rows[row[number]]?[time] ?? "") < row[time] { rows[row[number]] = row }
            }
            if centimetres(row[depth]) != nil { keep(row, in: &last) }
            // -99 marks a full day's new snow. A midday reading's is for a few hours.
            if row[period] == "-99", centimetres(row[new]) != nil { keep(row, in: &lastNew) }
        }
        let clock = ISO8601DateFormatter()
        return last.compactMapValues { row in
            guard let at = clock.date(from: row[time]), let depth = centimetres(row[depth]) else { return nil }
            var reading = SnowReading(time: at, depth: depth)
            if let fresh = lastNew[row[number]], let freshAt = clock.date(from: fresh[time]),
               abs(at.timeIntervalSince(freshAt)) < 12 * 3600 {
                reading.new = centimetres(fresh[new])
            }
            return reading
        }
    }

    private static func centimetres(_ metres: String) -> Int? {
        Double(metres).flatMap { (0..<20).contains($0) ? Int(($0 * 100).rounded()) : nil }
    }

    /// Reads a .gz file. iOS only unpacks what is inside one, so this takes off
    /// its heading (10 bytes, then here the file's name) and its 8-byte ending.
    private static func unzip(_ file: Data) throws -> Data {
        let bytes = [UInt8](file)
        guard bytes.count > 18, bytes[0...2] == [0x1f, 0x8b, 8], bytes[3] == 0 || bytes[3] == 8,
              let start = bytes[3] == 0 ? 10 : bytes[10...].firstIndex(of: 0).map({ $0 + 1 }), start < bytes.count - 8
        else { throw CocoaError(.fileReadCorruptFile) }
        return try NSData(data: Data(bytes[start..<(bytes.count - 8)])).decompressed(using: .zlib) as Data
    }
}
