import AppKit
import Combine
import ServiceManagement
import SwiftUI
import UserNotifications

/// Where the notch is on the screen Buddy lives on. Screens without a notch get a
/// small bar at the top centre instead.
struct NotchGeometry: Equatable {
    var screenFrame: NSRect
    var centerX: CGFloat
    var notchWidth: CGFloat
    var barHeight: CGFloat

    init(screen: NSScreen) {
        screenFrame = screen.frame
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notchWidth = right.minX - left.maxX
            centerX = left.maxX + notchWidth / 2
            barHeight = screen.safeAreaInsets.top
        } else {
            notchWidth = 0
            centerX = screen.frame.midX
            barHeight = 26
        }
    }

    /// A made-up screen, for rendering demo images.
    init(screenFrame: NSRect, notchWidth: CGFloat, barHeight: CGFloat) {
        self.screenFrame = screenFrame
        self.centerX = screenFrame.midX
        self.notchWidth = notchWidth
        self.barHeight = barHeight
    }

    /// The notched screen if there is one, else the menu-bar screen; nil with no display.
    static func current() -> NotchGeometry? {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first
        else { return nil }
        return NotchGeometry(screen: screen)
    }
}

@MainActor
final class UIState: ObservableObject {
    @Published var geometry: NotchGeometry
    @Published var hovering = false {
        didSet {
            store.holdOrder(hovering)
            listStateChanged()
        }
    }
    /// Whether Buddy may type into other apps. Checked at launch and each time the list opens
    /// (hover, auto-open for a waiting session, setup banner), then every 2 s while it stays open.
    @Published private(set) var accessibilityTrusted: Bool
    private let axWatcher = AccessibilityWatcher(check: { Continuer.canType })
    func refreshAccessibility() { listStateChanged() }
    private func listStateChanged() { axWatcher.update(open: expanded) }
    var accessibilityNotice: AccessibilityNotice? {
        AccessibilityNotice.needed(autoOn: store.autoContinueOn, continueNow: store.limitHasReset,
                                   trusted: accessibilityTrusted)
    }
    let store: Store
    private var forward: AnyCancellable?

    init(store: Store, geometry: NotchGeometry) {
        self.store = store
        self.geometry = geometry
        self.accessibilityTrusted = axWatcher.trusted
        axWatcher.onChange = { [weak self] in
            guard let self else { return }
            self.accessibilityTrusted = self.axWatcher.trusted
        }
        forward = store.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
            DispatchQueue.main.async { self?.dropKeysIfDone() }
            // The store changes just before `expanded` does; look once it has settled.
            DispatchQueue.main.async { self?.listStateChanged() }
        }
    }

    // MARK: Connecting to Claude Code

    @Published private var hook = HookConnection()
    var setup: HookSetup { hook.setup }
    /// Opens the Settings window (set by the app delegate).
    var openSettings: (() -> Void)?
    /// Sparkle, set by the app delegate (kept out of this file so tests build without it).
    var checkForUpdates: (() -> Void)?
    var setAutomaticUpdates: ((Bool) -> Void)?
    @Published var automaticUpdates = true
    var connected: Bool { hook.connected }
    /// Claude's questions can be answered from the list.
    var answers: Bool { hook.answers }
    /// Permission requests from terminal chats can be answered here (Settings > General).
    var approvals: Bool { hook.approvals }
    func setApprovals(_ on: Bool) { change { $0.setApprovals(on) } }
    /// The request opened with "Review…".
    @Published var reviewing: String?
    func setAnswers(_ on: Bool) { change { $0.setAnswers(on) } }
    var hookHealth: HookSetup.Health { hook.health }
    private var repairDismissed = false
    /// Why the last connect, disconnect or switch failed, shown beside its control.
    var setupFailure: HookConnection.Failure? { hook.failure }
    /// The same, when it belongs to the banner's button.
    var bannerFailure: String? { hook.failure.flatMap { $0.control == .connect ? $0.message : nil } }
    private var failureWatch: Task<Void, Never>?
    /// "Not now" on the first-run banner.
    private var setupDeferred: Bool {
        get { UserDefaults.standard.bool(forKey: "setupDeferred") }
        set { UserDefaults.standard.set(newValue, forKey: "setupDeferred") }
    }

    /// The first-run banner: shown until Buddy is connected or you say not now.
    /// Also shown again when a connected hook later breaks (entry removed, file missing or stale),
    /// until you say not now (for this run of Buddy only).
    var showSetup: Bool {
        switch hookHealth {
        case .healthy: return false
        case .notInstalled: return !setupDeferred
        default: return !repairDismissed
        }
    }

    func refreshConnection() { change { $0.refresh() } }

    /// Every change to the connection goes through here.
    private func change(_ body: (inout HookConnection) -> Void) {
        var next = hook
        body(&next)
        if next.health != hook.health, next.health.needsRepair { repairDismissed = false }
        hook = next
        watchFailure()
    }

    /// While a failure is on screen, looks every 2 s so it goes soon after the file is fixed.
    private func watchFailure() {
        guard hook.failure != nil, failureWatch == nil else { return }
        failureWatch = Task { [weak self] in
            while self?.hook.failure != nil {
                try? await Task.sleep(for: .seconds(2))
                self?.pollHookHealth()
            }
            self?.failureWatch = nil
        }
    }

    /// Launch check: after an app update, quietly reinstalls a stale hook (no banner); otherwise
    /// the normal health check decides what to show. Records the version for the next launch.
    func launchHealthCheck(currentVersion: String, defaults: UserDefaults = .standard) {
        let key = "lastSeenAppVersion"
        let action = HookSetup.launchAction(lastSeenVersion: defaults.string(forKey: key),
                                            currentVersion: currentVersion, health: setup.health)
        if action == .silentRefresh { change { $0.updateHook() } }
        defaults.set(currentVersion, forKey: key)
        refreshConnection()
    }

    /// Runs about once a minute: does the real check only when one of the files changed.
    func pollHookHealth() {
        guard setup.changeSignature != hook.signature else { return }
        refreshConnection()
    }

    func connect() { change { $0.connect() } }

    func disconnect() { change { $0.disconnect() } }

    func deferSetup() {
        if hookHealth.needsRepair { repairDismissed = true } else { setupDeferred = true }
        objectWillChange.send()
    }

    /// Opens on hover, and on its own for a while when a session needs you or finishes.
    var expanded: Bool { hovering || glance || takesKeys || store.peek != nil || showSetup }
    /// Hidden entirely while nothing is going on; always there once usage is known.
    var shown: Bool { expanded || store.hasNews || showsUsage }

    /// Usage sits beside the Guy, so the ears grow to fit it (both sides, to stay centred).
    var showsUsage: Bool { store.shownUsage != nil }
    /// What the countdown right of the notch counts to: a usage limit that has chats paused
    /// (`limit`), or else the session window's reset.
    var resetCountdown: (date: Date, limit: Bool)? {
        let now = Date()
        if !store.pausedSessions.isEmpty, let reset = store.limitResetsAt, reset > now { return (reset, true) }
        if let reset = store.usage?.session?.resetsAt, reset > now { return (reset, false) }
        return nil
    }
    var earWidth: CGFloat { showsUsage || resetCountdown != nil ? 84 : 46 }
    var collapsedWidth: CGFloat { geometry.notchWidth > 0 ? geometry.notchWidth + 2 * earWidth : 120 + 2 * (earWidth - 46) }

    var size: CGSize {
        guard expanded else { return CGSize(width: collapsedWidth, height: geometry.barHeight) }
        return CGSize(width: max(collapsedWidth, 420),
                      height: geometry.barHeight + usageSpace + bannerSpace + RowLayout.listHeight(rowHeights, tallest: questionHeight) + 8 + Self.footerHeight)
    }

    /// The finished chat whose answer is opened out in the list.
    @Published var openAnswer: String?
    func rowHeight(_ s: Session) -> CGFloat {
        if let q = store.question(s)?.question { return RowLayout.height + cardHeight(q) + 10 }
        if let a = store.approval(s), a.id == reviewing { return RowLayout.height + ApprovalCard.height(a) + 6 }
        return RowLayout.height(answerLines: answerLines(store.text(for: s).preview), open: openAnswer == s.id)
    }

    // MARK: Claude's question

    static let questionLines = 5, detailLines = 2
    private var cardWidth: CGFloat { max(collapsedWidth, 420) - 16 - 16 - 17 }
    func questionTextHeight(_ q: Ask.Question) -> CGFloat {
        CGFloat(min(Self.questionLines, lines(q.text, width: cardWidth - 2, size: QuestionCard.textSize, weight: .medium))) * 15 + 2
    }
    func optionHeight(_ o: Ask.Option) -> CGFloat {
        o.detail.isEmpty ? 25 : 27 + CGFloat(min(Self.detailLines, lines(o.detail, width: cardWidth - 40, size: QuestionCard.detailSize))) * 13
    }
    private func cardHeight(_ q: Ask.Question) -> CGFloat {
        questionTextHeight(q) + q.options.reduce(0) { $0 + optionHeight($1) + QuestionCard.spacing } + QuestionCard.spacing + QuestionCard.fieldHeight
    }
    private var questionHeight: CGFloat { store.ordered.filter { store.question($0) != nil || store.approval($0).map { $0.id == reviewing } == true }.map(rowHeight).max() ?? 0 }

    /// The keyboard goes to the notch: after the shortcut, or a click into the text field. Never by itself.
    @Published var takesKeys = false {
        didSet { if takesKeys != oldValue { onTakesKeys?(takesKeys) } }
    }
    /// Makes the panel the key window, or gives the keyboard back (set by the app delegate).
    var onTakesKeys: ((Bool) -> Void)?
    private func dropKeysIfDone() {
        if takesKeys, !store.ordered.contains(where: { store.question($0) != nil }) { takesKeys = false }
    }

    /// How many lines an answer takes in the list. Measured once per answer.
    func answerLines(_ text: String) -> Int {
        text.isEmpty ? 0 : lines(text, width: cardWidth - 4, size: 11)
    }
    private func lines(_ text: String, width: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular) -> Int {
        let key = "\(size)|\(width)|\(text)"
        if let known = measured[key] { return known }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let box = (text as NSString).boundingRect(with: NSSize(width: width, height: 4000), options: .usesLineFragmentOrigin,
                                                  attributes: [.font: font])
        let lines = max(1, Int((box.height / (font.ascender - font.descender + font.leading)).rounded()))
        if measured.count > 60 { measured.removeAll() }
        measured[key] = lines
        return lines
    }
    private var measured: [String: Int] = [:]
    private var rowHeights: [CGFloat] { store.ordered.map(rowHeight) }

    /// The keyboard shortcut: opens the chat that has waited longest. When that chat asks a question you can answer
    /// here, or nothing waits, it shows the list instead.
    func openNext() {
        if takesKeys { takesKeys = false; return }
        if let next = store.nextUp {
            guard store.question(next) != nil else { store.open(next.id); return }
            takesKeys = true
            return
        }
        glance = true
        glanceTask?.cancel()
        glanceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.glance = false }
        }
    }
    @Published private var glance = false
    private var glanceTask: Task<Void, Never>?

    /// The plan-usage rows at the top of the open list: one line per window (session, week), never wrapped.
    static let usageRowHeight: CGFloat = 20
    static let usagePadding: CGFloat = 4
    static let stripHeight: CGFloat = 40
    var usageSpace: CGFloat {
        guard let u = store.usage else { return 0 }
        let rows = (u.session != nil ? 1 : 0) + (u.week != nil ? 1 : 0) + (u.opusWeek != nil ? 1 : 0)
        // The week strip's room is kept whenever exact usage has a week, so the panel does not jump when data arrives.
        let strip = u.exact && u.week?.resetsAt != nil ? Self.stripHeight : 0
        let account = Self.accountLine(store) == nil ? 0 : 1
        let age = u.asOf == nil ? 0 : 1
        return rows == 0 ? 0 : CGFloat(rows + account + age) * Self.usageRowHeight + 2 * Self.usagePadding + strip
    }

    /// The line under the usage rows: which account the Claude app is on, and when the limit usually hits. Warns
    /// when exact usage reads a different account (Claude Code's sign-in) than the app's chats run on.
    static func accountLine(_ store: Store) -> (account: String?, limits: String?, warn: Bool, help: String)? {
        let tag = store.accountTag
        let warn = store.exactUsageOn && tag?.mismatch == true
        let account = tag?.app.map { warn ? "\($0) · usage is \(tag?.code ?? "")" : $0 }
        let times = store.usualLimitTimes.map { LimitTimes.label($0) }
        let limits = times.isEmpty ? nil : "Limit usually ~" + times.joined(separator: ", ")
        guard account != nil || limits != nil else { return nil }
        var help: [String] = []
        if let app = tag?.app { help.append("The Claude app is signed in as \(app).") }
        if warn, let code = tag?.code {
            help.append("Exact usage comes from Claude Code's own sign-in, \(code), so these numbers are for \(code), not \(tag?.app ?? "").")
        }
        if !times.isEmpty {
            help.append("Over the last four weeks your session limit usually hit around \(times.joined(separator: " and ")).")
        }
        return (account, limits, warn, help.joined(separator: " "))
    }

    /// The usage-limit banner above the list, when chats are paused.
    static let bannerHeight: CGFloat = 50
    static let noticeHeight: CGFloat = 34
    /// The hint and the Settings button under the list.
    static let footerHeight: CGFloat = 26
    /// The extra height the setup banner takes for why its button failed, wrapped across the banner.
    var setupNoteHeight: CGFloat {
        guard let message = bannerFailure else { return 0 }
        return CGFloat(lines(message, width: max(collapsedWidth, 420) - 16 - 20 - 4, size: 11)) * 14 + 6
    }
    var bannerSpace: CGFloat {
        (store.pausedSessions.isEmpty ? 0 : Self.bannerHeight) + (showSetup ? Self.bannerHeight + setupNoteHeight : 0)
            + (accessibilityNotice == nil ? 0 : Self.bannerHeight)
            + (store.jumpNotice == nil ? 0 : Self.noticeHeight)
    }

    // MARK: Swipe to clear

    /// Swipe this far sideways to clear a row.
    static let swipeDistance: CGFloat = 80

    @Published private(set) var swipeID: String?
    @Published private(set) var swipeOffset: CGFloat = 0
    /// How far the list is scrolled. Not published: it changes every frame while scrolling
    /// and only swipe hit-testing reads it.
    var listScrolled: CGFloat = 0

    func swipe(_ id: String, to offset: CGFloat) {
        swipeID = id
        swipeOffset = offset
    }

    func swipe(_ id: String, by delta: CGFloat) {
        swipe(id, to: (swipeID == id ? swipeOffset : 0) + delta)
    }

    func cancelSwipe() {
        swipeID = nil
        swipeOffset = 0
    }

    func endSwipe() {
        guard let id = swipeID else { return }
        guard abs(swipeOffset) >= Self.swipeDistance else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { swipeOffset = 0 }
            return
        }
        let direction: CGFloat = swipeOffset > 0 ? 1 : -1
        withAnimation(.easeOut(duration: 0.16)) { swipeOffset = direction * 460 }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            self?.store.dismiss(id)
            self?.swipeID = nil
            self?.swipeOffset = 0
        }
    }

    /// The row under a point measured from the top of the pill, using the same layout
    /// constants the view uses.
    func rowID(atDistanceFromTop y: CGFloat) -> String? {
        guard expanded else { return nil }
        let rows = store.ordered
        return RowLayout.index(atDistanceIntoList: y - geometry.barHeight - usageSpace - bannerSpace, scrolled: listScrolled,
                               heights: rowHeights)
            .map { rows[$0].id }
    }

    /// The window's frame: the pill, or just the notch itself while hidden (dead space,
    /// so it blocks nothing) so hovering the notch can still open the list.
    var frame: NSRect {
        let s = shown ? size : CGSize(width: geometry.notchWidth > 0 ? geometry.notchWidth : 120,
                                      height: geometry.barHeight)
        return NSRect(x: (geometry.centerX - s.width / 2).rounded(), y: geometry.screenFrame.maxY - s.height,
                      width: s.width.rounded(), height: s.height)
    }
}

final class NotchPanel: NSPanel {
    /// Only while you answer a question; otherwise clicks never take the keyboard from the app you are in.
    var takesKeys = false
    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
}

/// Hosts the pill: acts on the first click without focusing the window first, and
/// reports hover through one tracking area (no system-wide mouse monitoring).
final class PillHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    enum SwipePhase { case began, changed, ended }
    /// A sideways two-finger trackpad swipe: (distance from the top of the pill, delta, phase).
    var onSwipe: ((CGFloat, CGFloat, SwipePhase) -> Void)?
    private var hoverArea: NSTrackingArea?
    private var swiping = false

    override func scrollWheel(with event: NSEvent) {
        // Only finger-driven, mostly sideways gestures; momentum after lift-off is ignored.
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return super.scrollWheel(with: event) }
        if event.phase == .began {
            swiping = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        guard swiping else { return super.scrollWheel(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        let fromTop = isFlipped ? point.y : bounds.height - point.y
        let phase: SwipePhase = event.phase == .began ? .began
            : (event.phase == .ended || event.phase == .cancelled) ? .ended : .changed
        onSwipe?(fromTop, event.scrollingDeltaX, phase)
        if phase == .ended { swiping = false }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === hoverArea { onHover?(true) } else { super.mouseEntered(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === hoverArea { onHover?(false) } else { super.mouseExited(with: event) }
    }
}

/// Open at Login. The status is asked once and then remembered: the right-click menu is
/// rebuilt on every redraw, and each fresh ask is a round trip to a system service.
@MainActor
enum LoginItem {
    private static var known: Bool?

    static var enabled: Bool {
        get {
            if let known { return known }
            let status = SMAppService.mainApp.status == .enabled
            known = status
            return status
        }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Log.note("could not change Open at Login: \(error)")
            }
            known = SMAppService.mainApp.status == .enabled
        }
    }
}

/// The opt-in heads-up (docs/designs/weekly-usage-pace.md, v4.1): one notification a week, by your usual hours only,
/// when even the low end of the forecast's range runs out more than a day before the week resets.
@MainActor
enum WeekWarning {
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        // Buddy has no Dock icon and is often frontmost through Settings; show the banner anyway.
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
            async -> UNNotificationPresentationOptions { [.banner, .sound] }
    }
    private static let delegate = Delegate()

    static func setUp() { UNUserNotificationCenter.current().delegate = delegate }

    static func requestPermission() {
        NSApp.activate(ignoringOtherApps: true)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func check(store: Store) {
        guard store.warnWeekEarly, store.usage?.exact == true, let w = store.usage?.week, let reset = w.resetsAt,
              let habits = store.habits,
              let pace = UsagePace.weekPace(percent: w.percent, resetsAt: reset, now: Date(), habits: habits),
              let out = pace.runsOutAt, reset.timeIntervalSince(out) > 86400,
              pace.projected - (pace.band ?? 0) > 100 else { return }
        let week = Int(reset.timeIntervalSince1970 / 3600)
        guard abs(store.warnedWeekReset - week) > 1 else { return }   // once a week; an hour of reset jitter is the same week
        store.warnedWeekReset = week
        let days = Int((reset.timeIntervalSince(out) / 86400).rounded())
        let content = UNMutableNotificationContent()
        content.title = "Weekly limit"
        content.body = "At your usual pace, your weekly limit runs out around "
            + out.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            + ", about \(days) day\(days == 1 ? "" : "s") before it resets."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "week-\(week)", content: content, trigger: nil))
        Log.note("sent the weekly-limit heads-up")
    }
}

/// The opt-in limit-time heads-up (docs/designs/account-and-limit-times.md): one notification up to an hour before a
/// time of day the session limit usually hits, only when the session is already at least 40% used and no chat is
/// paused by a limit.
@MainActor
enum LimitWarning {
    static func check(store: Store, now: Date = Date()) {
        guard store.warnUsualLimit, store.pausedSessions.isEmpty,
              let session = store.usage?.session, session.percent >= 40, session.percent < 100,
              let at = LimitTimes.upcoming(store.usualLimitTimes, now: now),
              abs(store.warnedLimitAt - at.timeIntervalSince1970) > 60 else { return }
        store.warnedLimitAt = at.timeIntervalSince1970
        let content = UNMutableNotificationContent()
        content.title = "Session limit"
        content.body = "You usually hit your session limit around " + at.formatted(date: .omitted, time: .shortened)
            + ". This session is at \(Int(session.percent.rounded()))%"
            + (store.accountTag?.app.map { " on \($0)." } ?? ".")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "limit-\(Int(at.timeIntervalSince1970))",
                                                                     content: content, trigger: nil))
        Log.note("sent the usual-limit heads-up")
    }
}
