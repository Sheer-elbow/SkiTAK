import Foundation

/// Fetches something published online, and keeps the last copy for when there
/// is no signal.
struct Feed<Content> {
    let content: Content
    /// When it was fetched, if this is the kept copy
    let savedAt: Date?

    /// - Parameter name: what to keep the copy as, or nil not to keep one
    static func load(
        _ url: URL, keepAs name: String?, session: URLSession = .shared,
        folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
        parse: (Data) throws -> Content
    ) async throws -> Feed {
        let copy = name.map { folder.appendingPathComponent($0) }
        do {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let content = try parse(data)
            if let copy { try? data.write(to: copy, options: .atomic) }
            return Feed(content: content, savedAt: nil)
        } catch {
            guard let copy, let data = try? Data(contentsOf: copy), let content = try? parse(data),
                  let date = try? copy.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { throw error }
            return Feed(content: content, savedAt: date)
        }
    }
}
