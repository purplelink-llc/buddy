import Foundation

/// The rows of the Status section in Settings, built from plain values so the wording can be
/// tested without a window. The view only renders what this returns.
struct StatusSummary: Equatable {
    enum Tone: Equatable { case good, attention, neutral }
    struct Row: Equatable {
        var label: String
        var value: String
        var tone: Tone
    }

    /// Whether the Accessibility row should offer the Open Privacy Settings action.
    var offersAccessibilitySettings: Bool
    var rows: [Row]

    /// `appVersion` stands in for the hook's version: the hook ships inside the app, and a
    /// connected hook is identical to the bundled copy.
    static func build(hookHealth: HookSetup.Health, appVersion: String,
                      lastEvent: Date?, now: Date,
                      accessibilityGranted: Bool,
                      exactUsageOn: Bool, usage: UsageReading?) -> StatusSummary {
        var rows: [Row] = []

        switch hookHealth {
        case .healthy:
            rows.append(Row(label: "Hook", value: "Connected (hook \(appVersion))", tone: .good))
        case .notInstalled:
            rows.append(Row(label: "Hook", value: "Not connected", tone: .attention))
        case .binaryStale:
            rows.append(Row(label: "Hook", value: "Out of date", tone: .attention))
        case .entryMissing, .binaryMissing:
            rows.append(Row(label: "Hook", value: "Needs repair", tone: .attention))
        }

        rows.append(Row(label: "Last event", value: lastEventText(lastEvent, now: now), tone: .neutral))

        rows.append(Row(label: "Accessibility",
                        value: accessibilityGranted ? "Granted" : "Not granted",
                        tone: accessibilityGranted ? .good : .attention))

        rows.append(usageRow(exactUsageOn: exactUsageOn, usage: usage, now: now))

        return StatusSummary(offersAccessibilitySettings: !accessibilityGranted, rows: rows)
    }

    /// Plain text for the Copy Diagnostics button: the Status rows plus versions and hardware.
    /// Generic labels only. It takes no chat titles, session or folder names, paths or prompt
    /// text, and the usage note (free text from a failed request) is left out, so nothing
    /// private can reach it.
    static func diagnostics(hookHealth: HookSetup.Health, appVersion: String, appBuild: String,
                            lastEvent: Date?, now: Date, accessibilityGranted: Bool,
                            exactUsageOn: Bool, usage: UsageReading?,
                            chatTitlesUnavailable: Bool, macOS: String, arch: String,
                            lastContinue: (word: String, at: Date)? = nil) -> String {
        let summary = build(hookHealth: hookHealth, appVersion: appVersion, lastEvent: lastEvent, now: now,
                            accessibilityGranted: accessibilityGranted, exactUsageOn: exactUsageOn, usage: usage)
        var lines = ["Buddy diagnostics", "App: \(appVersion) (\(appBuild))", macOS, "Hardware: \(arch)"]
        for row in summary.rows {
            let value = row.label == "Exact usage" ? usageRow(exactUsageOn: exactUsageOn, usage: usage, now: now, includeNote: false).value : row.value
            lines.append("\(row.label): \(value)")
        }
        lines.append("Chat titles: \(chatTitlesUnavailable ? "unavailable" : "available")")
        lines.append(lastContinueLine(lastContinue))
        return lines.joined(separator: "\n")
    }

    /// "macOS 26.2.0": the numeric system version only, passed into `diagnostics` as `macOS`.
    static func macOSLine(_ v: OperatingSystemVersion) -> String {
        "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// The outcome word for the diagnostics line. Only a fixed category ever leaves here, never
    /// the reason text after "skipped:", which could name a chat or a path.
    static func continueWord(for outcome: String) -> String {
        if outcome.hasPrefix("sent") { return "sent" }
        if outcome.hasPrefix("skipped") { return "skipped" }
        return "failed"
    }

    static func lastContinueLine(_ last: (word: String, at: Date)?) -> String {
        guard let last else { return "Last Continue: none" }
        let word = ["sent", "skipped", "failed"].contains(last.word) ? last.word : "failed"
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return "Last Continue: \(word) at \(f.string(from: last.at))"
    }

    /// "numbers from 12 min ago", for exact numbers kept through a rate limit.
    static func keptAge(_ read: Date, now: Date) -> String {
        let age = lastEventText(read, now: now)
        return "numbers from " + (age == "Just now" ? "just now" : age)
    }

    static func lastEventText(_ date: Date?, now: Date) -> String {
        guard let date else { return "None since launch" }
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }
        return "\(hours / 24) d ago"
    }

    static func usageRow(exactUsageOn: Bool, usage: UsageReading?, now: Date = Date(), includeNote: Bool = true) -> Row {
        guard exactUsageOn else {
            return Row(label: "Exact usage", value: "Off (estimate from chats on this Mac)", tone: .neutral)
        }
        guard let usage else {
            return Row(label: "Exact usage", value: "On, waiting for the first reading", tone: .neutral)
        }
        if let read = usage.asOf {
            return Row(label: "Exact usage", value: "On, rate limited; showing \(keptAge(read, now: now))", tone: .neutral)
        }
        if usage.exact { return Row(label: "Exact usage", value: "On, reading from Anthropic", tone: .good) }
        if usage.needsSignIn {
            return Row(label: "Exact usage", value: "On, but Claude Code is not signed in", tone: .attention)
        }
        let why = includeNote ? usage.note.map { ": \($0)" } ?? "" : ""
        return Row(label: "Exact usage", value: "On, but unavailable\(why)", tone: .attention)
    }
}

/// Remembers whether Buddy may type into other apps. Trust is read once at launch and again each
/// time the list goes from closed to open, however it opens (hover, a waiting session, setup).
/// While it stays open, `AccessibilityWatcher` re-reads it every couple of seconds. The check is injected so tests never call the real permission API.
struct AccessibilityMonitor {
    private(set) var trusted: Bool
    private var wasOpen = false
    private let check: () -> Bool

    /// Reads the permission now (the launch check).
    init(check: @escaping () -> Bool) {
        self.check = check
        self.trusted = check()
    }

    /// Call with the list's current open state whenever it may have changed.
    /// Returns true when the trust value changed.
    @discardableResult
    mutating func update(open: Bool) -> Bool {
        defer { wasOpen = open }
        guard open && !wasOpen else { return false }
        let now = check()
        guard now != trusted else { return false }
        trusted = now
        return true
    }

    /// Re-reads the permission now (a poll tick while the list is open).
    /// Returns true when the trust value changed.
    @discardableResult
    mutating func poll() -> Bool {
        let now = check()
        guard now != trusted else { return false }
        trusted = now
        return true
    }
}

/// Keeps `AccessibilityMonitor` fresh: reads on open, then every `interval` seconds, and only
/// while the list is open (the timer is gone when it closes). It touches the permission state
/// alone; a running Continue's status text is never written from here.
@MainActor
final class AccessibilityWatcher {
    private var monitor: AccessibilityMonitor
    private var open = false
    private var timer: Timer?
    private let interval: TimeInterval
    /// Called after the trust value changes.
    var onChange: (() -> Void)?

    init(interval: TimeInterval = 2, check: @escaping () -> Bool) {
        self.interval = interval
        self.monitor = AccessibilityMonitor(check: check)
    }
    deinit { timer?.invalidate() }

    var trusted: Bool { monitor.trusted }
    var isPolling: Bool { timer != nil }

    /// Call with the list's current open state whenever it may have changed.
    func update(open now: Bool) {
        let changed = monitor.update(open: now)
        if now != open {
            open = now
            timer?.invalidate()
            timer = nil
            if now {
                let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
        }
        if changed { onChange?() }
    }

    /// One poll. Does nothing when the list is closed.
    func tick() {
        guard open else { return }
        if monitor.poll() { onChange?() }
    }
}
