import Foundation

/// An invite to join a group, parsed from either form a guide can share:
///
///   https://<server>/join/<token>
///   skitak://join/<token>?server=<server>
///
/// Older servers send `skitak://join/<token>` without the server name. That
/// form only works on a phone that has already joined that server.
struct InviteLink: Equatable, Identifiable {
    let host: String
    let port: Int?
    let token: String

    var id: String { "\(hostAndPort)/\(token)" }
    var hostAndPort: String { port.map { "\(host):\($0)" } ?? host }

    var enrollmentURL: URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        components.path = "/api/skitak/enroll/\(token)"
        return components.url
    }

    enum ParseError: LocalizedError, Equatable {
        case notAnInvite
        case missingServer

        var errorDescription: String? {
            switch self {
            case .notAnInvite:
                return "That isn't a SkiTAK invite link. It should look like https://your-server/join/…"
            case .missingServer:
                return "This link doesn't say which server to join. Copy the full https:// invite link and paste it here."
            }
        }
    }

    static func parse(_ text: String, knownServer: String? = nil) -> Result<InviteLink, ParseError> {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .failure(.notAnInvite)
        }
        return parse(url, knownServer: knownServer)
    }

    static func parse(_ url: URL, knownServer: String? = nil) -> Result<InviteLink, ParseError> {
        let segments = url.pathComponents.filter { $0 != "/" }

        switch url.scheme?.lowercased() {
        case "skitak":
            // In skitak://join/<token>, "join" is the URL's host, not its path.
            guard url.host?.lowercased() == "join", segments.count == 1,
                  isValidToken(segments[0]) else { return .failure(.notAnInvite) }
            let named = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "server" }?.value
            guard let server = named ?? knownServer, !server.isEmpty else {
                return .failure(.missingServer)
            }
            guard let address = URLComponents(string: "https://\(server)"),
                  let host = address.host, !host.isEmpty,
                  address.path.isEmpty, address.user == nil,
                  address.query == nil, address.fragment == nil else {
                return .failure(.notAnInvite)
            }
            return .success(InviteLink(host: host, port: address.port, token: segments[0]))

        case "https":
            guard let host = url.host, !host.isEmpty, url.user == nil,
                  segments.count == 2, segments[0] == "join",
                  isValidToken(segments[1]) else { return .failure(.notAnInvite) }
            return .success(InviteLink(host: host, port: url.port, token: segments[1]))

        default:
            return .failure(.notAnInvite)
        }
    }

    /// Tokens are URL-safe base64 (see `valid_token` in server/skitak/common.py).
    private static func isValidToken(_ token: String) -> Bool {
        token.range(of: "^[A-Za-z0-9_-]{16,128}$", options: .regularExpression) != nil
    }
}
