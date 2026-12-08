import SolarUI
import SwiftUI
import SwiftData

@main struct SolarBarApp: App {
    @State private var store = SolarStoreService()
    @State private var liveClient = LiveClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(store: store, liveClient: liveClient)
                .preferredColorScheme(.dark)
        }
        .modelContainer(store.modelContainer)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                store.deduplicate()
                liveClient.start()
            } else {
                liveClient.stop()
            }
        }
    }
}
