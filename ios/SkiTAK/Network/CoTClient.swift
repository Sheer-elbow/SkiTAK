import Combine
import CoreLocation
import Foundation
import Network

struct ServerConfiguration: Codable, Equatable {
    var host: String
    var port: UInt16
    var callsign: String
    var teamColor: String
    var teamName: String

    private static let key = "skitak.server_configuration"

    static func load(from defaults: UserDefaults) -> ServerConfiguration? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

/// Maintains the TLS connection to the SkiTAK server's CoT port.
///
/// Everything to send goes through `EventQueue` first, so events survive
/// dead zones and restarts. All connection state lives on `queue`; the
/// published properties are updated on the main thread.
final class CoTClient: ObservableObject {

    enum ConnectionState: Equatable {
        case disconnected, connecting, connected, failed(String)
    }

    @Published private(set) var configuration: ServerConfiguration?
    @Published private(set) var connectionState: ConnectionState = .disconnected
    @Published private(set) var queuedEventCount = 0
    @Published private(set) var isSOSQueued = false
    /// An SOS, the cancelling of one, or something shared is waiting to go
    @Published private(set) var isUrgentQueued = false

    /// Each CoT event the server sends, on the main thread
    let incomingCoT = PassthroughSubject<String, Never>()

    private let defaults: UserDefaults
    private let events: EventQueue
    private let queue = DispatchQueue(label: "io.skitak.cot", qos: .utility)

    // Used only on `queue`
    private var target: ServerConfiguration?
    private var connection: NWConnection?
    private var wantsConnection = false
    private var isReady = false          // the server has kept the connection open
    private var isIdentified = false     // our first event has gone out
    private var isSending = false
    private var unconfirmedSOS: UUID?    // sent on this connection, not yet confirmed
    private var connectedAt: Date?
    private var shortConnections = 0
    private var attempts = 0
    private var retry: DispatchWorkItem?
    private var receiveBuffer = Data()
    private var lastLocation: CLLocation?

    /// A rejected certificate looks like a connection that opens and then
    /// closes at once. Wait this long before trusting it with queued events.
    private let settleTime: TimeInterval = 1
    private let shortConnection: TimeInterval = 10
    private let positionInterval: TimeInterval = 0.1
    /// How long the server has to confirm an SOS before it is sent again
    private let confirmationTime: TimeInterval = 15

    init(defaults: UserDefaults = .standard, events: EventQueue = EventQueue()) {
        self.defaults = defaults
        self.events = events
        configuration = ServerConfiguration.load(from: defaults)
        target = configuration
        queuedEventCount = events.count
        isSOSQueued = events.hasSOS
        isUrgentQueued = events.hasUrgent
    }

    // MARK: - Connection lifecycle

    /// Use a newly joined server. Events queued for a previous identity are
    /// dropped, because they carry the old name and may be for another server.
    func configure(_ new: ServerConfiguration) {
        if new != configuration { events.removeAll() }
        new.save(to: defaults)
        configuration = new
        publishQueue()
        queue.async {
            self.target = new
            self.lastLocation = nil
            self.shortConnections = 0
            self.close()
            if self.wantsConnection { self.open() }
        }
    }

    /// Connect, and keep reconnecting until `disconnect`. Safe to call often.
    func connect() {
        queue.async {
            self.wantsConnection = true
            self.reconnectNowIfNeeded()
        }
    }

    func disconnect() {
        queue.async {
            self.wantsConnection = false
            self.retry?.cancel()
            self.lastLocation = nil
            self.close()
            self.publish(.disconnected)
        }
    }

    // MARK: - Sending

    func sendPosition(_ location: CLLocation) {
        guard let configuration else { return }
        events.enqueue(xml: CoTBuilder.positionEvent(
            location: location,
            callsign: configuration.callsign,
            teamColor: configuration.teamColor
        ))
        publishQueue()
        queue.async {
            self.lastLocation = location
            self.sendNext()
        }
    }

    /// SOS must never be lost: it is queued until the server confirms it, jumps
    /// ahead of positions, and triggers an immediate connection attempt.
    func sendEmergency(location: CLLocation) {
        guard let configuration else { return }
        sendUrgently(CoTBuilder.emergencyEvent(location: location, callsign: configuration.callsign), kind: .sos)
    }

    /// Withdraws an SOS that hasn't gone yet, and tells the server in case it
    /// has. Needs no position, so it works straight after a restart.
    func cancelEmergency(location: CLLocation?) {
        guard let configuration else { return }
        sendUrgently(CoTBuilder.emergencyCancelEvent(location: location, callsign: configuration.callsign), kind: .sosCancel)
    }

    /// Stops sending an SOS that the server had after all, and that was cleared
    /// at this time. False if there is none, or only a newer one.
    func dropSOS(clearedAt time: Date) -> Bool {
        guard let sos = events.sos, let sent = CoTEvent.parse(sos.xml)?.time, sent < time else { return false }
        events.remove(sos.id)
        publishQueue()
        return true
    }

    /// A message, a shared point or a route, or the removal of one
    func share(_ xml: String) {
        sendUrgently(xml, kind: .shared)
    }

    /// Ask for the teams and anything missed. Also happens on connecting.
    /// Or only for some points' pictures.
    func catchUp(pictures: [String] = []) {
        ask(CoTBuilder.catchUpEvent(pictures: pictures))
    }

    /// For a question that is worth asking only while connected
    func ask(_ xml: String) {
        queue.async {
            if self.isReady, self.isIdentified { self.transmit(xml) }
        }
    }

    private func sendUrgently(_ xml: String, kind: EventQueue.Kind) {
        events.enqueue(xml: xml, kind: kind)
        publishQueue()
        queue.async {
            self.wantsConnection = true
            self.reconnectNowIfNeeded()
            self.sendNext()
        }
    }

    // MARK: - On `queue`

    private func reconnectNowIfNeeded() {
        guard connection == nil || retry != nil else { return }
        attempts = 0
        open()
    }

    private func open() {
        guard let target, let port = NWEndpoint.Port(rawValue: target.port) else { return }
        close()
        publish(.connecting)

        let connection = NWConnection(
            host: NWEndpoint.Host(target.host), port: port, using: Self.tlsParameters()
        )
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            // Ignore news from a connection that has since been replaced
            guard let self, let connection, connection === self.connection else { return }
            self.handle(state, of: connection)
        }
        connection.start(queue: queue)
    }

    private func close() {
        retry?.cancel()
        retry = nil
        connection?.cancel()
        connection = nil
        connectedAt = nil
        isReady = false
        isIdentified = false
        isSending = false
        unconfirmedSOS = nil
        receiveBuffer = Data()
    }

    private func handle(_ state: NWConnection.State, of connection: NWConnection) {
        switch state {
        case .ready:
            connectedAt = Date()
            receive(on: connection)
            queue.asyncAfter(deadline: .now() + settleTime) { [weak self, weak connection] in
                guard let self, let connection, connection === self.connection else { return }
                self.becomeReady()
            }
        case .waiting(let error), .failed(let error):
            // `.waiting` only retries by itself when the network changes, so
            // a server that was briefly down needs our own retry as well.
            connectionLost(error.localizedDescription)
        default:
            break
        }
    }

    private func becomeReady() {
        isReady = true
        publish(.connected)
        // Appear on the map straight away, even when standing still. Queued
        // positions do this by themselves: the newest goes first.
        if events.next() == nil, let lastLocation, let target {
            transmit(CoTBuilder.positionEvent(
                location: lastLocation, callsign: target.callsign, teamColor: target.teamColor
            ))
            isIdentified = true
            transmit(CoTBuilder.catchUpEvent())
        }
        sendNext()
    }

    private func connectionLost(_ reason: String?) {
        if let connectedAt {
            if Date().timeIntervalSince(connectedAt) < shortConnection {
                shortConnections += 1
            } else {
                shortConnections = 0
                attempts = 0
            }
        }
        close()
        if shortConnections >= 3 {
            publish(.failed("The server isn't accepting this phone. The session may have ended, so ask your guide for a new invite."))
        } else if let reason {
            publish(.failed(reason))
        } else {
            publish(.disconnected)
        }

        guard wantsConnection else { return }
        // 2 s, 4 s, 8 s … capped at 60 s
        let delay = min(60, pow(2, Double(min(attempts, 5) + 1)))
        attempts += 1
        let work = DispatchWorkItem { [weak self] in self?.open() }
        retry = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Send queued events one at a time, removing each once it has gone. There
    /// is a pause after each position, so that hours of them don't hold up an
    /// SOS, here or at the server.
    private func sendNext() {
        guard isReady, !isSending, let target, let event = events.next(except: unconfirmedSOS) else { return }
        let isSOS = event.kind == .sos
        let isFirst = !isIdentified
        if !isIdentified {
            if event.isUrgent {
                transmit(CoTBuilder.helloWithoutFix(
                    callsign: target.callsign, teamColor: target.teamColor
                ))
            }
            isIdentified = true
        }
        isSending = true
        if isSOS { awaitConfirmation(of: event.id) }
        transmit(event.xml) { [weak self] in
            guard let self else { return }
            if !isSOS { self.events.remove(event.id) }
            self.publishQueue()
            let connection = self.connection
            self.queue.asyncAfter(deadline: .now() + (event.isUrgent ? 0 : self.positionInterval)) {
                guard connection === self.connection else { return }
                self.isSending = false
                self.sendNext()
            }
        }
        // The answer lists the SOSs that the server has, which confirms ours
        if isFirst || isSOS { transmit(CoTBuilder.catchUpEvent()) }
    }

    /// A connection can look alive while nothing gets through. Then start
    /// another, which sends the SOS again.
    private func awaitConfirmation(of sos: UUID) {
        unconfirmedSOS = sos
        queue.asyncAfter(deadline: .now() + confirmationTime) { [weak self, weak connection] in
            guard let self, let connection, connection === self.connection,
                  self.unconfirmedSOS == sos, self.events.hasSOS else { return }
            self.connectionLost("The server hasn't confirmed your SOS")
        }
    }

    private func confirmSOS(from xml: String) {
        guard let sos = unconfirmedSOS,
              CoTEvent.parse(xml)?.openSOS?[CoTBuilder.deviceUID] != nil else { return }
        unconfirmedSOS = nil
        events.remove(sos)
        publishQueue()
    }

    /// `onSuccess` is skipped on error; the lost connection is then handled
    /// by the receive loop, and the event is still queued.
    private func transmit(_ xml: String, onSuccess: (() -> Void)? = nil) {
        guard let connection else { return }
        connection.send(content: Data(xml.utf8), completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection, connection === self.connection else { return }
            if let error {
                self.connectionLost(error.localizedDescription)
            } else {
                onSuccess?()
            }
        })
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, connection === self.connection else { return }
            if let data {
                self.receiveBuffer.append(data)
                self.deliverCompleteEvents()
            }
            // An event is a few kB. One that never ends would fill the memory.
            if error != nil || isComplete || self.receiveBuffer.count > 1_000_000 {
                self.connectionLost(error?.localizedDescription)
            } else {
                self.receive(on: connection)
            }
        }
    }

    private func deliverCompleteEvents() {
        let marker = Data("</event>".utf8)
        while let end = receiveBuffer.range(of: marker)?.upperBound {
            if let xml = String(data: receiveBuffer[..<end], encoding: .utf8) {
                confirmSOS(from: xml)
                DispatchQueue.main.async { self.incomingCoT.send(xml) }
            }
            receiveBuffer = Data(receiveBuffer[end...])
        }
    }

    // MARK: - TLS (each side proves itself with a certificate from the server's CA)

    private static func tlsParameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()

        if let identity = CertificateManager.shared.loadIdentity(),
           let tlsIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, tlsIdentity)
        }

        // Trust only the CA that came with the invite. Without it, trust nothing.
        let caCert = CertificateManager.shared.loadCACert()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            guard let caCert else { return complete(false) }
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            SecTrustSetAnchorCertificates(secTrust, [caCert] as CFArray)
            SecTrustSetAnchorCertificatesOnly(secTrust, true)
            complete(SecTrustEvaluateWithError(secTrust, nil))
        }, .global())

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 15
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 60
        return NWParameters(tls: tls, tcp: tcp)
    }

    // MARK: - Publishing

    private func publish(_ state: ConnectionState) {
        DispatchQueue.main.async { self.connectionState = state }
    }

    private func publishQueue() {
        let count = events.count
        let sos = events.hasSOS
        let urgent = events.hasUrgent
        DispatchQueue.main.async {
            self.queuedEventCount = count
            self.isSOSQueued = sos
            self.isUrgentQueued = urgent
        }
    }
}
