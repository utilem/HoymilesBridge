import SolarStore
import SolarUI
import SwiftUI

struct ContentView: View {
    let store: SolarStoreService

    /// `yyyy-MM-dd` of today; refreshed when the app becomes active, e.g. on the next morning.
    @State private var today = DayRecord.dayKey(for: .now)
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            // A new identity per day, so the day's query starts fresh.
            TodayView(day: today, lastImport: store.lastImport)
                .id(today)
                .navigationTitle("Today")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { today = DayRecord.dayKey(for: .now) }
        }
        // Also at midnight while the app stays in the foreground.
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                today = DayRecord.dayKey(for: .now)
            }
        }
    }
}
