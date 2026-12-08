import SolarUI
import SwiftData
import SwiftUI

extension HistoryView {
    static let windowID = "history"
}

@main struct MyApp: App {
    @State private var service = BridgeService()

    var body: some Scene {
        MenuBarExtra {
            ContentView(service: service)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: service.dtuStatus == .online ? "sun.max.fill" : "sun.max")
                if service.dtuStatus == .online, let power = service.power {
                    Text(power.formatted(.number.precision(.fractionLength(0))) + " W")
                }
            }
        }
        .menuBarExtraStyle(.window)
        .modelContainer(service.modelContainer)

        Window("History", id: HistoryView.windowID) {
            HistoryView()
        }
        .modelContainer(service.modelContainer)
        .defaultSize(width: 640, height: 600)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView(service: service)
        }
    }
}
