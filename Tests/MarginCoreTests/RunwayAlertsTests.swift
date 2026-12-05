import XCTest
@testable import MarginCore

final class RunwayAlertsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "RunwayAlertsTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = ""
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func snapshot(
        _ provider: ProviderID,
        used: Double,
        windowID: String? = nil,
        resetsIn hours: Double = 4
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            provider: provider,
            planLabel: nil,
            windows: [
                UsageWindow(
                    id: windowID ?? (provider == .claude ? "seven_day" : "primary"),
                    kind: .weekly,
                    label: "weekly",
                    usedPercent: used,
                    windowMinutes: 10080,
                    resetsAt: now.addingTimeInterval(hours * 3600)
                )
            ],
            provenance: .local,
            updatedAt: now
        )
    }

    private func forecast(
        projectedEndPercent: Double = 120,
        reliable: Bool = true
    ) -> WindowForecast {
        WindowForecast(
            burnRatePerHour: 5,
            timeToCap: 2 * 3600,
            projectedEndPercent: projectedEndPercent,
            probabilityOfCap: 0.8,
            sampleCount: 8,
            isReliable: reliable
        )
    }

    private func key(_ provider: ProviderID, _ windowID: String? = nil) -> String {
        WindowForecast.key(
            provider: provider,
            windowID: windowID ?? (provider == .claude ? "seven_day" : "primary")
        )
    }

    private func planner() -> RunwayAlertPlanner {
        RunwayAlertPlanner(defaults: defaults)
    }

    // MARK: - Thresholds

    func testNoAlertBelowEighty() {
        let alerts = planner().claimAlerts(
            snapshots: [snapshot(.claude, used: 79.9)],
            forecasts: [:],
            now: now
        )
        XCTAssertTrue(alerts.isEmpty)
    }

    func testEightyPercentAlertsOncePerResetPeriod() {
        let planner = planner()
        let first = planner.claimAlerts(snapshots: [snapshot(.claude, used: 81)], forecasts: [:], now: now)
        XCTAssertEqual(first.map(\.threshold), [.eightyPercent])

        let samePeriod = planner.claimAlerts(snapshots: [snapshot(.claude, used: 90)], forecasts: [:], now: now)
        XCTAssertTrue(samePeriod.isEmpty, "the 80% alert must not repeat within one reset period")
    }

    func testNinetyFiveAlertsAfterEighty() {
        let planner = planner()
        _ = planner.claimAlerts(snapshots: [snapshot(.claude, used: 81)], forecasts: [:], now: now)

        let alerts = planner.claimAlerts(snapshots: [snapshot(.claude, used: 96)], forecasts: [:], now: now)
        XCTAssertEqual(alerts.map(\.threshold), [.ninetyFivePercent])
        XCTAssertTrue(
            planner.claimAlerts(snapshots: [snapshot(.claude, used: 97)], forecasts: [:], now: now).isEmpty,
            "95% alerts once per reset period"
        )
    }

    func testFirstObservationAboveNinetyFiveSendsOnlyOneAlert() {
        let alerts = planner().claimAlerts(snapshots: [snapshot(.claude, used: 99)], forecasts: [:], now: now)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.threshold, .ninetyFivePercent)
    }

    func testResetRolloverAllowsAlertsAgain() {
        let planner = planner()
        XCTAssertEqual(
            planner.claimAlerts(snapshots: [snapshot(.claude, used: 81)], forecasts: [:], now: now).count,
            1
        )

        let nextPeriod = snapshot(.claude, used: 81, resetsIn: 12)
        XCTAssertEqual(
            planner.claimAlerts(snapshots: [nextPeriod], forecasts: [:], now: now).count,
            1,
            "a new reset period is a new alerting window"
        )
    }

    func testSmallResetTimestampJitterDoesNotRepeatAlert() {
        let planner = planner()
        XCTAssertEqual(
            planner.claimAlerts(snapshots: [snapshot(.claude, used: 81)], forecasts: [:], now: now).count,
            1
        )

        var jittered = snapshot(.claude, used: 81)
        jittered = ProviderSnapshot(
            provider: jittered.provider,
            planLabel: jittered.planLabel,
            windows: jittered.windows.map {
                UsageWindow(
                    id: $0.id,
                    kind: $0.kind,
                    label: $0.label,
                    usedPercent: $0.usedPercent,
                    windowMinutes: $0.windowMinutes,
                    resetsAt: $0.resetsAt?.addingTimeInterval(20)
                )
            },
            provenance: jittered.provenance,
            updatedAt: jittered.updatedAt
        )
        XCTAssertTrue(
            planner.claimAlerts(snapshots: [jittered], forecasts: [:], now: now).isEmpty,
            "a reset timestamp that jitters by seconds is still the same period"
        )
    }

    // MARK: - Forecast

    func testReliableForecastCapsAlert() {
        let alerts = planner().claimAlerts(
            snapshots: [snapshot(.claude, used: 40)],
            forecasts: [key(.claude): forecast()],
            now: now
        )
        XCTAssertEqual(alerts.map(\.threshold), [.forecastCap])
        XCTAssertTrue(alerts[0].body.contains("120%") || alerts[0].title.contains("caps"))
    }

    func testUnreliableForecastIsIgnored() {
        let alerts = planner().claimAlerts(
            snapshots: [snapshot(.claude, used: 40)],
            forecasts: [key(.claude): forecast(reliable: false)],
            now: now
        )
        XCTAssertTrue(alerts.isEmpty)
    }

    func testForecastDoesNotRepeatWithinResetPeriod() {
        let planner = planner()
        let forecasts = [key(.claude): forecast()]
        XCTAssertEqual(
            planner.claimAlerts(snapshots: [snapshot(.claude, used: 40)], forecasts: forecasts, now: now).count,
            1
        )
        XCTAssertTrue(
            planner.claimAlerts(snapshots: [snapshot(.claude, used: 44)], forecasts: forecasts, now: now).isEmpty
        )
    }

    func testForecastSupersedesRedundantEightyAlert() {
        let alerts = planner().claimAlerts(
            snapshots: [snapshot(.claude, used: 82)],
            forecasts: [key(.claude): forecast()],
            now: now
        )
        XCTAssertEqual(alerts.count, 1, "one notification per window per refresh")
        XCTAssertEqual(alerts.first?.threshold, .forecastCap)

        XCTAssertTrue(
            planner().claimAlerts(
                snapshots: [snapshot(.claude, used: 84)],
                forecasts: [key(.claude): forecast()],
                now: now
            ).isEmpty,
            "the superseded 80% alert must not follow on the next refresh"
        )
    }

    // MARK: - Scope and persistence

    func testEachProviderAlertsIndependently() {
        let alerts = planner().claimAlerts(
            snapshots: [snapshot(.claude, used: 81), snapshot(.codex, used: 20)],
            forecasts: [:],
            now: now
        )
        XCTAssertEqual(alerts.map(\.provider), [.claude])
    }

    func testOnlyTheBindingWindowAlerts() {
        let snapshot = ProviderSnapshot(
            provider: .claude,
            planLabel: nil,
            windows: [
                UsageWindow(id: "five_hour", kind: .session, label: "5-hour session", usedPercent: 10, windowMinutes: 300, resetsAt: now.addingTimeInterval(3600)),
                UsageWindow(id: "seven_day", kind: .weekly, label: "weekly", usedPercent: 85, windowMinutes: 10080, resetsAt: now.addingTimeInterval(4 * 3600))
            ],
            provenance: .local,
            updatedAt: now
        )
        let alerts = planner().claimAlerts(snapshots: [snapshot], forecasts: [:], now: now)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.windowID, "seven_day")
    }

    func testDeliveredAlertsPersistAcrossPlannerInstances() {
        let claude = snapshot(.claude, used: 81)
        XCTAssertEqual(planner().claimAlerts(snapshots: [claude], forecasts: [:], now: now).count, 1)
        XCTAssertTrue(
            planner().claimAlerts(snapshots: [claude], forecasts: [:], now: now).isEmpty,
            "dedupe state must survive a relaunch"
        )
    }

    // MARK: - Toggle

    func testAlertsDefaultOnAndToggleOffSuppressesWithoutConsuming() {
        let planner = planner()
        XCTAssertTrue(planner.isEnabled, "notifications are on by default")

        planner.isEnabled = false
        XCTAssertFalse(defaults.bool(forKey: RunwayAlertPlanner.enabledDefaultsKey))
        XCTAssertTrue(
            planner.claimAlerts(snapshots: [snapshot(.claude, used: 96)], forecasts: [:], now: now).isEmpty
        )

        planner.isEnabled = true
        let alerts = planner.claimAlerts(snapshots: [snapshot(.claude, used: 96)], forecasts: [:], now: now)
        XCTAssertEqual(alerts.map(\.threshold), [.ninetyFivePercent], "turning alerts back on must not lose the pending alert")
    }
}
