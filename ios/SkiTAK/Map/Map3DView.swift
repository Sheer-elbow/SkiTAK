import CoreLocation
import OSLog
import SQLite3
import SwiftUI
import WebKit

/// What happened, never where
private let logger = Logger(subsystem: "io.skitak.app", category: "3D")

/// The same map on raised ground. MapLibre can't do this on iPhones yet, so this
/// shows its web version, from files in the app (Resources/map3d). Once an iPhone
/// release has 3D ground, GroupMapView can do it, and this file and that folder can go.
///
/// The page is given map layers, pictures of markers, positions and routes' lines, and
/// nothing else: no names as text, messages, certificates or server address.
struct Map3DView: UIViewRepresentable {
    let map: GroupMapView
    /// 3D stopped or wouldn't start: go back to the flat map
    let onFailure: () -> Void

    static let page = URL(string: "\(Map3DFiles.scheme)://app/index.html")!

    func makeUIView(context: Context) -> WKWebView {
        let settings = WKWebViewConfiguration()
        settings.applicationNameForUserAgent = "SkiTAK"  // OpenStreetMap asks apps to say who they are
        settings.setURLSchemeHandler(Map3DFiles(), forURLScheme: Map3DFiles.scheme)
        settings.userContentController.add(context.coordinator, name: "map")
        #if DEBUG
        // Shows in the log whether a tap that got no answer reached the page
        settings.userContentController.addUserScript(WKUserScript(
            source: "addEventListener('pointerdown', () => webkit.messageHandlers.map.postMessage({ kind: 'touched' }), true)",
            injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        #endif
        let web = WKWebView(frame: .zero, configuration: settings)
        logger.notice("opening")
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.accessibilityIdentifier = "map-3d"
        web.load(URLRequest(url: Self.page))
        context.coordinator.giveUpIfSlow()
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.view = self
        context.coordinator.update(web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.isFinished = true
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var view: Map3DView
        var isFinished = false
        private var isReady = false
        private var pictures: [String: (appearance: MarkerAppearance, url: String)] = [:]
        private var shownLines: [MapLine] = []

        init(_ view: Map3DView) { self.view = view }

        func giveUpIfSlow() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                if let self, !self.isReady { self.fail() }
            }
        }

        private func fail() {
            guard !isFinished else { return }
            isFinished = true
            logger.notice("stopped")
            view.onFailure()
        }

        // MARK: Telling the page

        /// Arguments are passed as values, never written into the script
        private func run(
            _ script: String, _ arguments: [String: Any], on web: WKWebView, then: @escaping () -> Void = {}
        ) {
            web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
                switch result {
                case .success: then()
                case .failure: self?.fail()
                }
            }
        }

        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            let map = view.map
            let style = MapLayers.style(base: map.base, overlays: map.overlays, bundledTiles: Map3DFiles.tiles)
            let center = map.camera.center ?? map.ownPosition ?? GroupMapView.startingPoint
            run("return await start(style, center, zoom)", [
                "style": style, "center": [center.longitude, center.latitude], "zoom": map.camera.zoom ?? 13,
            ], on: web) { [weak self] in
                self?.isReady = true
                logger.notice("ready")
                self?.update(web)
            }
        }

        func update(_ web: WKWebView) {
            guard isReady, !isFinished else { return }
            let map = view.map
            let wanted = map.markers()
            pictures = pictures.filter { wanted[$0.key] != nil }
            let markers = wanted.map { id, marker -> [String: Any] in
                let (coordinate, appearance) = marker
                return [
                    "id": id, "lat": coordinate.latitude, "lon": coordinate.longitude,
                    "label": appearance.label.isEmpty ? appearance.name : appearance.label, "picture": picture(of: appearance, for: id),
                    "opacity": appearance.isFaded ? "0.5" : "1",
                    // Someone in trouble must stand out even behind a mountain
                    "behindHill": appearance.isSOS ? "1" : appearance.isFaded ? "0.35" : "0.6",
                    "canTap": map.canTap(id),
                ]
            }
            run("show(visible, markers, lines); return true", [
                "visible": [MapLayers.inApp.id, map.base] + map.overlays, "markers": markers,
                "lines": map.lines == shownLines ? NSNull() : MapLine.features(map.lines) as Any,
            ], on: web)
            shownLines = map.lines
            if let move = map.cameraMove, move != map.camera.lastMove, !move.points.isEmpty {
                map.camera.lastMove = move
                run("go(points); return true", ["points": move.points.map { [$0.longitude, $0.latitude] }], on: web)
            }
        }

        /// The flat map's own marker, so that both look the same
        private func picture(of appearance: MarkerAppearance, for id: String) -> String {
            if let known = pictures[id], known.appearance == appearance { return known.url }
            let marker = MarkerView(reuseIdentifier: nil)
            marker.show(appearance)
            marker.layoutIfNeeded()
            let png = UIGraphicsImageRenderer(bounds: marker.bounds).pngData { marker.layer.render(in: $0.cgContext) }
            let url = "data:image/png;base64," + png.base64EncodedString()
            pictures[id] = (appearance, url)
            return url
        }

        // MARK: Hearing from the page

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
            logger.notice("told: \(kind, privacy: .public)")
            let map = view.map
            if kind == "marker", let id = body["id"] as? String { return map.tapped(marker: id) }
            guard let latitude = body["lat"] as? Double, let longitude = body["lon"] as? Double else { return }
            let place = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            guard CLLocationCoordinate2DIsValid(place) else { return }
            if kind == "point" {
                map.tapped(place, line: body["line"] as? String)
            } else if kind == "moved", let zoom = body["zoom"] as? Double {
                map.moved(to: place, zoom: zoom)
            }
        }

        // MARK: Staying on the page

        func webView(
            _ web: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if action.request.url == Map3DView.page { return decisionHandler(.allow) }
            decisionHandler(.cancel)
            openInSafari(action)
        }

        /// The map credits' links ask for a new window
        func webView(
            _ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
            for action: WKNavigationAction, windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            openInSafari(action)
            return nil
        }

        private func openInSafari(_ action: WKNavigationAction) {
            guard action.navigationType == .linkActivated, let url = action.request.url, url.scheme == "https"
            else { return }
            UIApplication.shared.open(url)
        }

        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail()
        }

        func webViewWebContentProcessDidTerminate(_ web: WKWebView) { fail() }
    }
}

/// Gives the page its files. It can reach these two folders and the Italian slope tiles, and no others.
final class Map3DFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "skitak-map"

    /// For layers that are a file in the app
    static func tiles(for file: String) -> String { "\(scheme)://app/bundled/\(file)/{z}/{x}/{y}" }

    private static let types = [
        "html": "text/html", "js": "text/javascript", "css": "text/css", "webp": "image/webp",
    ]

    func webView(_ web: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let found = Self.file(at: url.path)
        let reply = HTTPURLResponse(
            url: url, statusCode: found == nil ? 404 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": found?.type ?? "text/plain"]
        )!
        task.didReceive(reply)
        task.didReceive(found?.data ?? Data())
        task.didFinish()
    }

    func webView(_ web: WKWebView, stop task: WKURLSchemeTask) {}  // each is answered at once

    static func file(at path: String) -> (data: Data, type: String)? {
        let parts = path.split(separator: "/").map(String.init)
        if parts.count == 5, parts[0] == "bundled" {
            let numbers = parts[2...].compactMap { Int32($0) }
            guard let layer = [MapLayers.inApp, MapLayers.italianSlopes].first(where: { $0.bundledFile == parts[1] }),
                  numbers.count == 3 else { return nil }
            return tile(in: parts[1], zoom: numbers[0], x: numbers[1], y: numbers[2])
                .map { ($0, layer == MapLayers.inApp ? "image/webp" : "image/png") }
        }
        let folder = parts.first == "heights" ? [] : ["map3d"]
        guard let last = parts.last, !parts.contains(".."),
              let type = types[(last as NSString).pathExtension],
              let root = Bundle.main.resourceURL,
              let data = try? Data(contentsOf: (folder + parts).reduce(root) { $0.appendingPathComponent($1) })
        else { return nil }
        return (data, type)
    }

    private static func tile(in file: String, zoom: Int32, x: Int32, y: Int32) -> Data? {
        guard (0...22).contains(zoom), let path = Bundle.main.path(forResource: file, ofType: "mbtiles")
        else { return nil }
        var database: OpaquePointer?, query: OpaquePointer?
        defer {
            sqlite3_finalize(query)
            sqlite3_close(database)
        }
        let sql = "SELECT tile_data FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ?"
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(database, sql, -1, &query, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int(query, 1, zoom)
        sqlite3_bind_int(query, 2, x)
        sqlite3_bind_int(query, 3, (1 << zoom) - 1 &- y)  // rows count from the south
        guard sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0)))
    }
}
