import CoreLocation
import SwiftUI

/// About the person, place or route last tapped on the map
struct SelectionCard: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var group: GroupStore
    @EnvironmentObject var shared: ShareStore
    @EnvironmentObject var locationManager: LocationManager

    let selection: MapSelection
    let onShow: (Route) -> Void
    let onEdit: (Route) -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            switch selection {
            case .person(let id):
                TimelineView(.periodic(from: .now, by: 5)) { timeline in
                    person(id, now: timeline.date)
                }
            case .point(let latitude, let longitude):
                let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                VStack(alignment: .leading, spacing: 8) {
                    PointDetails(point: point, distance: distance(to: point))
                    SharePointButton(latitude: latitude, longitude: longitude, onShared: onClose)
                }
            case .shared(let id):
                sharedPoint(id)
            case .route(let id):
                RouteDetails(id: id, onShow: onShow, onEdit: onEdit, onClose: onClose)
            }
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("Close")
        }
        .padding(.leading, 14)
        .padding(.bottom, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func sharedPoint(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let point = shared.item(id) {
                Text(point.text).font(.headline)
                Text((point.isOwn ? "You" : point.sender)
                    + (shared.destination(of: point).map { " to \($0)" } ?? "")
                    + " · " + point.time.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(.secondary)
                if let distance = distance(to: point.coordinate) {
                    Text(distance).foregroundStyle(.secondary)
                }
                if !point.isConfirmed {
                    Button("Not confirmed. Try again") { model.sendAgain(point) }
                }
                if point.isOwn {
                    Button("Remove for everyone", role: .destructive) {
                        model.removePoint(point)
                        onClose()
                    }
                }
            } else {
                Text("This point was removed").foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .padding(.top, 12)
    }

    @ViewBuilder
    private func person(_ id: String, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let person = group.people[id] {
                Text(person.callsign).font(.headline)
                Text(seen(person, now: now))
                    .foregroundStyle(person.isOutOfDate(at: now) ? .orange : .secondary)
                Text(facts(about: person)).foregroundStyle(.secondary)
            } else if let alert = group.alerts[id] {
                Text("SOS from \(alert.callsign)").font(.headline)
                if let point = alert.coordinate, let distance = distance(to: point) {
                    Text(distance).foregroundStyle(.secondary)
                } else {
                    Text("Sent without a position").foregroundStyle(.secondary)
                }
            } else {
                Text("No longer in the group").foregroundStyle(.secondary)
            }
            if let alert = group.alerts[id], group.clearable.contains(id) {
                ClearSOSButton(sos: alert)
            }
        }
        .font(.subheadline)
        .padding(.top, 12)
    }

    private func seen(_ person: GroupStore.Person, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(person.lastSeen))
        let age: String
        switch seconds {
        case ..<60:   age = "less than a minute ago"
        case ..<3600: age = "\(Int(seconds / 60)) min ago"
        default:      age = "at \(person.lastSeen.formatted(date: .omitted, time: .shortened))"
        }
        return person.isOutOfDate(at: now) ? "Last seen here \(age)" : "Here \(age)"
    }

    private func facts(about person: GroupStore.Person) -> String {
        var facts: [String] = []
        if let distance = distance(to: person.coordinate) { facts.append(distance) }
        if let speed = person.speed, speed >= 0.5 { facts.append("\(Int((speed * 3.6).rounded())) km/h") }
        if let battery = person.battery { facts.append("\(battery)% battery") }
        return facts.joined(separator: " · ")
    }

    private func distance(to point: CLLocationCoordinate2D) -> String? {
        guard let own = locationManager.location else { return nil }
        let metres = own.distance(from: CLLocation(latitude: point.latitude, longitude: point.longitude))
        return "\(Distance.text(metres)) from you"
    }
}

/// For the people who may say that someone is OK: instructors and admins
private struct ClearSOSButton: View {
    @EnvironmentObject var model: AppModel
    let sos: GroupStore.SOS

    @State private var isConfirming = false
    @State private var isAsked = false

    var body: some View {
        Button(isAsked ? "Clearing the SOS…" : "Confirmed OK") { isConfirming = true }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(isAsked)
            .confirmationDialog(
                "Is \(sos.callsign) OK?", isPresented: $isConfirming, titleVisibility: .visible
            ) {
                Button("Clear SOS", role: .destructive) {
                    isAsked = true
                    model.clearSOS(sos.id)
                }
            } message: {
                Text("This clears the SOS for everyone and tells the group that you confirmed it.")
            }
    }
}

/// Height and slope of a tapped point
private struct PointDetails: View {
    let point: CLLocationCoordinate2D
    let distance: String?

    @State private var terrain: Result<Terrain, Error>?
    @State private var forecastPoint: ForecastPoint?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            details
            if case .success(let terrain)? = terrain {
                Button("Forecast here") {
                    forecastPoint = ForecastPoint(
                        latitude: point.latitude, longitude: point.longitude, height: terrain.height
                    )
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .sheet(item: $forecastPoint) { ForecastSheet(point: $0) }
        .task(id: "\(point.latitude),\(point.longitude)") {
            terrain = nil
            do {
                terrain = .success(try await TerrainService.lookUp(point))
            } catch is CancellationError {
                // Another point was tapped
            } catch {
                terrain = .failure(error)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch terrain {
            case nil:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Looking up the height…")
                }
            case .success(let terrain)?:
                Text("\(Int(terrain.height.rounded()).formatted()) m high").font(.headline)
                slope(terrain)
                if let distance { Text(distance).foregroundStyle(.secondary) }
                Text("Averaged over 25 m, so short steep steps can be missed. This is not a sign that a slope is safe.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .failure(let error)?:
                Text(error.localizedDescription)
                if let distance { Text(distance).foregroundStyle(.secondary) }
            }
        }
        .font(.subheadline)
        .padding(.top, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("point-details")
    }

    @ViewBuilder
    private func slope(_ terrain: Terrain) -> some View {
        HStack(spacing: 6) {
            if let band = terrain.band {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(UIColor(rgb: band.colour)))
                    .frame(width: 12, height: 12)
            }
            Text(terrain.isNearlyFlat
                ? "Nearly flat"
                : "\(Int(terrain.slope.rounded()))° slope, facing \(terrain.facing)")
        }
    }
}
