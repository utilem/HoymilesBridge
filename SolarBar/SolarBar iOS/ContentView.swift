import SolarStore
import SolarUI
import SwiftUI

struct ContentView: View {
    let store: SolarStoreService
    let liveClient: LiveClient

    /// `yyyy-MM-dd` of today; refreshed when the app becomes active, e.g. on the next morning.
    @State private var today = DayRecord.dayKey(for: .now)
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            Tab("Today", systemImage: "sun.max") {
                NavigationStack {
                    TodayView(day: today, lastImport: store.lastImport, liveClient: liveClient)
                        .navigationTitle("Today")
                }
            }
            Tab("History", systemImage: "chart.bar") {
                NavigationStack {
                    HistoryView(live: liveClient.isConnected ? liveClient.snapshot : nil)
                        .navigationTitle("History")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { today = DayRecord.dayKey(for: .now) }
        }
    }
}
