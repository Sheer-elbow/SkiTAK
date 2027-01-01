import SwiftUI

@main
struct SkiTAKApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var deepLinkHandler = DeepLinkHandler()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.location)
                .environmentObject(model.cot)
                .environmentObject(model.group)
                .environmentObject(model.shared)
                .environmentObject(deepLinkHandler)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    deepLinkHandler.handle(url, knownServer: model.cot.configuration?.host)
                }
                .onAppear { model.resume() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.resume() }
                }
        }
    }
}
