import SolarUI
import SwiftData
import SwiftUI

@main struct SolarBarWatchApp: App {
    @State private var store = SolarStoreService()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
        }
        .modelContainer(store.modelContainer)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.deduplicate() }
        }
    }
}
