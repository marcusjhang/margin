import XCTest
@testable import MarginCore

/// Old numbers must never be presented, or acted on, as if they were current.
final class StaleDataTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ id: String, used: Double, resetsIn hours: Double?) -> UsageWindow {
        UsageWindow(id: id, kind: .weekly, label: "weekly", usedPercent: used, windowMinutes: 10080,
                    resetsAt: hours.map { now.addingTimeInterval($0 * 3600) })
    }

    private func snapshot(_ provider: ProviderID, _ windows: [UsageWindow]) -> ProviderSnapshot {
        ProviderSnapshot(provider: provider, planLabel: nil, windows: windows, provenance: .local, updatedAt: now)
    }

    // MARK: Windows whose reset has passed

    func testWindowIsLapsedOnlyFromItsResetOn() {
        XCTAssertTrue(window("a", used: 97, resetsIn: -500).hasLapsed(at: now))
        XCTAssertTrue(window("a", used: 97, resetsIn: 0).hasLapsed(at: now))
        XCTAssertFalse(window("a", used: 97, resetsIn: 0.01).hasLapsed(at: now))
        XCTAssertFalse(window("a", used: 97, resetsIn: nil).hasLapsed(at: now), "no reset time: nothing says it is over")
    }

    func testBindingWindowSkipsLapsedOnes() {
        let mixed = snapshot(.codex, [window("old", used: 97, resetsIn: -1), window("current", used: 12, resetsIn: 5)])
        XCTAssertEqual(mixed.bindingWindow(at: now)?.id, "current")
        XCTAssertNil(snapshot(.codex, [window("old", used: 97, resetsIn: -1)]).bindingWindow(at: now))
    }

    func testLapsedWindowRaisesNoAlert() throws {
        let suite = "StaleDataTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let alerts = RunwayAlertPlanner(defaults: defaults)
            .claimAlerts(snapshots: [snapshot(.codex, [window("primary", used: 97, resetsIn: -500)])], forecasts: [:], now: now)
        XCTAssertEqual(alerts, [])
    }

    func testAdviceIgnoresLapsedWindows() throws {
        let codex = snapshot(.codex, [window("primary", used: 100, resetsIn: -500)])
        XCTAssertNil(RoutingAdvisor.advice(snapshots: [codex], forecasts: [:], now: now))

        let claude = snapshot(.claude, [window("seven_day", used: 40, resetsIn: 5)])
        let advice = try XCTUnwrap(RoutingAdvisor.advice(snapshots: [claude, codex], forecasts: [:], now: now))
        XCTAssertFalse(advice.headline.contains("Codex"), advice.headline)
    }

    @MainActor
    func testLapsedWindowIsNotRecordedAsCurrentUsage() async {
        struct Stub: UsageProvider {
            let id = ProviderID.codex
            let snapshot: ProviderSnapshot
            func load(forceLive: Bool) async -> ProviderSnapshot? { snapshot }
        }
        let current = Date()
        let old = UsageWindow(id: "old", kind: .weekly, label: "weekly", usedPercent: 97, windowMinutes: 10080,
                              resetsAt: current.addingTimeInterval(-3600))
        let fresh = UsageWindow(id: "fresh", kind: .weekly, label: "weekly", usedPercent: 12, windowMinutes: 10080,
                                resetsAt: current.addingTimeInterval(3600))
        UserDefaults.standard.set(true, forKey: UsageStore.backfillKey)
        let history = HistoryStore.inMemory()
        let store = UsageStore(providers: [Stub(snapshot: snapshot(.codex, [old, fresh]))], history: history)
        await store.refresh()
        XCTAssertTrue(history.samples(provider: .codex, windowID: "old", since: .distantPast).isEmpty)
        XCTAssertEqual(history.samples(provider: .codex, windowID: "fresh", since: .distantPast).count, 1)
    }

    // MARK: Live values that stopped updating

    func testLiveLabelExpires() {
        func usage(age: TimeInterval) -> LiveUsage {
            LiveUsage(windows: [], planLabel: nil, fetchedAt: now.addingTimeInterval(-age))
        }
        XCTAssertEqual(usage(age: 130).provenance(at: now), .live)
        XCTAssertEqual(usage(age: 3600).provenance(at: now), .cached)
    }

    // MARK: One provider, repeated alerts

    func testSingleCappedProviderIsNotCalledBoth() throws {
        let claude = snapshot(.claude, [window("seven_day", used: 100, resetsIn: 5)])
        let advice = try XCTUnwrap(RoutingAdvisor.advice(snapshots: [claude], forecasts: [:], now: now))
        XCTAssertTrue(advice.headline.hasPrefix("Claude capped"), advice.headline)
    }

    func testResetJitterAroundTheMinuteDoesNotRepeatAnAlert() throws {
        let suite = "StaleDataTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let planner = RunwayAlertPlanner(defaults: defaults)
        func claim(_ jitter: TimeInterval) -> Int {
            let reset = UsageWindow(id: "p", kind: .weekly, label: "weekly", usedPercent: 97, windowMinutes: 10080,
                                    resetsAt: now.addingTimeInterval(3600 + jitter))
            return planner.claimAlerts(snapshots: [snapshot(.claude, [reset])], forecasts: [:], now: now).count
        }
        XCTAssertEqual(claim(-0.4), 1)
        XCTAssertEqual(claim(0.4), 0)
    }
}

/// A token that expires while Margin is running must be picked up again once
/// the CLI has refreshed it, without a relaunch.
final class ExpiredTokenTests: XCTestCase {
    private var reads = 0

    override func tearDown() {
        ClaudeCredentials.blobReader = { ClaudeCredentials.rawJSON() }
        ClaudeCredentials.invalidateCache()
        LiveClientBehaviorTests.MockURLProtocol.handler = nil
        super.tearDown()
    }

    private func blob(_ token: String, expiresIn seconds: TimeInterval) -> Data {
        let expiry = Int((Date().timeIntervalSince1970 + seconds) * 1000)
        return Data(#"{"claudeAiOauth":{"accessToken":"\#(token)","expiresAt":\#(expiry),"subscriptionType":"pro"}}"#.utf8)
    }

    private func fetch() async -> (usage: LiveUsage?, tokens: [String]) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LiveClientBehaviorTests.MockURLProtocol.self]
        nonisolated(unsafe) var tokens: [String] = []
        LiveClientBehaviorTests.MockURLProtocol.handler = { request in
            tokens.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            return (200, Data(#"{"limits":[{"kind":"weekly_all","percent":21,"severity":"normal","resets_at":null}]}"#.utf8))
        }
        let usage = await ClaudeLiveClient.usage(cache: LiveUsageCache(), session: URLSession(configuration: config))
        return (usage, tokens)
    }

    func testRefreshedTokenReplacesAnExpiredCachedOne() async {
        ClaudeCredentials.invalidateCache()
        ClaudeCredentials.blobReader = { self.blob("old", expiresIn: -60) }
        XCTAssertNotNil(ClaudeCredentials.oauth())
        ClaudeCredentials.blobReader = { self.reads += 1; return self.blob("new", expiresIn: 3600) }

        let result = await fetch()
        XCTAssertEqual(result.usage?.windows.first?.usedPercent, 21)
        XCTAssertEqual(result.tokens, ["Bearer new"])
        XCTAssertEqual(reads, 1)
    }

    func testStillExpiredTokenIsNeverSent() async {
        ClaudeCredentials.invalidateCache()
        ClaudeCredentials.blobReader = { self.reads += 1; return self.blob("old", expiresIn: -60) }
        let result = await fetch()
        XCTAssertNil(result.usage)
        XCTAssertEqual(result.tokens, [])
    }
}
