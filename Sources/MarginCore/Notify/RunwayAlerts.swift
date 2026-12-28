import Foundation

/// One low-runway notification, produced by pure decision logic so the app
/// layer only has to ask for authorization and post it.
public struct RunwayAlert: Sendable, Equatable, Identifiable {
    public enum Threshold: String, Sendable, CaseIterable {
        case eightyPercent = "usage-80"
        case ninetyFivePercent = "usage-95"
        case forecastCap = "forecast-cap"
    }

    public let provider: ProviderID
    public let windowID: String
    public let windowLabel: String
    public let usedPercent: Double
    public let resetsAt: Date?
    public let threshold: Threshold
    public let title: String
    public let body: String

    /// Stable identity for dedupe and for replacing an already-delivered
    /// notification. Reset timestamps are rounded to the nearest minute because a
    /// provider can hand back the same period with a few seconds of jitter.
    public var id: String {
        let period = resetsAt.map { String(Int(($0.timeIntervalSince1970 / 60).rounded())) } ?? "none"
        return "\(provider.rawValue)|\(windowID)|\(period)|\(threshold.rawValue)"
    }
}

/// Decides which low-runway alerts to post, and remembers what has already
/// been delivered per provider + window + reset period + threshold.
///
/// The hard work — thresholds, reset rollover, dedupe across refreshes, and
/// the enable/disable toggle — is deterministic and injectable (`UserDefaults`
/// and `now`), so it is tested without notifications or a real clock.
public final class RunwayAlertPlanner {
    public static let enabledDefaultsKey = "ai.margin.notify.runway"
    static let deliveredDefaultsKey = "ai.margin.notify.delivered"

    /// Delivered keys older than this are forgotten. Longer than any usage
    /// window Margin tracks (monthly), so a rollover can never reuse a key.
    private static let retention: TimeInterval = 60 * 24 * 3600

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Notifications are on unless the user turns them off.
    public var isEnabled: Bool {
        get { (defaults.object(forKey: Self.enabledDefaultsKey) as? Bool) ?? true }
        set { defaults.set(newValue, forKey: Self.enabledDefaultsKey) }
    }

    /// Claims and returns at most one alert per provider: the most urgent
    /// signal that has not already fired for the current reset period.
    ///
    /// All applicable thresholds are marked delivered, so an 80% alert does
    /// not follow a 95% or forecast-cap alert for the same period.
    public func claimAlerts(
        snapshots: [ProviderSnapshot],
        forecasts: [String: WindowForecast],
        now: Date = Date()
    ) -> [RunwayAlert] {
        guard isEnabled else { return [] }

        var delivered = deliveredStamps(now: now)
        var results: [RunwayAlert] = []

        for snapshot in snapshots {
            guard let window = snapshot.bindingWindow(at: now) else { continue }
            let key = WindowForecast.key(provider: snapshot.provider, windowID: window.id)
            let applicable = candidates(
                snapshot: snapshot,
                window: window,
                forecast: forecasts[key],
                now: now
            )
            let fresh = applicable.filter { delivered[$0.id] == nil }
            guard let chosen = fresh.first else { continue }

            for alert in fresh {
                delivered[alert.id] = now.timeIntervalSince1970
            }
            results.append(chosen)
        }

        defaults.set(delivered, forKey: Self.deliveredDefaultsKey)
        return results
    }

    // MARK: - Policy

    /// Ordered most urgent first. The first unclaimed candidate is the one
    /// worth interrupting the user for; the rest are suppressed for the period.
    private func candidates(
        snapshot: ProviderSnapshot,
        window: UsageWindow,
        forecast: WindowForecast?,
        now: Date
    ) -> [RunwayAlert] {
        var thresholds: [RunwayAlert.Threshold] = []
        if window.usedPercent >= 95 {
            thresholds.append(.ninetyFivePercent)
        }
        if let forecast, forecast.isReliable, forecast.willCapBeforeReset {
            thresholds.append(.forecastCap)
        }
        if window.usedPercent >= 80, window.usedPercent < 95 {
            thresholds.append(.eightyPercent)
        }

        return thresholds.map { threshold in
            RunwayAlert(
                provider: snapshot.provider,
                windowID: window.id,
                windowLabel: window.label,
                usedPercent: window.usedPercent,
                resetsAt: window.resetsAt,
                threshold: threshold,
                title: title(threshold, snapshot: snapshot, window: window),
                body: body(threshold, snapshot: snapshot, window: window, forecast: forecast, now: now)
            )
        }
    }

    private func title(
        _ threshold: RunwayAlert.Threshold,
        snapshot: ProviderSnapshot,
        window: UsageWindow
    ) -> String {
        let name = "\(snapshot.provider.displayName) \(window.label)"
        switch threshold {
        case .eightyPercent:
            return "\(name) at \(UsageFormat.percent(window.usedPercent))"
        case .ninetyFivePercent:
            return "\(name) nearly capped"
        case .forecastCap:
            return "\(snapshot.provider.displayName) may cap before reset"
        }
    }

    private func body(
        _ threshold: RunwayAlert.Threshold,
        snapshot: ProviderSnapshot,
        window: UsageWindow,
        forecast: WindowForecast?,
        now: Date
    ) -> String {
        let reset = window.resetsAt.map {
            " Resets in \(UsageFormat.countdown(until: $0, now: now))."
        } ?? ""

        switch threshold {
        case .eightyPercent:
            return "You've used \(UsageFormat.percent(window.usedPercent)) of this \(window.label) window.\(reset)"
        case .ninetyFivePercent:
            return "\(UsageFormat.percent(window.usedPercent)) used — almost out for this period.\(reset)"
        case .forecastCap:
            let projected = forecast.map { UsageFormat.percent($0.projectedEndPercent) } ?? "100%"
            return "\(window.label.capitalized) is on pace to reach \(projected) before reset.\(reset)"
        }
    }

    // MARK: - Persistence

    private func deliveredStamps(now: Date) -> [String: TimeInterval] {
        guard let raw = defaults.dictionary(forKey: Self.deliveredDefaultsKey) else { return [:] }
        let cutoff = now.timeIntervalSince1970 - Self.retention
        var stamps: [String: TimeInterval] = [:]
        for (key, value) in raw {
            guard let stamp = (value as? NSNumber)?.doubleValue, stamp >= cutoff else { continue }
            stamps[key] = stamp
        }
        return stamps
    }
}
