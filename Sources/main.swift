import AppKit
import Combine
import IOKit.pwr_mgt
import Network
import ServiceManagement
import Sparkle
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, SPUStandardUserDriverDelegate, SPUUpdaterDelegate {
    let store = Store()
    lazy var continuer = Continuer(store: store)
    /// Finds chats a usage limit paused before Buddy was listening. Used only on scanQueue.
    let pausedScan = PausedScan()
    let scanQueue = DispatchQueue(label: "llc.purplelink.Buddy.paused-scan", qos: .utility)
    var scanTimer: Timer?
    /// Retries chats a dropped connection stopped, once the network is back.
    let pathMonitor = NWPathMonitor()
    var online = true
    var retryTask: Task<Void, Never>?
    var settingsWindow: NSWindow?
    var installTimer: Timer?
    /// Sparkle: checks the feed in Info.plist once a day and installs signed updates.
    var updater: SPUStandardUpdaterController!
    /// Plan usage: estimated from transcripts (on scanQueue), or exact when opted in.
    let usageScanner = UsageScanner()
    /// Usage habits for the weekly pace (Habits.swift); on scanQueue only, like the scanner.
    let habitKeeper = HabitKeeper()
    let limitKeeper = LimitKeeper()
    var usageTimer: Timer?
    /// Exact usage between refreshes: the wait after a 429, the last numbers read, what was logged.
    var usageGate = ExactUsageGate()
    /// When Buddy last asked Claude Code to renew an expired sign-in (at most every 10 minutes).
    var lastRenewal = Date.distantPast
    /// Holds the display awake while Auto waits (Settings → Keep the Mac awake…).
    var awakeAssertion: IOPMAssertionID?
    var storeChanges: AnyCancellable?
    var ui: UIState!
    lazy var inbox = Inbox { [weak self] events in
        MainActor.assumeIsolated { self?.store.apply(events) }
    }
    var panel: NotchPanel!
    var changes: AnyCancellable?
    var frameSyncQueued = false
    var shrinkTask: Task<Void, Never>?
    var leaveTask: Task<Void, Never>?
    var expireTimer: Timer?
    var hookHealthTimer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        let me = Bundle.main.bundleIdentifier ?? ""
        guard NSRunningApplication.runningApplications(withBundleIdentifier: me).count <= 1,
              let geometry = NotchGeometry.current() else {
            NSApp.terminate(nil)
            return
        }
        ui = UIState(store: store, geometry: geometry)
        store.checkChatFilesAtLaunch()  // off the main thread; Settings and the log know before it opens
        let info = Bundle.main.infoDictionary
        ui.launchHealthCheck(currentVersion: "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))")
        hookHealthTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.ui.pollHookHealth() }
        }
        ui.openSettings = { [weak self] in self?.showSettings() }
        updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        store.microphoneInUse = { Microphone.inUse }
        Shortcut.shared.onPress = { [weak self] in self?.ui.openNext() }
        Shortcut.shared.register()
        ui.checkForUpdates = { [weak self] in
            NSApp.activate()
            self?.updater.checkForUpdates(nil)
        }
        ui.automaticUpdates = updater.updater.automaticallyChecksForUpdates
        ui.setAutomaticUpdates = { [weak self] on in self?.updater.updater.automaticallyChecksForUpdates = on }
        store.onRefreshUsage = { [weak self] in self?.refreshUsage() }
        WeekWarning.setUp()
        store.onForgetHabits = { [weak self] in
            guard let self else { return }
            let keeper = self.habitKeeper
            self.scanQueue.async {
                keeper.forget()
                let g = keeper.generation
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.store.habitGeneration = g
                        self?.store.habits = nil
                        self?.store.habitData = nil
                    }
                }
            }
            Log.note("forgot usage habits")
        }
        refreshUsage()
        let usageTick = Timer(timeInterval: 180, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUsage() }
        }
        usageTick.tolerance = 30
        RunLoop.main.add(usageTick, forMode: .common)
        usageTimer = usageTick
        // `open -a Buddy --args --settings` opens Settings at launch.
        if CommandLine.arguments.contains("--settings") { showSettings() }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        Log.note("started \(version), Accessibility \(Continuer.canType ? "on" : "off")")

        panel = NotchPanel(contentRect: ui.frame, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        store.onAnswer = { await Ask.deliver($0, id: $1) }
        store.onAnswerElsewhere = { id in Task { _ = await Ask.deliver(Data(), id: id) } }  // nothing to say
        store.watchHook = { process, ended in
            let source = DispatchSource.makeProcessSource(identifier: process.pid, eventMask: .exit, queue: .main)
            source.setEventHandler { source.cancel(); MainActor.assumeIsolated { ended() } }
            source.resume()
            if !process.isRunning { source.cancel(); Task { @MainActor in ended() } }  // it ended before we looked
        }
        ui.onTakesKeys = { [weak self] on in
            guard let panel = self?.panel else { return }
            panel.takesKeys = on
            if on {
                panel.makeKeyAndOrderFront(nil)
            } else if panel.isKeyWindow {
                panel.orderOut(nil)  // gives the keyboard back to the app you were in
                panel.orderFrontRegardless()
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ui.takesKeys = false }  // you clicked elsewhere
        }

        let host = PillHostingView(rootView: PillView(store: store, ui: ui))
        host.sizingOptions = []  // the window follows the pill, not SwiftUI's ideal size
        host.onHover = { [weak self] inside in self?.hover(inside) }
        host.onSwipe = { [weak self] fromTop, delta, phase in
            MainActor.assumeIsolated {
                guard let ui = self?.ui else { return }
                switch phase {
                case .began:
                    // Each gesture picks the row under the fingers afresh.
                    ui.cancelSwipe()
                    if let id = ui.rowID(atDistanceFromTop: fromTop) { ui.swipe(id, to: delta) }
                case .changed:
                    if let id = ui.swipeID { ui.swipe(id, by: delta) }
                case .ended:
                    ui.endSwipe()
                }
            }
        }
        panel.contentView = host
        panel.orderFrontRegardless()

        changes = ui.objectWillChange.sink { [weak self] in self?.queueFrameSync() }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let geometry = NotchGeometry.current() else { return }
                self.ui.geometry = geometry
            }
        }

        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.expire() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        expireTimer = timer

        store.onContinue = { [weak self] sessions, manual in self?.continuer.run(sessions, manual: manual) }
        store.onRetry = { [weak self] sessions in self?.continuer.retry(sessions) }
        store.onConnectionLost = { [weak self] in
            // The Mac thinks it is online (DNS or a brief blip): try again soon, waiting
            // longer each time; retryDisconnected caps the attempts.
            guard let self, self.online else { return }
            let attempt = self.store.disconnectedSessions.map(\.retries).max() ?? 0
            self.scheduleRetry(after: 20 * Double(attempt + 1), fresh: false)
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.networkChanged(up) } }
        }
        pathMonitor.start(queue: DispatchQueue(label: "llc.purplelink.Buddy.network", qos: .utility))
        // Unlocking retries chats Auto could not reach while the screen was locked, after a
        // few seconds for the Claude app to redraw.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.continuer.screenDidUnlock()
                    self.scheduleRetry(after: 1, fresh: true)
                }
            }
        }
        storeChanges = store.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateKeepAwake() } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRetry(after: 15, fresh: true) }
        }
        inbox.start()

        scanForPausedChats()
        let scan = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scanForPausedChats() }
        }
        scan.tolerance = 120
        RunLoop.main.add(scan, forMode: .common)
        scanTimer = scan

        // Start at login by default; after the first launch the menu toggle decides.
        if !UserDefaults.standard.bool(forKey: "loginItemOffered") {
            UserDefaults.standard.set(true, forKey: "loginItemOffered")
            LoginItem.enabled = true
        }
    }

    /// The Settings window: made once, then brought forward. Buddy has no Dock icon, so it
    /// activates itself to put the window in front.
    /// Reads the local estimate, then (if opted in) the exact numbers, falling back to the
    /// estimate with a note when Anthropic or the sign-in is unavailable.
    func refreshUsage() {
        let scanner = usageScanner
        let keeper = habitKeeper
        let limitKeeper = limitKeeper
        let exact = store.exactUsageOn
        scanQueue.async {
            let local = scanner.scan()
            let habits = keeper.update(scanner: scanner, now: Date())
            let habitData = keeper.data, generation = keeper.generation
            let account = AccountTag.current()
            let usualLimits = limitKeeper.update(scanner: scanner, account: account?.app, now: Date())
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.store.accountTag != account { self.store.accountTag = account }
                    if self.store.usualLimitTimes != usualLimits { self.store.usualLimitTimes = usualLimits }
                    // A result from before a Forget never puts the forgotten habits back.
                    if generation >= self.store.habitGeneration {
                        self.store.habitGeneration = generation
                        if self.store.habits != habits { self.store.habits = habits }
                        if self.store.habitData != habitData { self.store.habitData = habitData }
                    }
                    self.usageGate.follow(account: account)
                    guard exact, self.store.exactUsageOn else {
                        self.usageGate.reset()
                        self.store.usage = local
                        LimitWarning.check(store: self.store)
                        return
                    }
                    // No request while a 429 is being waited out, or while one is already out.
                    guard let request = self.usageGate.begin(now: Date()) else {
                        if self.usageGate.isWaiting(now: Date()) {
                            self.store.usage = self.usageGate.shownWhileLimited(local: local, now: Date())
                        }
                        return
                    }
                    Task { @MainActor in
                        var result = await ExactUsage.fetch()
                        if case .failure(.expired) = result, Date().timeIntervalSince(self.lastRenewal) > 600 {
                            self.lastRenewal = Date()
                            if await ClaudeAccount.renewSignIn() {
                                result = await ExactUsage.fetch()
                                if case .success = result { Log.note("renewed Claude Code's expired sign-in") }
                                else { Log.note("asked Claude Code to renew its sign-in, still unavailable") }
                            }
                        }
                        // Turned off while the request was out: that refresh already shows the estimate.
                        guard self.store.exactUsageOn,
                              let shown = self.usageGate.finish(request, result, local: local, now: Date()) else { return }
                        self.store.usage = shown.reading
                        if let line = shown.log { Log.note("exact usage unavailable: \(line)") }
                        if case .success(let reading) = result {
                            self.scanQueue.async { keeper.observe(reading, now: Date()) }
                            WeekWarning.check(store: self.store)
                            LimitWarning.check(store: self.store)
                        }
                    }
                }
            }
        }
    }

    /// Buddy has no Dock icon, so Sparkle shows scheduled update reminders gently (it brings
    /// the window forward when Buddy is next used) instead of popping up over other apps.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// With automatic installs on, Sparkle waits for the app to quit, and a notch app hardly ever does. So Buddy puts
    /// a downloaded update in place, and starts again, once nothing is going on.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            Log.note("update \(item.displayVersionString) is ready, waiting for a quiet moment")
            installTimer?.invalidate()
            let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.store.restingFor(5 * 60), !self.ui.expanded, self.settingsWindow?.isVisible != true else { return }
                    Log.note("installing the update")
                    install()
                }
            }
            timer.tolerance = 20
            RunLoop.main.add(timer, forMode: .common)
            installTimer = timer
        }
        return true
    }

    func showSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(store: store, ui: ui))
            host.sizingOptions = [.minSize]  // the window keeps the size you give it
            let window = NSWindow(contentViewController: host)
            window.title = "Buddy Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 460, height: 660))
            window.contentMinSize = NSSize(width: 400, height: 280)
            window.isReleasedWhenClosed = false
            // Remembers the size and place you leave it at (first time: 460 × 660, centered).
            if !window.setFrameUsingName("BuddySettings") { window.center() }
            window.setFrameAutosaveName("BuddySettings")
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// While keep-awake is on and Auto has chats waiting, hold the display awake so the Mac
    /// doesn't idle-lock (Buddy can't type into a locked Mac). Released as soon as they're done.
    private func updateKeepAwake() {
        let want = store.keepAwakeOn && store.autoContinuePending
        if want, awakeAssertion == nil {
            var id = IOPMAssertionID(0)
            let reason = "Buddy is waiting to continue chats paused by a usage limit" as CFString
            if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                           IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &id) == kIOReturnSuccess {
                awakeAssertion = id
                Log.note("keeping the Mac awake until paused chats continue")
            }
        } else if !want, let id = awakeAssertion {
            IOPMAssertionRelease(id)
            awakeAssertion = nil
            Log.note("letting the Mac sleep again")
        }
    }

    private func networkChanged(_ up: Bool) {
        let wasOnline = online
        online = up
        guard up != wasOnline else { return }  // macOS also reports the state once at launch
        Log.note("network \(up ? "back" : "lost")")
        if up { scheduleRetry(after: 5, fresh: true) }
    }

    /// Retries stopped chats after `seconds`, if still online. A newer schedule replaces it.
    private func scheduleRetry(after seconds: Double, fresh: Bool) {
        guard !store.disconnectedSessions.isEmpty else { return }
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.online else { return }
            Log.note("retrying \(self.store.disconnectedSessions.count) chats stopped by a dropped connection")
            self.store.retryDisconnected(fresh: fresh)
        }
    }

    private func scanForPausedChats() {
        let scan = pausedScan
        scanQueue.async {
            let found = scan.run()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.store.adoptScan(found)
                    self?.scheduleRetry(after: 10, fresh: false)  // chats that dropped just before launch
                }
            }
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        inbox.stop()
    }

    /// objectWillChange fires before the change lands, so read the new state next turn.
    private func queueFrameSync() {
        guard !frameSyncQueued else { return }
        frameSyncQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.frameSyncQueued = false
            self?.syncFrame()
        }
    }

    /// Grow at once; shrink after the collapse animation so the pill is never clipped.
    private func syncFrame() {
        let target = ui.frame
        let current = panel.frame
        guard target != current else { shrinkTask?.cancel(); return }
        let cover = current.union(target)
        if cover != current { panel.setFrame(cover, display: true) }
        guard cover != target else { shrinkTask?.cancel(); return }
        shrinkTask?.cancel()
        shrinkTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            self.panel.setFrame(self.ui.frame, display: true)
        }
    }

    private func hover(_ inside: Bool) {
        if inside {
            leaveTask?.cancel()
            leaveTask = nil
            if !ui.hovering { ui.hovering = true }
            store.markFinishedSeen()
        } else if ui.hovering, leaveTask == nil {
            // A short grace period so brushing past the edge doesn't snap it shut.
            leaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.ui.hovering = false
                self?.leaveTask = nil
            }
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()