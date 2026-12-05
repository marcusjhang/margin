import AppKit
import Combine
import MarginCore
import MarginUI
import SwiftUI
import UserNotifications

/// Receives tracking-area callbacks on behalf of the status item button.
private final class HoverSentinel: NSResponder {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = UsageStore()
    private let runwayAlerts = RunwayAlertPlanner()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables = Set<AnyCancellable>()

    private let hoverSentinel = HoverSentinel()
    private var showTask: Task<Void, Never>?
    private var proximityTimer: Timer?
    private var awayRounds = 0
    private var lastShownAt: Date?
    private var isHoverShown = false
    private var lastRefreshRequest: Date?

    private let hoverIntent: TimeInterval = 0.18
    private let reentryWindow: TimeInterval = 1.0
    private let refreshDebounce: TimeInterval = 10
    private let pollInterval: TimeInterval = 0.2
    private let bridge: CGFloat = 14

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        configurePopover()
        observeStore()
        store.start()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - Setup

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = StatusItemGlyph.image(for: [], style: .levels)
            button.imagePosition = .imageOnly
            button.toolTip = "Margin"
            button.target = self
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            button.addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: hoverSentinel,
                userInfo: nil
            ))
            hoverSentinel.onEnter = { [weak self] in
                Task { @MainActor in self?.iconEntered() }
            }
            hoverSentinel.onExit = { [weak self] in
                Task { @MainActor in self?.iconExited() }
            }
        }
        statusItem = item
    }

    private func configurePopover() {
        let popover = NSPopover()
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: PopoverView().environmentObject(store)
        )
        self.popover = popover

        NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification,
            object: popover,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.popoverDidClose() }
        }
    }

    private func observeStore() {
        store.$snapshots
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshots in
                self?.updateGlyph(snapshots)
            }
            .store(in: &cancellables)

        // `advice` is assigned at the end of every analysis pass, after the
        // snapshots and forecasts it was built from. Evaluating alerts here
        // sees one consistent refresh instead of the pre-forecast snapshot.
        store.$advice
            .receive(on: RunLoop.main)
            .dropFirst()
            .sink { [weak self] _ in
                self?.evaluateRunwayAlerts()
            }
            .store(in: &cancellables)
    }

    private func updateGlyph(_ snapshots: [ProviderSnapshot]) {
        statusItem?.button?.image = StatusItemGlyph.image(for: snapshots, style: .levels)
    }

    // MARK: - Hover

    private func iconEntered() {
        showTask?.cancel()
        guard !(popover?.isShown ?? false) else { return }

        let delay = (lastShownAt.map { Date().timeIntervalSince($0) < reentryWindow } ?? false) ? 0 : hoverIntent
        showTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self.showPopover(hover: true)
        }
    }

    private func iconExited() {
        showTask?.cancel()
    }

    private func startProximity() {
        awayRounds = 0
        proximityTimer?.invalidate()
        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkProximity() }
        }
        RunLoop.main.add(timer, forMode: .common)
        proximityTimer = timer
    }

    private func stopProximity() {
        proximityTimer?.invalidate()
        proximityTimer = nil
        awayRounds = 0
    }

    private func checkProximity() {
        guard isHoverShown, popover?.isShown == true else { return }
        if pointerNearStatusSurface() {
            awayRounds = 0
        } else {
            awayRounds += 1
            if awayRounds >= 3 { hidePopover() }
        }
    }

    private func pointerNearStatusSurface() -> Bool {
        let pointer = NSEvent.mouseLocation

        if let window = popover?.contentViewController?.view.window {
            if window.frame.insetBy(dx: -bridge, dy: -bridge).contains(pointer) { return true }
        }
        if let button = statusItem?.button, let window = button.window {
            let screen = window.convertToScreen(button.convert(button.bounds, to: nil))
            if screen.insetBy(dx: -bridge, dy: -bridge).contains(pointer) { return true }
        }
        return false
    }

    // MARK: - Presentation

    private func showPopover(hover: Bool) {
        guard let popover, let button = statusItem?.button, !popover.isShown else { return }
        popover.behavior = hover ? .applicationDefined : .transient
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        isHoverShown = hover
        lastShownAt = Date()
        // Hover re-reads, but respects the live cache TTL so it can't hammer
        // the endpoints; the explicit Refresh button forces. Repeated opens
        // within the debounce window reuse the last check.
        if let last = lastRefreshRequest, Date().timeIntervalSince(last) < refreshDebounce {
            // fresh enough
        } else {
            lastRefreshRequest = Date()
            Task { await store.refresh() }
        }
        if hover {
            startProximity()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func hidePopover() {
        showTask?.cancel()
        stopProximity()
        popover?.performClose(nil)
    }

    private func popoverDidClose() {
        stopProximity()
        isHoverShown = false
    }

    // MARK: - Interaction

    @objc private func handleClick() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else if popover?.isShown == true {
            hidePopover()
        } else {
            showPopover(hover: false)
        }
    }

    private func showMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "Refresh", action: #selector(refreshNow), keyEquivalent: "r").target = self

        let notify = NSMenuItem(
            title: "Notify when running low",
            action: #selector(toggleRunwayAlerts),
            keyEquivalent: ""
        )
        notify.target = self
        notify.state = runwayAlerts.isEnabled ? .on : .off
        menu.addItem(notify)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Margin", action: #selector(quit), keyEquivalent: "q").target = self
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func refreshNow() {
        Task { await store.refresh(forceLive: true) }
    }

    @objc private func toggleRunwayAlerts() {
        runwayAlerts.isEnabled.toggle()
        // A toggle-on with a window already over a threshold should not have
        // to wait for the next scheduled refresh.
        if runwayAlerts.isEnabled {
            evaluateRunwayAlerts()
        }
    }

    // MARK: - Low-runway notifications

    private func evaluateRunwayAlerts() {
        let alerts = runwayAlerts.claimAlerts(snapshots: store.snapshots, forecasts: store.forecasts)
        guard !alerts.isEmpty else { return }
        Task { await post(alerts) }
    }

    /// Authorization is requested only when the first alert actually needs to
    /// be posted, so a quiet install never sees a prompt.
    private func post(_ alerts: [RunwayAlert]) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus

        if status == .notDetermined {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        } else if status != .authorized, status != .provisional {
            return
        }

        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.threadIdentifier = "\(alert.provider.rawValue).\(alert.windowID)"
            let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
