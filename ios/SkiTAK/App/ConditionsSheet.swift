import SwiftUI

/// The avalanche bulletin, measured snow and mountain forecast for a ski area
struct ConditionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("skitak.conditions.area") private var areaName = SkiArea.all[0].name

    @State private var bulletin: Result<Feed<Bulletin>, Error>?
    @State private var snow: [SnowStation: SnowReading]?
    @State private var forecast: Result<Feed<Forecast>, Error>?

    private var area: SkiArea { SkiArea.all.first { $0.name == areaName } ?? SkiArea.all[0] }

    var body: some View {
        NavigationStack {
            List {
                Picker("Ski area", selection: $areaName) {
                    ForEach(SkiArea.all) { Text($0.name).tag($0.name) }
                }
                .pickerStyle(.segmented)
                BulletinSection(area: area, result: bulletin)
                SnowSection(area: area, readings: snow)
                ForecastSections(point: area.forecastPoint, result: forecast)
            }
            .task(id: area) { await load(area) }
            .navigationTitle("Weather and avalanche")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func load(_ area: SkiArea) async {
        bulletin = nil
        snow = nil
        forecast = nil
        async let depths = SnowReading.load(area.snowStations)
        async let weather = attempt { try await Feed.load(
            Forecast.url(for: area.forecastPoint), keepAs: "forecast-\(area.south).json", parse: Forecast.parse
        ) }
        if let region = area.italianRegion {
            let loaded = await attempt { try await Feed.load(
                Bulletin.url(forItalianRegion: region), keepAs: "bulletin-\(region).json"
            ) { try Bulletin.parse($0, region: region) } }
            if !Task.isCancelled { bulletin = loaded }
        }
        let loaded = await weather
        if !Task.isCancelled { forecast = loaded }
        let measured = await depths
        if !Task.isCancelled { snow = measured }
    }
}

private func attempt<Value>(_ work: () async throws -> Value) async -> Result<Value, Error> {
    do { return .success(try await work()) } catch { return .failure(error) }
}

/// The forecast for a point tapped on the map
struct ForecastSheet: View {
    let point: ForecastPoint
    @Environment(\.dismiss) private var dismiss
    @State private var forecast: Result<Feed<Forecast>, Error>?

    var body: some View {
        NavigationStack {
            List { ForecastSections(point: point, result: forecast) }
                .task {
                    forecast = await attempt {
                        try await Feed.load(Forecast.url(for: point), keepAs: nil, parse: Forecast.parse)
                    }
                }
                .navigationTitle("Forecast here")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

// MARK: - Avalanche

private struct BulletinSection: View {
    let area: SkiArea
    let result: Result<Feed<Bulletin>, Error>?

    var body: some View {
        Section {
            if area.italianRegion != nil {
                content
            } else {
                Text("Météo-France's bulletin isn't in the app yet. Read it on their site before you go.")
            }
            Link("Read the full official bulletin", destination: area.bulletinPage)
        } header: {
            Text("Avalanche danger")
        } footer: {
            Text(area.italianRegion == nil
                ? "Opens Météo-France's site, in French."
                : "Issued by AINEVA and Arpa Piemonte, for the Italian side. Montgenèvre is in France: see Météo-France's bulletin for Thabor. "
                    + "Danger levels are for terrain outside open, marked pistes.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch result {
        case nil:
            HStack(spacing: 8) { ProgressView(); Text("Getting the bulletin…") }
        case .failure?:
            Text("No bulletin to show. That doesn't mean the danger is low.").foregroundStyle(.orange)
        case .success(let feed)?:
            let bulletin = feed.content
            // Redrawn, so that it is seen to expire while the screen is open
            TimelineView(.everyMinute) { timing(of: bulletin, at: $0.date) }
            if let savedAt = feed.savedAt { SavedNote(date: savedAt) }
            ForEach(Array(bulletin.dangerRatings.enumerated()), id: \.offset) { _, rating in
                HStack(spacing: 12) {
                    Text(rating.level.map { "\($0.number)" } ?? "?")
                        .font(.title2.bold())
                        .foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                        .background(
                            rating.level.map { Color(UIColor(rgb: $0.colour)) } ?? .gray,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                    VStack(alignment: .leading) {
                        Text(rating.level?.name ?? "No rating").font(.headline)
                        Text(rating.place).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(Array((bulletin.avalancheProblems ?? []).enumerated()), id: \.offset) { _, problem in
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.name).fontWeight(.semibold)
                    Text(problem.place).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            text("Avalanche activity", bulletin.avalancheActivity)
            text("Snowpack", bulletin.snowpackStructure)
            text("Next day", bulletin.tendency?.first)
        }
    }

    private func timing(of bulletin: Bulletin, at now: Date) -> some View {
        let format = Date.FormatStyle(date: .omitted, time: .shortened).weekday(.abbreviated).day().month(.abbreviated)
        let timing = bulletin.timing(at: now)
        return VStack(alignment: .leading, spacing: 2) {
            switch timing {
            case .current:  Text("Valid until \(bulletin.validTime.endTime.formatted(format))")
            case .upcoming: Text("Starts \(bulletin.validTime.startTime.formatted(format))").foregroundStyle(.orange)
            case .expired:  Text("Expired \(bulletin.validTime.endTime.formatted(format)). Don't rely on it.")
                    .fontWeight(.semibold).foregroundStyle(.red)
            }
            Text("Issued \(bulletin.publicationTime.formatted(format))").font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("bulletin-timing")
    }

    @ViewBuilder
    private func text(_ title: String, _ text: Bulletin.Text?) -> some View {
        if let plain = text?.plain, !plain.isEmpty {
            DisclosureGroup(title) { Text(plain).font(.subheadline) }
        }
    }
}

// MARK: - Snow

private struct SnowSection: View {
    let area: SkiArea
    /// Nil while they load
    let readings: [SnowStation: SnowReading]?

    var body: some View {
        Section {
            if let readings {
                ForEach(area.snowStations) { row($0, readings[$0]) }
            } else {
                HStack(spacing: 8) { ProgressView(); Text("Getting the readings…") }
            }
        } header: {
            Text("Snow on the ground, measured")
        } footer: {
            Text("Each is measured at one spot, and depth varies a lot nearby. It doesn't tell you the avalanche danger. "
                + (area.italianRegion == nil
                    ? "Source: Météo-France. Readings appear the day after."
                    : "Source: Arpa Piemonte - www.arpa.piemonte.it, automatic and not yet checked. "
                        + "Montgenèvre: Météo-France, the day after."))
        }
    }

    private func row(_ station: SnowStation, _ reading: SnowReading?) -> some View {
        let time = Date.FormatStyle(date: .omitted, time: .shortened).weekday(.abbreviated).day().month(.abbreviated)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(station.name), \(station.height.formatted()) m")
                Text(reading.map { $0.time.formatted(time) } ?? "No recent reading")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if let reading {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(reading.depth) cm").font(.headline)
                    if let new = reading.new {
                        Text("\(new) cm new").font(.footnote).foregroundStyle(.secondary)
                    } else if let before = reading.dayBefore {
                        Text("\(before) cm a day before").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Weather

private struct ForecastSections: View {
    let point: ForecastPoint
    let result: Result<Feed<Forecast>, Error>?

    var body: some View {
        Section {
            switch result {
            case nil:
                HStack(spacing: 8) { ProgressView(); Text("Getting the forecast…") }
            case .failure?:
                Text("Couldn't get the forecast. This needs a signal.").foregroundStyle(.orange)
            case .success(let feed)?:
                if let savedAt = feed.savedAt { SavedNote(date: savedAt) }
                // A kept copy can cover one day but not three
                let expected = [(24, "24 hours"), (72, "3 days")].compactMap { hours, name in
                    feed.content.snow(inNext: hours, from: Date()).map { "\(centimetres($0)) in \(name)" }
                }
                if !expected.isEmpty { LabeledContent("New snow forecast", value: expected.joined(separator: "\n")) }
                // A kept copy can start in the past
                table(feed.content.steps(inNext: 48, from: Date()),
                      time: .dateTime.weekday(.abbreviated).hour(), in: feed.content.timeZone)
            }
        } header: {
            Text("Weather at \(whole(point.height)) m, next 48 hours")
        }
        if case .success(let feed)? = result {
            Section {
                table(feed.content.days, time: .dateTime.weekday(.abbreviated).day(), in: feed.content.timeZone)
            } header: {
                Text("Next 7 days")
            } footer: {
                Text("[Weather data by Open-Meteo.com](https://open-meteo.com/) (CC BY 4.0)")
            }
        }
    }

    private func table(_ steps: [Forecast.Step], time: Date.FormatStyle, in zone: TimeZone) -> some View {
        var time = time
        time.timeZone = zone
        return Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                Text("")
                Text("°C")
                // Without this the list cuts them to one line, and hides the units
                Text("Gusts\nkm/h").fixedSize()
                Text("Snow\ncm").fixedSize()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            ForEach(steps) { step in
                let weather = Forecast.weather(step.weatherCode)
                GridRow {
                    Text(step.time.formatted(time))
                    Image(systemName: weather.symbol).accessibilityLabel(weather.name)
                    Text([step.lowest, step.temperature].compactMap { $0 }.map(whole).joined(separator: " to "))
                    Text(step.gust.map(whole) ?? "–")
                    Text(step.snow.map(snowDepth) ?? "–")
                }
            }
        }
        .font(.subheadline.monospacedDigit())
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("forecast")
    }

    private func snowDepth(_ value: Double) -> String { value > 0 && value < 1 ? "<1" : whole(value) }

    private func centimetres(_ value: Double) -> String { snowDepth(value) + " cm" }

    private func whole(_ value: Double) -> String {
        // Adding 0 turns "-0" into "0"
        (value.rounded() + 0).formatted(.number.precision(.fractionLength(0)))
    }
}

private struct SavedNote: View {
    let date: Date

    var body: some View {
        Text("Couldn't update. This copy was saved \(date.formatted(date: .abbreviated, time: .shortened)).")
            .font(.footnote)
            .foregroundStyle(.orange)
    }
}
