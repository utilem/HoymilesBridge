import CoreLocation
import Foundation
import OSLog
import SwiftUI
import WeatherKit

/// Coordinates of the solar plant. Entered in SolarBar's settings on the Mac and shared
/// with the iPhone via iCloud key-value storage.
public struct PlantLocation: Equatable, Sendable {
    public static let latitudeKey = "plantLatitude"
    public static let longitudeKey = "plantLongitude"

    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    /// Local defaults win, so the Mac keeps working without iCloud key-value storage.
    public static var stored: PlantLocation? {
        let defaults = UserDefaults.standard
        if let latitude = defaults.object(forKey: latitudeKey) as? Double,
           let longitude = defaults.object(forKey: longitudeKey) as? Double {
            return PlantLocation(latitude: latitude, longitude: longitude)
        }
        let cloud = NSUbiquitousKeyValueStore.default
        if let latitude = cloud.object(forKey: latitudeKey) as? Double,
           let longitude = cloud.object(forKey: longitudeKey) as? Double {
            return PlantLocation(latitude: latitude, longitude: longitude)
        }
        return nil
    }

    /// Saves the location locally and in iCloud; `nil` removes it.
    public static func store(_ location: PlantLocation?) {
        let defaults = UserDefaults.standard
        let cloud = NSUbiquitousKeyValueStore.default
        if let location {
            defaults.set(location.latitude, forKey: latitudeKey)
            defaults.set(location.longitude, forKey: longitudeKey)
            cloud.set(location.latitude, forKey: latitudeKey)
            cloud.set(location.longitude, forKey: longitudeKey)
        } else {
            for key in [latitudeKey, longitudeKey] {
                defaults.removeObject(forKey: key)
                cloud.removeObject(forKey: key)
            }
        }
        cloud.synchronize()
    }
}

/// Weather for one hour of the day, reduced to what the power curve shows.
public struct ForecastHour: Identifiable, Sendable {
    public let date: Date
    public let symbolName: String
    /// 0 (clear) … 1 (overcast).
    public let cloudCover: Double
    public let isDaylight: Bool

    public var id: Date { date }

    public init(date: Date, symbolName: String, cloudCover: Double, isDaylight: Bool) {
        self.date = date
        self.symbolName = symbolName
        self.cloudCover = cloudCover
        self.isDaylight = isDaylight
    }
}

/// Today's hourly forecast from Apple Weather for the stored `PlantLocation`.
/// Requires the WeatherKit capability; without it, `refresh()` only logs the error.
@MainActor @Observable
public final class WeatherForecastService {
    /// All hours of today, including past ones.
    public private(set) var hours: [ForecastHour] = []
    public private(set) var attribution: WeatherAttribution?

    @ObservationIgnored private var lastFetch: (date: Date, location: PlantLocation)?
    private static let maxAge: TimeInterval = 30 * 60
    private static let logger = Logger(subsystem: "local.hoymiles-bridge", category: "weather")

    public init() {
        NSUbiquitousKeyValueStore.default.synchronize()
    }

    /// Fetches at most every 30 minutes, and again after midnight or a location change.
    public func refresh() async {
        guard let location = PlantLocation.stored, location.isValid else {
            hours = []
            lastFetch = nil
            return
        }
        if let lastFetch, lastFetch.location == location,
           Calendar.current.isDateInToday(lastFetch.date),
           lastFetch.date.timeIntervalSinceNow > -Self.maxAge {
            return
        }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: .now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        let service = WeatherService.shared
        do {
            let forecast = try await service.weather(
                for: CLLocation(latitude: location.latitude, longitude: location.longitude),
                including: .hourly(startDate: start, endDate: end)
            )
            hours = forecast.map {
                ForecastHour(date: $0.date, symbolName: $0.symbolName, cloudCover: $0.cloudCover, isDaylight: $0.isDaylight)
            }
            if attribution == nil {
                attribution = try await service.attribution
            }
            lastFetch = (.now, location)
        } catch {
            Self.logger.error("Weather forecast failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Apple Weather mark and legal link, required wherever WeatherKit data is shown.
public struct WeatherAttributionView: View {
    let service: WeatherForecastService
    @Environment(\.colorScheme) private var colorScheme

    public init(service: WeatherForecastService) {
        self.service = service
    }

    public var body: some View {
        if let attribution = service.attribution {
            Link(destination: attribution.legalPageURL) {
                AsyncImage(url: colorScheme == .dark ? attribution.combinedMarkDarkURL : attribution.combinedMarkLightURL) { image in
                    image
                        .resizable()
                        .scaledToFit()
                } placeholder: {
                    Text(verbatim: attribution.serviceName)
                }
                .frame(height: 10)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}
