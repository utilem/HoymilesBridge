/// Decides how often to poll the DTU and when to treat it as offline.
///
/// The DTU of an HMS-W-2T is powered by the panels, so it disappears every night. A single
/// failed request is not enough to report 0 W (WiFi hiccups happen); only after
/// `failuresUntilOffline` failures in a row the inverter counts as offline and polling slows down.
public struct PollingSchedule: Sendable, Equatable {
    public var interval: Duration
    public var offlineInterval: Duration
    public var failuresUntilOffline: Int
    public private(set) var consecutiveFailures = 0

    public init(
        interval: Duration = .seconds(35),
        offlineInterval: Duration = .seconds(300),
        failuresUntilOffline: Int = 3
    ) {
        self.interval = interval
        self.offlineInterval = offlineInterval
        self.failuresUntilOffline = max(failuresUntilOffline, 1)
    }

    public var isOffline: Bool { consecutiveFailures >= failuresUntilOffline }

    /// Delay until the next request.
    public var nextDelay: Duration { isOffline ? offlineInterval : interval }

    public mutating func recordSuccess() {
        consecutiveFailures = 0
    }

    /// Returns `true` exactly once, when this failure makes the inverter count as offline.
    @discardableResult
    public mutating func recordFailure() -> Bool {
        consecutiveFailures += 1
        return consecutiveFailures == failuresUntilOffline
    }
}
