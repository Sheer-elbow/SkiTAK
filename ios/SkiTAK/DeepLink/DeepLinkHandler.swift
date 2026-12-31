import Foundation

/// Joins a group from an invite link.
///
/// Flow:
///   1. The guide shares an invite link (see `InviteLink` for the formats)
///   2. The link opens the app, or is pasted into the welcome screen
///   3. The person confirms which server they are joining
///   4. The app fetches a personal certificate from /api/skitak/enroll/<token>
///   5. The certificate goes in the Keychain and the connection starts
///
/// Step 3 matters: anyone can write a link that opens this app, and joining
/// shares the phone's location with whichever server the link names.
final class DeepLinkHandler: ObservableObject {

    @Published var pendingInvite: InviteLink?
    @Published private(set) var isEnrolling = false
    @Published var enrollmentError: String?

    private let session: URLSession

    /// Ephemeral, so that the reply, which holds the phone's private key, is
    /// never cached on disk
    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    func handle(_ url: URL, knownServer: String?) {
        receive(InviteLink.parse(url, knownServer: knownServer))
    }

    func handle(pastedText: String, knownServer: String?) {
        receive(InviteLink.parse(pastedText, knownServer: knownServer))
    }

    private func receive(_ result: Result<InviteLink, InviteLink.ParseError>) {
        switch result {
        case .success(let invite):
            enrollmentError = nil
            pendingInvite = invite
        case .failure(let error):
            enrollmentError = error.localizedDescription
        }
    }

    @MainActor
    func accept(_ invite: InviteLink, cotClient: CoTClient) async -> Bool {
        pendingInvite = nil
        isEnrolling = true
        enrollmentError = nil
        defer { isEnrolling = false }

        do {
            let payload = try await fetchPayload(for: invite)
            try Self.install(payload, invitedBy: invite.host, cotClient: cotClient)
            return true
        } catch {
            enrollmentError = error.localizedDescription
            return false
        }
    }

    /// Store the certificates and point the CoT client at the server.
    static func install(
        _ payload: EnrollmentPayload,
        invitedBy inviteHost: String,
        cotClient: CoTClient
    ) throws {
        guard let caCert = Data(base64Encoded: payload.caCertBase64),
              let clientP12 = Data(base64Encoded: payload.clientP12Base64) else {
            throw EnrollError.badResponse
        }
        try CertificateManager.shared.importCACert(data: caCert)
        try CertificateManager.shared.importP12(data: clientP12, passphrase: payload.p12Passphrase)

        cotClient.configure(ServerConfiguration(
            // Prefer the server's own address: it may differ from the one the
            // invite was opened on, e.g. behind a proxy.
            host: payload.serverAddress ?? inviteHost,
            port: payload.serverPort.flatMap(UInt16.init(exactly:)) ?? 8089,
            callsign: payload.callsign,
            // TAK clients and the server expect one of TAK's colour names
            // here, not the group's own name.
            teamColor: payload.teamColor ?? "Cyan",
            teamName: payload.teamName
        ))
    }

    private func fetchPayload(for invite: InviteLink) async throws -> EnrollmentPayload {
        guard let url = invite.enrollmentURL else { throw EnrollError.badResponse }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw EnrollError.unreachable(host: invite.host)
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            guard let payload = try? JSONDecoder().decode(EnrollmentPayload.self, from: data) else {
                throw EnrollError.badResponse
            }
            return payload
        case 410:
            throw EnrollError.inviteUsed
        default:
            throw EnrollError.badResponse
        }
    }
}

struct EnrollmentPayload: Decodable {
    let callsign: String
    let teamName: String
    let teamColor: String?
    let caCertBase64: String
    let clientP12Base64: String
    let p12Passphrase: String
    let serverAddress: String?
    let serverPort: Int?
}

enum EnrollError: LocalizedError {
    case unreachable(host: String)
    case inviteUsed
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unreachable(let host):
            return "Could not reach \(host). Check your signal and try the link again."
        case .inviteUsed:
            return "This invite has expired or has already been used. Ask your guide for a new one."
        case .badResponse:
            return "The server's reply couldn't be used. Ask your guide for a new invite."
        }
    }
}
