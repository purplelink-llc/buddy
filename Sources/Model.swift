import AppKit
import Foundation
import os

/// Buddy's log: the system log (subsystem llc.purplelink.Buddy) and a small file,
/// ~/Library/Logs/Buddy/buddy.log, for Macs where the system log cannot be read.
/// The file is cut over to buddy.1.log at 512 KB.
enum Log {
    private static let logger = Logger(subsystem: "llc.purplelink.Buddy", category: "Buddy")
    private static let queue = DispatchQueue(label: "llc.purplelink.Buddy.log", qos: .utility)
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Buddy/buddy.log")

    static func note(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        let line = "\(stamp) \(message)\n"
        queue.async { append(line) }
    }

    private static func append(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? Int, size > 512 * 1024 {
            let old = fileURL.deletingLastPathComponent().appendingPathComponent("buddy.1.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: fileURL, to: old)
        }
        if let handle = FileHandle(forWritingAtPath: fileURL.path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: fileURL)
        }
    }
}

enum Mood: Int, Comparable {
    /// `paused`: stopped by a usage limit, waiting for it to reset.
    case idle, paused, done, working, attention

    static func < (a: Mood, b: Mood) -> Bool { a.rawValue < b.rawValue }
}

/// Where a session runs, so a click can jump straight to it.
struct Host: Equatable {
    var bundleID = ""
    /// The Claude app's own id for the chat (local_…), from CLAUDE_CODE_HOST_SESSION_ID.
    var desktopSessionID = ""
    /// The terminal device, e.g. "ttys003", for sessions in Terminal or iTerm2.
    var tty = ""
}

enum PauseReason { case limit, connection }

struct Session: Identifiable {
    let id: String
    var project: String
    var cwd = ""
    var prompt = ""
    var activity = "Ready"
    var mood = Mood.idle
    var attentionText = ""
    /// You have seen the current "needs you" or "finished" state (clicked or hovered).
    var acknowledged = false
    var host = Host()
    var transcriptPath = ""
    var turnStarted: Date?
    var updated = Date()
    /// The Claude app's title for the chat ("Coucou tool installation"), when it has one.
    var title = ""
    var titleChecked = Date.distantPast
    /// Cleared by a click or swipe; comes back when something new happens in the session.
    var hidden = false
    /// When the usage limit that paused this session resets.
    var limitResetsAt: Date?
    /// Found by scanning transcripts (paused before Buddy was listening), not by a live event.
    var fromScan = false
    /// Why a paused session stopped: a usage limit, or a dropped connection.
    var pauseReason = PauseReason.limit
    /// Automatic retries since the connection dropped (capped, so Buddy never loops).
    var retries = 0
    /// Times Auto typed "continue" into this chat for its current limit, and when it last did.
    var continueAttempts = 0
    var lastContinueAttempt: Date?
    /// Auto's last try never reached the chat (screen locked, no Prompt box, another run
    /// busy). Such tries don't count, and unlocking the Mac retries them at once.
    var continueSkipped = false
    /// What the dog acts out while this chat works, its plan's steps, and the helpers seen lately (id: last seen).
    var work = Work.thinking
    var steps = Steps()
    var helpers: [String: Date] = [:]
    /// The start of Claude's last message, once it finished.
    var preview = ""
    /// The last turn took two minutes or more (a bigger celebration).
    var longTurn = false
    /// Which helper asked for you ("" for the chat itself), and since when.
    var waitingAgent = ""
    var waitingSince: Date?
    var process: ClaudeProcess?
    /// The question it waits on, when Buddy can answer it.
    var ask: Ask?
    /// Permission requests it waits on that Buddy can answer, oldest first.
    var approvals: [Approval] = []
    /// The latest tool calls (id: what was called), to tell which one a finished tool was.
    var calls: [(id: String, key: Int)] = []
    /// What it has waited on since it began waiting. `key` is nil for anything but a permission request: that never settles here.
    var waits: [(key: Int?, agent: String, asked: Date)] = []
    /// Makes no sound and never opens the list by itself.
    var muted = false

    var name: String { title.isEmpty ? project : title }
}

/// One Claude Code hook payload, as written by buddy-hook: a header line
/// "bundle id \t desktop session id \t tty \t claude process", then the JSON Claude sent.
struct HookEvent {
    let host: Host
    let process: ClaudeProcess?
    /// Set when the hook that wrote this waits for an answer.
    let ask: Ask?
    let approval: Approval?
    let json: [String: Any]
    let date: Date

    init?(data: Data, date: Date) {
        guard let newline = data.firstIndex(of: 0x0A),
              let obj = try? JSONSerialization.jsonObject(with: data[data.index(after: newline)...]),
              let json = obj as? [String: Any] else { return nil }
        let fields = String(decoding: data[..<newline], as: UTF8.self)
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        func field(_ i: Int) -> String { i < fields.count ? fields[i] : "" }
        host = Host(bundleID: field(0), desktopSessionID: field(1), tty: field(2))
        process = ClaudeProcess(field(3))
        ask = json["tool_name"] as? String == "AskUserQuestion"
            ? Ask(id: field(4), hook: ClaudeProcess(field(5)), input: json["tool_input"] as? [String: Any] ?? [:]) : nil
        approval = json["hook_event_name"] as? String == "PermissionRequest"
            ? Approval(id: field(4), hook: ClaudeProcess(field(5)), agent: json["agent_id"] as? String ?? "",
                       tool: json["tool_name"] as? String ?? "", input: json["tool_input"] as? [String: Any] ?? [:],
                       headline: Store.describe(json["tool_name"] as? String ?? "", json["tool_input"] as? [String: Any] ?? [:]), asked: date) : nil
        self.json = json
        self.date = date
    }

    var name: String { json["hook_event_name"] as? String ?? "" }
    var sessionID: String { json["session_id"] as? String ?? "" }
    /// The helper (subagent) the event happened in, "" for the chat itself.
    var agent: String { json["agent_id"] as? String ?? "" }
    var cwd: String { json["cwd"] as? String ?? "" }
    var tool: String { json["tool_name"] as? String ?? "" }
    var toolUseID: String { json["tool_use_id"] as? String ?? "" }
    var input: [String: Any] { json["tool_input"] as? [String: Any] ?? [:] }
}

@MainActor
final class Store: ObservableObject {
    /// How long the pill stays open on its own when a session needs you, then just the badge.
    static let attentionPeek: TimeInterval = 20
    static let donePeek: TimeInterval = 4
    /// A finished session nobody looked at stops showing its green check after this.
    static let unseenDoneLimit: TimeInterval = 20 * 60

    @Published private(set) var sessions: [String: Session] = [:]
    /// The session the pill has opened itself for, if any.
    @Published private(set) var peek: String?

    private let defaults: UserDefaults
    private let sound: (String) -> Void
    private let now: () -> Date
    private let titles: ChatTitles
    private let processRuns: (ClaudeProcess) -> Bool
    /// True when the Claude app's chat files exist but none can be read (it changed its format):
    /// titles fall back to folder names, and Settings says so.
    @Published private(set) var chatTitlesUnavailable = false
    private var chatCheckRunning = false
    private var peekTask: Task<Void, Never>?
    private var limitTask: Task<Void, Never>?
    /// Called with the sessions still paused a while after the limit reset (manual: false)
    /// or by "Continue now" (manual: true); the app types "continue" into them.
    var onContinue: (([Session], _ manual: Bool) -> Void)?
    /// Called with chats a dropped connection stopped, when it is time to retry them.
    var onRetry: (([Session]) -> Void)?
    /// Called when a live session stops on a connection error (the app may retry soon).
    var onConnectionLost: (() -> Void)?
    /// What the continue run is doing, shown in the limit banner.
    @Published var continueStatus: String?
    /// A few seconds of plain words when a jump to a chat could not reach that chat.
    @Published private(set) var jumpNotice: String?
    private var jumpNoticeTask: Task<Void, Never>?
    private var watchdog: Timer?

    init(defaults: UserDefaults = .standard,
         sound: @escaping (String) -> Void = { NSSound(named: $0)?.play() },
         now: @escaping () -> Date = Date.init,
         titles: ChatTitles = ChatTitles(),
         processRuns: @escaping (ClaudeProcess) -> Bool = { $0.isRunning }) {
        self.processRuns = processRuns
        self.defaults = defaults
        self.sound = sound
        self.now = now
        self.titles = titles
        migrateSoundSetting()
    }

    /// Sound when a chat needs you ("Ping") and when one finishes ("Glass"), set separately.
    var soundForAttention: Bool {
        get { !defaults.bool(forKey: "muteAttention") }
        set { defaults.set(!newValue, forKey: "muteAttention"); objectWillChange.send() }
    }
    var soundForDone: Bool {
        get { !defaults.bool(forKey: "muteDone") }
        set { defaults.set(!newValue, forKey: "muteDone"); objectWillChange.send() }
    }

    /// Plan usage for the row at the top of the list (estimated, or exact when opted in).
    @Published var usage: UsageReading?
    /// Usage habits for the weekly pace, once Buddy has learned 3 weeks of this Mac's hours (Habits.swift).
    @Published var habits: HabitInputs?
    /// The habits file's contents (the week strip, Settings), and the keeper's generation it came from.
    @Published var habitData: HabitData?
    var habitGeneration = 0
    /// Opt-in: one notification a week when the week's pace says it runs out over a day before its reset.
    var warnWeekEarly: Bool {
        get { defaults.bool(forKey: "warnWeekEarly") }
        set { defaults.set(newValue, forKey: "warnWeekEarly"); objectWillChange.send() }
    }
    /// The week (reset hour) the heads-up was last sent for; outside the habits file, so Forget does not re-arm it.
    var warnedWeekReset: Int {
        get { defaults.integer(forKey: "warnedWeekReset") }
        set { defaults.set(newValue, forKey: "warnedWeekReset") }
    }
    /// The Claude app's account and Claude Code's, by their saved names (Accounts.swift).
    @Published var accountTag: AccountTag?
    /// Times of day (minutes after midnight) when the session limit usually hits, from the last four weeks.
    @Published var usualLimitTimes: [Int] = []
    /// Opt-in: a notification an hour before a usual limit time, when the session is already well used.
    var warnUsualLimit: Bool {
        get { defaults.bool(forKey: "warnUsualLimit") }
        set { defaults.set(newValue, forKey: "warnUsualLimit"); objectWillChange.send() }
    }
    /// The usual limit time (as a date, in seconds since 1970) last warned about, so each is sent once.
    var warnedLimitAt: Double {
        get { defaults.double(forKey: "warnedLimitAt") }
        set { defaults.set(newValue, forKey: "warnedLimitAt") }
    }
    /// Deletes the learned habits (Settings > Usage > Forget My Usual Hours…).
    var onForgetHabits: (() -> Void)?
    /// Asks the app to re-read usage now (set by the app delegate).
    var onRefreshUsage: (() -> Void)?

    /// Opt-in: exact usage from Anthropic, using Claude Code's sign-in. Off by default; the
    /// only time Buddy uses the network.
    var exactUsageOn: Bool {
        get { defaults.bool(forKey: "exactUsage") }
        set { defaults.set(newValue, forKey: "exactUsage"); objectWillChange.send(); onRefreshUsage?() }
    }

    /// Which window the notch pill shows (right-click → Show Weekly Usage in the Notch). Week needs exact usage.
    var notchWindow: NotchWindow {
        get { NotchWindow(rawValue: defaults.string(forKey: "notchWindow") ?? "") ?? .session }
        set { defaults.set(newValue.rawValue, forKey: "notchWindow"); objectWillChange.send() }
    }

    /// The window the pill shows now (the session when the week can't be shown).
    var shownUsage: (window: UsageReading.Window, isWeek: Bool)? {
        usage?.shown(notchWindow, limitPaused: !pausedSessions.isEmpty)
    }

    /// Keeps the display awake (so the Mac doesn't idle-lock) while Auto has chats waiting
    /// for a limit to reset. Off by default: the Mac then stays unlocked while you're away.
    var keepAwakeOn: Bool {
        get { defaults.bool(forKey: "keepAwakeForAuto") }
        set { defaults.set(newValue, forKey: "keepAwakeForAuto"); objectWillChange.send() }
    }

    /// True while Auto still has something to do: keep-awake holds the display on for this.
    var autoContinuePending: Bool {
        autoContinueOn && pausedSessions.contains { $0.pauseReason == .limit && autoDue($0) != nil }
    }

    /// Buddy retries chats a dropped connection stopped, once you are back online.
    var retryConnectionsOn: Bool {
        get { !defaults.bool(forKey: "noConnectionRetry") }
        set { defaults.set(!newValue, forKey: "noConnectionRetry"); objectWillChange.send() }
    }

    /// Before 0.4 one "muted" switch silenced both sounds; carry it over once.
    private func migrateSoundSetting() {
        guard defaults.bool(forKey: "muted") else { return }
        defaults.set(true, forKey: "muteAttention")
        defaults.set(true, forKey: "muteDone")
        defaults.removeObject(forKey: "muted")
    }

    /// Buddy's backup for Claude Code's own auto-continue: type "continue" into chats
    /// still paused a few minutes after the limit resets.
    var autoContinueOn: Bool {
        get { defaults.bool(forKey: "autoTypeContinue") }
        set { defaults.set(newValue, forKey: "autoTypeContinue"); objectWillChange.send(); scheduleLimitTimers() }
    }

    /// Sessions in the list: everything not cleared by a click or swipe.
    private var visible: [Session] { sessions.values.filter { !$0.hidden } }

    var ordered: [Session] {
        guard let held = heldOrder else { return ranked }
        // While you point at the list its rows stay put; a new chat joins at the bottom.
        let place = Dictionary(uniqueKeysWithValues: held.enumerated().map { ($1, $0) })
        return ranked.enumerated().sorted {
            (place[$0.element.id] ?? held.count + $0.offset) < (place[$1.element.id] ?? held.count + $1.offset)
        }.map(\.element)
    }

    /// By what needs you most, whatever the list is showing.
    private var ranked: [Session] { visible.sorted { (rank($0), $0.updated) > (rank($1), $1.updated) } }
    private var heldOrder: [String]?

    /// Keeps the rows where they are (the pointer is on the list), or lets them sort again.
    func holdOrder(_ hold: Bool) {
        if hold { if heldOrder == nil { heldOrder = ranked.map(\.id) } } else { heldOrder = nil }
    }

    /// List order by color: orange (needs you), green (finished, waiting on your reply),
    /// blue (working), purple (paused), then idle. Green stays above blue after you have
    /// looked at it: hovering the notch marks it seen, but it still waits on you.
    private func rank(_ s: Session) -> Int {
        switch s.mood {
        case .attention: return 4
        case .done: return 3
        case .working: return 2
        case .paused: return 1
        case .idle: return 0
        }
    }

    var attentionCount: Int { visible.filter { $0.mood == .attention }.count }
    var workingCount: Int { visible.filter { $0.mood == .working }.count }
    var unseenDoneCount: Int { visible.filter { $0.mood == .done && !$0.acknowledged }.count }

    /// Every session paused by a usage limit, including ones cleared from the list.
    var pausedSessions: [Session] { sessions.values.filter { $0.mood == .paused && $0.pauseReason == .limit } }

    /// Chats a dropped connection stopped; Buddy retries them when the network is back.
    var disconnectedSessions: [Session] {
        sessions.values.filter { $0.mood == .paused && $0.pauseReason == .connection }
    }

    /// The reset Buddy is counting down to (one account, so one limit for every chat).
    /// The countdown target: the next reset still to come, or the latest one once all have passed.
    /// Chats paused together can reset at different times, and each is continued at its own.
    var limitResetsAt: Date? {
        let resets = pausedSessions.compactMap(\.limitResetsAt)
        return resets.filter { $0 > now() }.min() ?? resets.max()
    }

    /// Worth showing the collapsed pill for.
    var hasNews: Bool {
        attentionCount + workingCount + unseenDoneCount > 0 || !pausedSessions.isEmpty || !disconnectedSessions.isEmpty
    }

    var overallMood: Mood {
        visible.filter { $0.mood != .done || !$0.acknowledged }.map(\.mood).max() ?? .idle
    }

    /// What the dog acts out: the work of the chat that did something last.
    var currentWork: Work {
        visible.filter { $0.mood == .working }.max { $0.updated < $1.updated }?.work ?? .thinking
    }

    /// When the newest hook event reached Buddy this run (nil until one does), for Settings.
    private(set) var lastEventAt: Date?

    func apply(_ events: [HookEvent]) {
        if let newest = events.map(\.date).max(), newest > (lastEventAt ?? .distantPast) { lastEventAt = newest }
        for e in events { apply(e) }
        expire()
        updateWatchdog()
    }

    private func apply(_ e: HookEvent) {
        guard !e.sessionID.isEmpty else { return }
        if e.name == "SessionEnd" { remove(e.sessionID); return }

        // Replayed events (left in the inbox from before launch) update state quietly.
        let live = now().timeIntervalSince(e.date) < 5
        // The hook trims PostToolUse to a session id, too little to introduce a session.
        if sessions[e.sessionID] == nil, e.name == "PostToolUse" { return }
        var s = sessions[e.sessionID] ?? Session(id: e.sessionID, project: Self.project(e.cwd), cwd: e.cwd)
        s.fromScan = false
        if s.cwd.isEmpty, !e.cwd.isEmpty { s.cwd = e.cwd; s.project = Self.project(e.cwd) }
        if !e.host.bundleID.isEmpty { s.host = e.host }
        if let process = e.process { s.process = process }
        if !e.agent.isEmpty { s.helpers[e.agent] = e.date }
        if let path = e.json["transcript_path"] as? String, !path.isEmpty { s.transcriptPath = path }
        s.updated = e.date
        let before = s.mood

        switch e.name {
        case "UserPromptSubmit":
            s.retries = 0
            // Prompts that are only app-injected <system-reminder> blocks keep the last real one.
            let prompt = Self.oneLine(Self.withoutTags(e.json["prompt"] as? String ?? ""), 60)
            if !prompt.isEmpty { s.prompt = prompt }
            if s.mood != .working { s.steps = Steps(); s.helpers = [:] }
            s.preview = ""
            s.work = .thinking
            if s.mood != .working || s.turnStarted == nil { s.turnStarted = e.date }
            s.activity = "Thinking"
            s.mood = .working
        case "PreToolUse" where e.tool == "AskUserQuestion":
            flag(&s, "Has a question for you", e)
        case "PreToolUse" where e.tool == "ExitPlanMode":
            flag(&s, "Has a plan for you to review", e)
        case "PreToolUse":
            if e.agent.isEmpty { s.steps.note(e.tool, e.input) }
            if !e.toolUseID.isEmpty { s.calls = s.calls.suffix(15) + [(e.toolUseID, Approval.key(e.agent, e.tool, e.input))] }
            // The call a request is about, or one made beside it, can arrive after the request itself.
            if s.approvals.contains(where: { $0.agent == e.agent && e.date.timeIntervalSince($0.asked) < 1.5 }) { break }
            // A helper working on does not mean you have answered the chat, or another helper.
            if s.mood == .attention, !e.agent.isEmpty, s.waitingAgent != e.agent { break }
            s.work = e.agent.isEmpty ? Work(tool: e.tool) : .helpers
            s.activity = Self.describe(e.tool, e.input)
            s.mood = .working
        case "PostToolUse" where !s.approvals.isEmpty && s.calls.contains(where: { $0.id == e.toolUseID }):
            // One of several calls finished. Only the one that was asked about settles its request.
            let key = s.calls.first { $0.id == e.toolUseID }?.key
            if let i = s.approvals.firstIndex(where: { $0.key == key }) { s.approvals.remove(at: i); Self.afterApproval(&s) }
        case "PostToolUse":
            // The tool ran, so whatever was waiting on you has been answered.
            if s.mood == .attention, e.agent.isEmpty || s.waitingAgent == e.agent { s.mood = .working; s.activity = "Thinking"; s.work = .thinking }
        case "PermissionRequest" where e.tool == "AskUserQuestion":
            flag(&s, "Has a question for you", e)
            if let ask = e.ask { s.ask = ask }
        case "PermissionRequest" where e.tool == "ExitPlanMode":
            flag(&s, "Has a plan for you to review", e)
        case "PermissionRequest":
            flag(&s, "Needs your OK: " + Self.describe(e.tool, e.input), e)
            if let approval = e.approval {
                s.approvals.append(approval)
                if let hook = approval.hook { watchHook?(hook) { [weak self] in self?.hookEnded(e.sessionID, approval.id) } }
            }
            if let first = s.approvals.first { s.attentionText = "Needs your OK: " + first.headline }
        case "Notification":
            let kind = e.json["notification_type"] as? String ?? ""
            // idle_prompt repeats "waiting for input" after Stop already said so.
            guard kind != "auth_success", kind != "idle_prompt" else { break }
            if s.mood != .attention {
                flag(&s, Self.oneLine(e.json["message"], 80, fallback: "Needs your attention"), e)
            }
        case "StopFailure" where e.json["error"] as? String == "rate_limit":
            // "You've hit your session limit · resets 3:30pm (America/Chicago)"
            let message = e.json["last_assistant_message"] as? String ?? ""
            s.mood = .paused
            s.pauseReason = .limit
            s.limitResetsAt = ResetTime.parse(message, after: e.date)
            s.activity = "Paused by your usage limit"
            s.turnStarted = nil
            // A new limit starts a new count, unless Buddy typed into this chat moments ago
            // (the limit had not really lifted yet): then the tries keep counting, so Auto
            // can never loop.
            let typedMomentsAgo = s.lastContinueAttempt.map { e.date.timeIntervalSince($0) < 15 * 60 } ?? false
            if !typedMomentsAgo {
                s.continueAttempts = 0
                s.lastContinueAttempt = nil
            }
            if live {
                Log.note("limit paused \(s.name), resets \(s.limitResetsAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? "at an unknown time")")
            }
        case "StopFailure" where Self.isConnectionError(e.json["error"] as? String,
                                                        e.json["last_assistant_message"] as? String ?? ""):
            // "Can't reach the API server", "Connection lost mid-response", "went to sleep"
            s.mood = .paused
            s.pauseReason = .connection
            s.activity = Self.connectionLostText
            s.turnStarted = nil
        case "StopFailure":
            let error = (e.json["error"] as? String ?? "error").replacingOccurrences(of: "_", with: " ")
            flag(&s, "Stopped by an API error (\(error))", e)
            s.turnStarted = nil
        case "Stop":
            s.mood = .done
            s.acknowledged = false
            s.activity = s.turnStarted.map { "Finished in \(Self.duration(e.date.timeIntervalSince($0)))" } ?? "Finished"
            s.preview = Preview.plain(e.json["last_assistant_message"] as? String ?? "")
            s.longTurn = s.turnStarted.map { e.date.timeIntervalSince($0) >= 120 } ?? false
            s.helpers = [:]
            s.turnStarted = nil
        default:
            break
        }

        // Something new brings a cleared session back.
        if e.name == "UserPromptSubmit" || (s.mood != before && (s.mood == .attention || s.mood == .done)) {
            s.hidden = false
        }
        refreshTitle(&s, soon: ["SessionStart", "UserPromptSubmit", "Stop"].contains(e.name))

        if s.mood != .paused { s.limitResetsAt = nil }
        if s.mood != .attention { s.waitingSince = nil; s.ask = nil; s.approvals = [] }

        number(s.id)
        // Claude leaves the hook waiting when you answer in the chat, so let it go.
        if let old = sessions[s.id]?.ask, !old.sent, old.id != s.ask?.id { onAnswerElsewhere?(old.id) }
        for old in sessions[s.id]?.approvals ?? [] where !old.sent && !s.approvals.contains(where: { $0.id == old.id }) { onAnswerElsewhere?(old.id) }
        sessions[s.id] = s
        if live, s.mood == .paused, s.pauseReason == .connection, before != .paused {
            onConnectionLost?()  // after saving, so the app sees this chat as stopped
        }
        if peek == s.id, s.mood != before { endPeek() }
        if s.mood == .paused || before == .paused { scheduleLimitTimers() }
        guard live, s.mood != before else { return }
        if s.mood == .attention {
            let hush = isQuiet || s.muted
            if soundForAttention, !hush { sound("Ping") }
            if !hush { startPeek(s.id, for: Self.attentionPeek) }
            if !s.muted { nudge += 1; scheduleReminders() }
        }
        if s.mood == .done {
            let hush = isQuiet || s.muted
            if soundForDone, !hush { sound("Glass") }
            if !hush { startPeek(s.id, for: Self.donePeek) }
            celebration = Celebration(count: celebration.count + 1, big: s.longTurn)
        }
    }

    /// The app names a chat after its first turn and may rename it, so look again at turn
    /// boundaries (at most every few seconds) and otherwise only while there is no title.
    private func refreshTitle(_ s: inout Session, soon: Bool) {
        guard !s.host.desktopSessionID.isEmpty, soon || s.title.isEmpty,
              now().timeIntervalSince(s.titleChecked) > (soon ? 3 : 20) else { return }
        s.titleChecked = now()
        if let title = titles.title(for: s.host.desktopSessionID) { s.title = title }
        else { refreshChatFilesHealthInBackground() }
    }

    /// Looks at the chat files again (Settings opening, a chat with no title) and keeps
    /// `chatTitlesUnavailable` current. The log line is written once per launch.
    func refreshChatFilesHealth() {
        let broken = titles.filesUnreadable()
        if broken != chatTitlesUnavailable { chatTitlesUnavailable = broken }
    }

    /// Same check, but the files are read on `queue` and the result is published here on the
    /// main thread. One check at a time; a request made while one is running is dropped.
    /// `done` runs on the main thread after the state is updated.
    func refreshChatFilesHealthInBackground(queue: DispatchQueue = DispatchQueue(label: "llc.purplelink.Buddy.chat-health", qos: .utility),
                                            done: (@MainActor (Bool) -> Void)? = nil) {
        guard !chatCheckRunning else { return }
        chatCheckRunning = true
        let titles = titles
        queue.async { [weak self] in
            let broken = titles.filesUnreadable()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.chatCheckRunning = false
                    if broken != self.chatTitlesUnavailable { self.chatTitlesUnavailable = broken }
                    done?(broken)
                }
            }
        }
    }

    /// Runs once from the launch path, so Settings and the log reflect a broken chat file
    /// before anyone opens Settings. Writes one log line with the result.
    func checkChatFilesAtLaunch(queue: DispatchQueue = DispatchQueue(label: "llc.purplelink.Buddy.chat-health", qos: .utility),
                                log: @escaping (String) -> Void = { Log.note($0) },
                                done: (@MainActor (Bool) -> Void)? = nil) {
        refreshChatFilesHealthInBackground(queue: queue) { broken in
            log("launch chat-file check: \(broken ? "chat titles unavailable (notice shown)" : "ok")")
            done?(broken)
        }
    }

    private func flag(_ s: inout Session, _ text: String, _ e: HookEvent) {
        if s.mood != .attention { s.acknowledged = false; s.waitingSince = e.date; s.waits = [] }
        let permission = e.name == "PermissionRequest" && e.tool != "AskUserQuestion" && e.tool != "ExitPlanMode"
        s.waits.append((permission ? Approval.key(e.agent, e.tool, e.input) : nil, e.agent, e.date))
        s.waitingAgent = e.agent
        s.mood = .attention
        s.attentionText = text
    }

    // MARK: - Answering a question

    /// Hands a finished reply to the waiting hook (set by the app delegate); false when it was too late.
    var onAnswer: ((Data, String) async -> Bool)?
    /// The question was settled in the chat: lets the waiting hook end (set by the app delegate).
    var onAnswerElsewhere: ((String) -> Void)?

    /// The question to show under a chat. None while details are hidden.
    func question(_ s: Session) -> (ask: Ask, question: Ask.Question)? {
        guard !hideDetails, s.mood == .attention, let ask = s.ask, !ask.sent, let q = ask.current else { return nil }
        return (ask, q)
    }

    func answer(_ id: String, _ text: String) {
        guard var ask = sessions[id]?.ask, !ask.sent else { return }
        ask.answer(text)
        defer { sessions[id]?.ask = ask }
        guard let reply = ask.reply else { return }
        ask.sent = true
        sessions[id]?.attentionText = "Sending your answer"
        let askID = ask.id
        Task { [weak self] in
            let taken = await self?.onAnswer?(reply, askID) ?? false
            guard let self, self.sessions[id]?.ask?.id == askID else { return }  // Claude has already moved on
            self.sessions[id]?.ask = nil
            if taken {
                self.sessions[id]?.mood = .working
                self.sessions[id]?.waitingSince = nil
                self.sessions[id]?.activity = "Thinking"
            } else {
                self.sessions[id]?.attentionText = "Buddy's answer didn't arrive. Click to answer in the chat"
            }
        }
    }

    func answerBack(_ id: String) { sessions[id]?.ask?.back() }

    /// Nothing works, waits, is paused or has unseen news, and nothing has happened for a while: a restart loses nothing.
    func restingFor(_ seconds: TimeInterval) -> Bool {
        !sessions.values.contains { $0.mood >= .working || $0.mood == .paused || ($0.mood == .done && !$0.acknowledged && !$0.hidden) }
            && now().timeIntervalSince(lastEventAt ?? .distantPast) >= seconds
    }

    // MARK: - Answering a permission request

    /// Calls back when a waiting hook ends (set by the app delegate).
    var watchHook: ((ClaudeProcess, @escaping @MainActor () -> Void) -> Void)?

    /// The request to review under a chat. None while details are hidden.
    func approval(_ s: Session) -> Approval? {
        guard !hideDetails, s.mood == .attention, let first = s.approvals.first, !first.sent else { return nil }
        return first
    }

    /// Answers the request that was on screen, never a newer one.
    func decide(_ id: String, _ approvalID: String, allow: Bool) {
        guard let s = sessions[id], let approval = approval(s), approval.id == approvalID, approval.fits || !allow else { return }
        sessions[id]?.approvals[0].sent = true
        sessions[id]?.attentionText = "Sending your answer"
        Task { [weak self] in
            let taken = await self?.onAnswer?(Approval.reply(allow: allow), approvalID) ?? false
            guard let self, var s = self.sessions[id], let i = s.approvals.firstIndex(where: { $0.id == approvalID }) else { return }
            s.approvals.remove(at: i)
            Self.afterApproval(&s)
            if !taken, s.approvals.isEmpty {
                s.mood = .attention
                s.attentionText = "Buddy's answer didn't arrive. Click to answer in the chat"
            }
            self.sessions[id] = s
        }
    }

    /// Claude Code (2.1.358) ends the hook on Escape, and on a plain No to the chat's own request; not on Yes, on No with an
    /// instruction or on No to a helper (see `settleAnswered`). After the hook's time limit the prompt is still open.
    /// (Seen for permission requests; questions have their own path.)
    private func hookEnded(_ id: String, _ approvalID: String) {
        guard var s = sessions[id], let i = s.approvals.firstIndex(where: { $0.id == approvalID }), !s.approvals[i].sent else { return }
        let timedOut = now().timeIntervalSince(s.approvals[i].asked) > TimeInterval(HookSetup.answerTimeout - 30)
        s.approvals.remove(at: i)
        if !timedOut { Self.afterApproval(&s) }
        sessions[id] = s
        if peek == id, s.mood != .attention { endPeek() }
    }

    /// A Yes sends nothing until the command is over, and a No with an instruction, a No to a helper and a failed command
    /// send no event Buddy hears. Claude Code writes them to the transcript. Drops the requests it shows as answered.
    private static func settleAnswered(_ s: inout Session) -> Bool {
        let open = s.waits.filter { wait in
            guard let key = wait.key, let call = s.calls.last(where: { $0.key == key }) else { return true }
            return !Transcript.wasAnswered(call.id, at: s.transcriptPath, agent: wait.agent, since: wait.asked)
        }
        guard open.count < s.waits.count else { return false }
        let settled = Set(s.waits.compactMap(\.key)).subtracting(open.compactMap(\.key))
        s.approvals.removeAll { !$0.sent && settled.contains($0.key) }
        s.waits = open
        if !s.approvals.isEmpty || open.isEmpty { afterApproval(&s) } else { s.waitingAgent = open[open.count - 1].agent }
        return true
    }

    /// On to the next request, or back to work.
    private static func afterApproval(_ s: inout Session) {
        if let next = s.approvals.first {
            s.attentionText = "Needs your OK: " + next.headline
            s.waitingAgent = next.agent
        } else {
            s.mood = .working
            s.work = .thinking
            s.activity = "Thinking"
            s.waitingSince = nil
        }
    }

    // MARK: - Quiet, private and muted

    /// Goes up when a chat needs you, and again at 1, 5 and 15 minutes: the dog taps and the outline lights once.
    @Published private(set) var nudge = 0
    static let reminders: [TimeInterval] = [60, 300, 900]
    private var reminderTask: Task<Void, Never>?

    struct Celebration: Equatable { var count = 0, big = false }
    /// Changes when a chat finishes.
    @Published private(set) var celebration = Celebration()

    private func scheduleReminders() {
        reminderTask?.cancel()
        reminderTask = Task { [weak self] in
            var passed: TimeInterval = 0
            for at in Self.reminders {
                try? await Task.sleep(for: .seconds(at - passed))
                passed = at
                guard !Task.isCancelled, let self, self.remind() else { return }
            }
        }
    }

    /// One reminder, without sound and without opening the list. False once nothing waits any more.
    @discardableResult func remind() -> Bool {
        guard visible.contains(where: { $0.mood == .attention && !$0.muted }) else { return false }
        if !isQuiet { nudge += 1 }
        return true
    }

    /// No sounds and no opening by itself until then. The colors and counts stay.
    var quietUntil: Date? {
        get { (defaults.object(forKey: "quietUntil") as? Date).flatMap { $0 > now() ? $0 : nil } }
        set { defaults.set(newValue, forKey: "quietUntil"); objectWillChange.send() }
    }
    /// Also be quiet while the microphone is in use, which is most calls.
    var quietOnCalls: Bool {
        get { defaults.bool(forKey: "quietOnCalls") }
        set { defaults.set(newValue, forKey: "quietOnCalls"); objectWillChange.send() }
    }
    /// Asked only when an event arrives (set by the app delegate).
    var microphoneInUse: () -> Bool = { false }
    var isQuiet: Bool { quietUntil != nil || (quietOnCalls && microphoneInUse()) }

    func toggleMute(_ id: String) { sessions[id]?.muted.toggle() }

    /// Hides project names, chat titles, commands and answers, for a shared screen.
    var hideDetails: Bool {
        get { defaults.bool(forKey: "hideDetails") }
        set { defaults.set(newValue, forKey: "hideDetails"); objectWillChange.send() }
    }
    private var numbers: [String: Int] = [:]
    private func number(_ id: String) {
        if numbers[id] == nil { numbers[id] = (numbers.values.max() ?? 0) + 1 }
    }

    /// What the list says about a chat.
    struct RowText: Equatable { var name = "", prompt = "", status = "", preview = "", steps: String? }

    func text(for s: Session) -> RowText {
        let helpers = s.mood == .working ? s.helpers.values.filter { now().timeIntervalSince($0) < Self.helperQuiet }.count : 0
        let counts = [s.mood >= .working ? s.steps.text : nil, helpers > 0 ? "\(helpers) helper\(helpers == 1 ? "" : "s")" : nil]
            .compactMap { $0 }
        let steps = counts.isEmpty ? nil : counts.joined(separator: " · ")
        guard hideDetails else {
            return RowText(name: s.name, prompt: s.prompt, status: s.mood == .attention ? s.attentionText : s.activity,
                           preview: s.mood == .done ? s.preview : "", steps: steps)
        }
        let status: String
        switch s.mood {
        case .attention: status = "Needs you"
        case .working: status = "Working"
        default: status = s.activity  // "Finished in 3m", "Paused by your usage limit": nothing private
        }
        return RowText(name: "Chat \(numbers[s.id] ?? 0)", status: status, steps: steps)
    }
    /// A helper that has used no tool for this long is no longer counted.
    static let helperQuiet: TimeInterval = 120

    private func startPeek(_ id: String, for seconds: TimeInterval) {
        peek = id
        peekTask?.cancel()
        peekTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.peek = nil
        }
    }

    private func endPeek() {
        peekTask?.cancel()
        peek = nil
    }


    private func remove(_ id: String) {
        sessions[id] = nil
        if peek == id { endPeek() }
    }

    /// Drop sessions that went quiet (closed terminals never send SessionEnd) and let
    /// old unseen finishes stop asking for attention.
    func expire() {
        let now = now()
        sessions = sessions.filter { _, s in
            let quiet = now.timeIntervalSince(s.updated)
            switch s.mood {
            case .working, .attention: return quiet < 2 * 3600
            case .done, .idle: return quiet < 45 * 60
            // Kept until well after the reset, so it can still be continued.
            // Kept as long as the scan looks back, so old pauses can still be continued.
            case .paused: return quiet < PausedScan.lookBack || (s.limitResetsAt ?? .distantPast) > now
            }
        }
        for (id, s) in sessions where s.mood == .done && !s.acknowledged
            && now.timeIntervalSince(s.updated) > Self.unseenDoneLimit {
            sessions[id]?.acknowledged = true
        }
    }

    // MARK: - Stuck sessions

    /// Esc sends no Stop event, so a busy session that goes quiet gets its transcript checked.
    /// Runs only while some session is working or waiting.
    private func updateWatchdog() {
        let needed = sessions.values.contains { $0.mood >= .working }
        if needed, watchdog == nil {
            let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkQuietSessions() }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            watchdog = timer
        } else if !needed {
            watchdog?.invalidate()
            watchdog = nil
        }
    }

    func checkQuietSessions() {
        let now = now()
        for s in sessions.values {
            // Pressing Escape in the chat ends the hook without a word.
            if let ask = s.ask, !ask.sent, let hook = ask.hook, !processRuns(hook) { sessions[s.id]?.ask = nil }
        }
        for var s in sessions.values where s.mood == .attention {
            let before = s.approvals
            guard Self.settleAnswered(&s) else { continue }
            for old in before where !old.sent && !s.approvals.contains(where: { $0.id == old.id }) { onAnswerElsewhere?(old.id) }
            sessions[s.id] = s
            if peek == s.id, s.mood != .attention { endPeek() }
        }
        for var s in sessions.values where s.mood >= .working && now.timeIntervalSince(s.updated) > 10 {
            if Transcript.wasInterrupted(at: s.transcriptPath) {
                s.activity = "Interrupted"
            } else if let process = s.process, !processRuns(process) {
                s.activity = "Closed before it finished"
            } else if s.mood == .working,
                      now.timeIntervalSince(max(s.updated, Transcript.modified(s.transcriptPath) ?? s.updated)) > 30 * 60 {
                s.activity = "No activity for 30 min"
            } else {
                continue
            }
            s.mood = .idle
            s.turnStarted = nil
            s.acknowledged = true
            sessions[s.id] = s
            if peek == s.id { endPeek() }
        }
        updateWatchdog()
    }

    // MARK: - Actions

    /// Hovering the pill counts as having seen what finished.
    func markFinishedSeen() {
        for (id, s) in sessions where s.mood == .done && !s.acknowledged {
            sessions[id]?.acknowledged = true
        }
    }

    func clearFinished() {
        sessions = sessions.filter { $0.value.mood >= .working || $0.value.mood == .paused }
    }

    /// Clears a session from the list until something new happens in it.
    func dismiss(_ id: String) {
        guard sessions[id] != nil else { return }
        sessions[id]?.hidden = true
        sessions[id]?.acknowledged = true
        if peek == id { endPeek() }
    }

    /// Jump to the session's chat or terminal tab, and clear it from the list.
    func open(_ id: String) {
        guard let s = sessions[id] else { return }
        dismiss(id)
        Jump.target(host: s.host, cwd: s.cwd).perform { [weak self] outcome in
            self?.showJumpNotice(outcome.message)
        }
    }

    static let jumpNoticeSeconds: Double = 5

    func clearJumpNotice() {
        jumpNoticeTask?.cancel()
        jumpNotice = nil
    }

    func showJumpNotice(_ text: String?) {
        guard let text else { return }
        jumpNotice = text
        jumpNoticeTask?.cancel()
        jumpNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.jumpNoticeSeconds))
            if !Task.isCancelled { self?.jumpNotice = nil }
        }
    }

    // MARK: - Usage limits

    /// How long after a chat's own reset Auto types "continue". Claude Code's built-in
    /// auto-continue never resumed a Claude app chat in the transcripts checked on
    /// 2026-10-20, so those get one grace minute. Terminal sessions, where the built-in can
    /// act (1 to 5 minutes after the reset), get six.
    nonisolated static func continueDelay(for host: Host) -> TimeInterval {
        host.bundleID == Jump.claudeApp ? 60 : 6 * 60
    }
    /// Try again if a chat is still paused this long after Auto typed into it.
    static let continueRetryGap: TimeInterval = 3 * 60
    static let maxContinueAttempts = 3
    /// Auto leaves alone chats whose limit reset longer ago than this (likely abandoned).
    static let autoContinueWindow: TimeInterval = 12 * 3600

    /// Chats you told Auto-continue to leave alone (kept across launches, the newest 200).
    private var leftOut: [String] {
        get { defaults.stringArray(forKey: "autoContinueLeftOut") ?? [] }
        set { defaults.set(Array(newValue.suffix(200)), forKey: "autoContinueLeftOut") }
    }
    func isLeftOut(_ id: String) -> Bool { leftOut.contains(id) }
    func toggleLeftOut(_ id: String) {
        leftOut = isLeftOut(id) ? leftOut.filter { $0 != id } : leftOut + [id]
        objectWillChange.send()
        scheduleLimitTimers()
    }

    /// When Auto should next act on this chat, or nil when it should not.
    func autoDue(_ s: Session) -> Date? {
        guard !isLeftOut(s.id) else { return nil }
        guard let reset = s.limitResetsAt, s.continueAttempts < Self.maxContinueAttempts else { return nil }
        let first = reset.addingTimeInterval(Self.continueDelay(for: s.host))
        guard now().timeIntervalSince(first) < Self.autoContinueWindow else { return nil }
        guard let last = s.lastContinueAttempt else { return first }
        return max(first, last.addingTimeInterval(Self.continueRetryGap))
    }

    /// When Auto will next type "continue", if it is on.
    var autoContinueAt: Date? {
        guard autoContinueOn else { return nil }
        return pausedSessions.compactMap(autoDue).min()
    }

    /// Some paused chat's limit has reset (Continue now can act on it).
    var limitHasReset: Bool { pausedSessions.contains { ($0.limitResetsAt ?? .distantPast) <= now() } }

    /// Wakes at the next reset (to refresh the banner) or the next Auto action, whichever
    /// comes first, acts, and schedules itself again.
    private func scheduleLimitTimers() {
        limitTask?.cancel()
        let now = now()
        var wakes = pausedSessions.compactMap(\.limitResetsAt).filter { $0 > now }
        if let due = autoContinueAt { wakes.append(due) }
        guard let next = wakes.min() else { return }
        limitTask = Task { [weak self] in
            let wait = next.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self else { return }
            self.objectWillChange.send()
            self.runAutoContinue()
            self.scheduleLimitTimers()
        }
    }

    /// Hands Auto the paused chats that are due (their own reset has passed, or a retry is
    /// due) and counts the attempt. Called by the timer; tests call it directly.
    func runAutoContinue() {
        guard autoContinueOn else { return }
        let now = now()
        var due: [Session] = []
        for var s in pausedSessions {
            guard let at = autoDue(s), at <= now else { continue }
            s.continueAttempts += 1
            s.lastContinueAttempt = now
            sessions[s.id] = s
            due.append(s)
        }
        guard !due.isEmpty else { return }
        Log.note("auto-continue due: " + due.map { "\($0.name) (try \($0.continueAttempts))" }.joined(separator: ", "))
        onContinue?(due, false)
    }

    /// Merges a transcript scan: adds chats paused before Buddy was listening, and drops
    /// scanned pauses that are no longer paused (continued or archived). Anything Buddy has
    /// heard about live is left alone.
    func adoptScan(_ found: [Session]) {
        let ids = Set(found.map(\.id))
        for (id, s) in sessions where s.fromScan && !ids.contains(id) {
            sessions[id] = nil
        }
        for f in found where sessions[f.id] == nil || sessions[f.id]?.fromScan == true {
            var adopted = f
            if let old = sessions[f.id] {
                adopted.hidden = old.hidden
                // A rescan of the same pause keeps Auto's count, so retries stay capped.
                if old.limitResetsAt == f.limitResetsAt {
                    adopted.continueAttempts = old.continueAttempts
                    adopted.lastContinueAttempt = old.lastContinueAttempt
                }
            } else if f.mood == .paused, f.pauseReason == .limit {
                Log.note("found paused chat \(f.name), resets \(f.limitResetsAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "at an unknown time")")
            }
            number(f.id)
            sessions[f.id] = adopted
        }
        expire()
        scheduleLimitTimers()
    }

    static let maxRetries = 3
    nonisolated static let connectionLostText = "Connection lost · retrying when you're back online"

    /// A server_error (or unknown error) whose message says the network dropped, as
    /// Claude Code words it: "Can't reach the API server ... (ENOTFOUND)", "Connection lost
    /// mid-response", "Your computer went to sleep mid-response".
    nonisolated static func isConnectionError(_ error: String?, _ message: String) -> Bool {
        guard error == "server_error" || error == "unknown" || error == nil else { return false }
        let pattern = #"(?i)can'?t reach|cannot reach|connection (lost|reset|refused|closed|error|went idle)|went to sleep|network|internet|offline|ENOTFOUND|ECONNRESET|ECONNREFUSED|ETIMEDOUT|EAI_AGAIN|socket hang up|timed out"#
        return message.range(of: pattern, options: .regularExpression) != nil
    }

    /// Hands chats a dropped connection stopped to the app to retry. `fresh` (the network
    /// came back, or the Mac woke) restarts the attempt count; otherwise each chat gets at
    /// most `maxRetries` tries.
    func retryDisconnected(fresh: Bool) {
        guard retryConnectionsOn else { return }
        var due: [Session] = []
        for var s in disconnectedSessions {
            if fresh { s.retries = 0 }
            guard s.retries < Self.maxRetries else { continue }
            s.retries += 1
            sessions[s.id] = s
            due.append(s)
        }
        if !due.isEmpty { onRetry?(due) }
    }

    /// The typer could not reach this chat (locked screen, no Prompt box, busy): the try
    /// doesn't count against Auto's three, and the next one comes after the usual gap.
    func continueSkipped(_ id: String) {
        guard var s = sessions[id], s.mood == .paused, s.pauseReason == .limit else { return }
        s.continueAttempts = max(0, s.continueAttempts - 1)
        s.continueSkipped = true
        sessions[id] = s
        scheduleLimitTimers()
    }

    /// The Mac was just unlocked: chats whose last try was skipped are due again now.
    func screenUnlocked() {
        var any = false
        for (id, var s) in sessions where s.continueSkipped && s.mood == .paused {
            s.continueSkipped = false
            s.lastContinueAttempt = nil
            sessions[id] = s
            any = true
        }
        guard any else { return }
        Log.note("Mac unlocked: retrying chats Auto could not reach")
        runAutoContinue()
        scheduleLimitTimers()
    }

    /// Hands every still-paused session to the typer ("Continue now", or the timer).
    func continuePaused(manual: Bool = true) {
        let paused = pausedSessions
        if !paused.isEmpty { onContinue?(paused, manual) }
    }

    /// Clicking the pill itself goes to whatever matters most.
    func openTop() {
        if let top = ranked.first { open(top.id) }
    }

    /// What the keyboard shortcut opens: the chat that has waited longest, else the newest finished one, else nothing.
    var nextUp: Session? {
        let waiting = visible.filter { $0.mood == .attention }
        return waiting.min { ($0.waitingSince ?? $0.updated) < ($1.waitingSince ?? $1.updated) }
            ?? visible.filter { $0.mood == .done }.max { $0.updated < $1.updated }
    }

    // MARK: - Wording

    /// "Acme", or "Acme › login-fix" for a git worktree session.
    nonisolated static func project(_ cwd: String) -> String {
        let parts = cwd.split(separator: "/").map(String.init)
        if let i = parts.lastIndex(of: "worktrees"), i >= 2, parts[i - 1] == ".claude", i + 1 < parts.count {
            return "\(parts[i - 2]) › \(parts[i + 1])"
        }
        if let i = parts.lastIndex(of: "_worktrees"), i + 2 < parts.count {
            return "\(parts[i + 1]) › \(parts[i + 2])"
        }
        return parts.last ?? "Claude"
    }

    /// The collapsed pill's countdown: "1h 14m" for an hour or more, "14:25" under an hour.
    nonisolated static func shortCountdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        if s >= 3600 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    nonisolated static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// Drops <tag>…</tag> blocks (system reminders, pasted content) from a prompt.
    nonisolated static func withoutTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"<([A-Za-z_-]+)[^>]*>[\s\S]*?</\1>"#, with: " ",
                                  options: .regularExpression)
    }

    nonisolated static func oneLine(_ value: Any?, _ limit: Int, fallback: String = "") -> String {
        let text = (value as? String ?? "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if text.isEmpty { return fallback }
        return text.count > limit ? text.prefix(limit - 1) + "…" : text
    }

    nonisolated static func describe(_ tool: String, _ input: [String: Any]) -> String {
        func str(_ key: String) -> String { input[key] as? String ?? "" }
        func file(_ key: String = "file_path") -> String { (str(key) as NSString).lastPathComponent }

        switch tool {
        case "Bash":
            let what = oneLine(input["description"], 60)
            return what.isEmpty ? "Running " + oneLine(input["command"], 50) : what
        case "Read": return "Reading \(file())"
        case "Edit", "MultiEdit": return "Editing \(file())"
        case "Write": return "Writing \(file())"
        case "NotebookEdit": return "Editing \(file("notebook_path"))"
        case "Grep": return "Searching for “\(oneLine(input["pattern"], 30))”"
        case "Glob": return "Looking for \(oneLine(input["pattern"], 30))"
        case "WebFetch": return "Reading \(URL(string: str("url"))?.host() ?? "a web page")"
        case "WebSearch": return "Searching the web for “\(oneLine(input["query"], 30))”"
        case "Task", "Agent": return "Delegating: " + oneLine(input["description"], 45, fallback: "a subtask")
        case "TodoWrite", "mcp__ccd_turn__update_plan": return "Updating its plan"
        case "Skill": return "Using the \(str("skill")) skill"
        default:
            // mcp__server__do_thing → "Using do thing"
            let short = tool.components(separatedBy: "__").last ?? tool
            return "Using " + short.replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// Reads only the end of a session transcript, to spot an interrupt or a usage-limit pause.
enum Transcript {
    static let marker = "[Request interrupted by user"

    static func modified(_ path: String) -> Date? {
        guard !path.isEmpty else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// True when the newest real entry is the interrupt marker Claude Code writes after Esc
    /// (bookkeeping lines may follow it; a newer assistant message means Claude went on).
    static func wasInterrupted(at path: String, tailBytes: UInt64 = 64 * 1024) -> Bool {
        guard !path.isEmpty, let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return false }
        let start = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return false }

        var lines = data.split(separator: 0x0A)
        if start > 0, !lines.isEmpty { lines.removeFirst() }  // partial line
        for line in lines.reversed() {
            let text = String(decoding: line, as: UTF8.self)
            let mentionsAssistant = text.contains("\"type\":\"assistant\"")
            let mentionsMarker = text.contains(marker)
            guard mentionsAssistant || mentionsMarker,
                  let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            let type = entry["type"] as? String
            if type == "assistant" { return false }
            if type == "user", isMarker(entry) { return true }
        }
        return false
    }

    /// True when the transcript (a helper has its own, beside the chat's) says, after `since`, that the call started
    /// (Claude Code 2.1.358 writes that for a command once you say yes) or has a result. Neither is there while you are asked.
    static func wasAnswered(_ call: String, at path: String, agent: String, since: Date, tailBytes: UInt64 = 256 * 1024) -> Bool {
        guard !path.isEmpty, !call.isEmpty, agent.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return false }
        let file = agent.isEmpty ? path : (path as NSString).deletingPathExtension + "/subagents/agent-\(agent).jsonl"
        guard let handle = FileHandle(forReadingAtPath: file) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return false }
        try? handle.seek(toOffset: size > tailBytes ? size - tailBytes : 0)
        guard let data = try? handle.readToEnd() else { return false }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in data.split(separator: 0x0A).reversed() {
            guard String(decoding: line, as: UTF8.self).contains(call),
                  let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  isAnswer(entry, to: call),
                  let written = (entry["timestamp"] as? String).flatMap(format.date(from:)) else { continue }
            return written >= since
        }
        return false
    }

    private static func isAnswer(_ entry: [String: Any], to call: String) -> Bool {
        switch entry["type"] as? String {
        case "call-started": return entry["toolUseId"] as? String == call
        case "user":
            let content = (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return content.contains { $0["type"] as? String == "tool_result" && $0["tool_use_id"] as? String == call }
        default: return false
        }
    }

    /// The error, its message and its time, when the newest real entry is a usage-limit error
    /// or a dropped-connection error (bookkeeping such as cost-state may follow it; a newer
    /// message means the chat moved on).
    static func stoppedEntry(at path: String, tailBytes: UInt64 = 64 * 1024) -> (error: String, message: String, date: Date)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        var lines = data.split(separator: 0x0A)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        for line in lines.reversed() {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let type = entry["type"] as? String, type == "user" || type == "assistant",
                  entry["isMeta"] as? Bool != true else { continue }
            guard type == "assistant", entry["isApiErrorMessage"] as? Bool == true,
                  let error = entry["error"] as? String else { return nil }
            let parts = (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
            guard error == "rate_limit" || Store.isConnectionError(error, text) else { return nil }
            let date = (entry["timestamp"] as? String).flatMap(parseTimestamp) ?? Date()
            return (error, text, date)
        }
        return nil
    }

    private static func parseTimestamp(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    private static func isMarker(_ entry: [String: Any]) -> Bool {
        let content = (entry["message"] as? [String: Any])?["content"]
        if let text = content as? String { return text.hasPrefix(marker) }
        if let parts = content as? [[String: Any]], parts.count == 1 {
            return (parts[0]["text"] as? String)?.hasPrefix(marker) == true
        }
        return false
    }
}

/// Reads chat titles from the Claude app's per-chat files. Only the first 16 KB is read: the
/// title sits in the first few KB, and the rest of the file is a large tool list.
/// `filesUnreadable()` may run on a background queue (it touches only lock-guarded state);
/// `title(for:)` and its path cache are main-thread only; the parse cache is lock-guarded because
/// both entry points share it.
final class ChatTitles: @unchecked Sendable {
    let root: URL
    private var paths: [String: URL] = [:]
    private var loggedUnreadable = false
    private let logLock = NSLock()
    private let note: (String) -> Void
    private let recheckDelay: TimeInterval
    private let now: () -> Date
    private let waiter: (TimeInterval) -> Void
    private let parseLimit: Int

    /// A chat file changed within this many seconds may be caught mid-save.
    static let midSaveWindow: TimeInterval = 3
    /// How long to wait before looking again at a recently changed file that failed the check.
    static let midSaveRecheckDelay: TimeInterval = 1

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true),
         note: @escaping (String) -> Void = { Log.note($0) },
         recheckDelay: TimeInterval = ChatTitles.midSaveRecheckDelay,
         now: @escaping () -> Date = { Date() },
         waiter: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
         parseLimit: Int = ChatTitles.maxParseBytes) {
        self.parseLimit = parseLimit
        self.root = root
        self.note = note
        self.recheckDelay = recheckDelay
        self.now = now
        self.waiter = waiter
    }

    /// True when chat files exist but none is usable. A file is healthy when it is a JSON object:
    /// a title missing from the first 16 KB, or absent altogether, is normal (new chats, long
    /// tool lists first). Only files that do not parse as an object trip the notice. No files at
    /// all is normal (no notice); one healthy file is enough. Logs the first time this is true.
    func filesUnreadable() -> Bool {
        let files = allFiles()
        guard !files.isEmpty else { return false }
        let failed = files.filter { !Self.isHealthy($0, using: self) }
        if failed.count < files.count { return false }
        // A file saved in the last few seconds may be caught mid-write: look at those once more
        // after a short pause. Older failures are unreadable at once. This sleeps, so it runs
        // only off the main thread in the app.
        let recent = failed.filter { url in
            guard let m = Self.stat(url)?.mtime else { return false }
            return now().timeIntervalSince(m) < Self.midSaveWindow
        }
        if !recent.isEmpty {
            self.waiter(recheckDelay)
            if recent.contains(where: { Self.isHealthy($0, using: self) }) { return false }
        }
        logLock.lock()
        let first = !loggedUnreadable
        loggedUnreadable = true
        logLock.unlock()
        if first {
            note("chat titles unavailable: found \(files.count) Claude app chat files but could not read any (the Claude app may have changed its files)")
        }
        return true
    }

    /// Files above this size are not parsed in full; they use the cheap start and end check.
    static let maxParseBytes = 4 * 1024 * 1024

    /// Cheap shape check without a parse: the file starts with { and ends with } (ignoring
    /// whitespace). Reads only the last 4 KB. A file cut off mid-write starts like an object but
    /// does not end like one.
    private static func looksLikeObject(_ handle: FileHandle, head: Data, size: Int) -> Bool {
        let space: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
        guard head.first(where: { !space($0) }) == UInt8(ascii: "{"),
              (try? handle.seek(toOffset: UInt64(max(0, size - 4096)))) != nil,
              let tail = try? handle.readToEnd() else { return false }
        return tail.last(where: { !space($0) }) == UInt8(ascii: "}")
    }

    private static let titlePattern = #""title":"((?:[^"\\]|\\.)*)""#

    /// The `"title":"..."` literal in the first 16 KB, if any. Shared by `title(for:)` and `isHealthy`
    /// so both agree on what counts as an early title.
    private static func earlyTitleLiteral(_ head: Data) -> String? {
        let text = String(decoding: head, as: UTF8.self)
        guard let range = text.range(of: titlePattern, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    /// Result of one full parse of a file with no early title, cached by path + mtime + size.
    private struct Parsed {
        let mtime: Date
        let size: Int
        let healthy: Bool
        let title: String?
    }
    private var parsedCache: [String: Parsed] = [:]
    private let cacheLock = NSLock()
    private static let maxCachedFiles = 500

    private static func stat(_ url: URL) -> (size: Int, mtime: Date)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return ((attrs[.size] as? NSNumber)?.intValue ?? 0, (attrs[.modificationDate] as? Date) ?? .distantPast)
    }

    /// Parses a file (4 MB or smaller) once and caches whether it is a JSON object and its top-level
    /// title. An unchanged file (same mtime and size) is not read again. Safe from any thread.
    private func parsed(_ url: URL, handle: FileHandle, size: Int) -> Parsed? {
        guard let st = Self.stat(url), st.size == size else { return nil }
        cacheLock.lock()
        let hit = parsedCache[url.path]
        cacheLock.unlock()
        if let hit, hit.mtime == st.mtime, hit.size == st.size { return hit }
        try? handle.seek(toOffset: 0)
        guard let all = try? handle.readToEnd() else { return nil }
        let object = (try? JSONSerialization.jsonObject(with: all)) as? [String: Any]
        let result = Parsed(mtime: st.mtime, size: st.size, healthy: object != nil, title: object?["title"] as? String)
        cacheLock.lock()
        if parsedCache.count >= Self.maxCachedFiles { parsedCache.removeAll() }
        parsedCache[url.path] = result
        cacheLock.unlock()
        return result
    }

    // MARK: Big-file title scan

    /// Most bytes a streaming title scan reads from one file.
    static let maxScanBytes = 32 * 1024 * 1024
    private static let scanChunk = 64 * 1024
    private var scanCache: [String: (mtime: Date, size: Int, title: String?)] = [:]

    private func scannedTitle(_ url: URL, handle: FileHandle, stat st: (size: Int, mtime: Date)) -> String? {
        cacheLock.lock()
        let hit = scanCache[url.path]
        cacheLock.unlock()
        if let hit, hit.mtime == st.mtime, hit.size == st.size { return hit.title }
        let title = Self.scanTopLevelTitle(handle, size: st.size)
        cacheLock.lock()
        if scanCache.count >= Self.maxCachedFiles { scanCache.removeAll() }
        scanCache[url.path] = (st.mtime, st.size, title)
        cacheLock.unlock()
        return title
    }

    /// Streams the file in chunks and returns the value of the top-level `"title"` key. Tracks
    /// brace and bracket depth plus string and escape state, so a nested `title` or title text
    /// inside a string value is never taken. Never loads the whole file; gives up at
    /// `maxScanBytes`, at a non-string title, or at a title longer than 8 KB.
    static func scanTopLevelTitle(_ handle: FileHandle, size: Int) -> String? {
        let quote = UInt8(ascii: "\""), slash = UInt8(ascii: "\\")
        let want = Array("title".utf8)
        var depth = 0
        var inString = false, escaped = false
        var isKey = false          // current string is a key of the top-level object
        var expectKey = false      // at depth 1, the next string is a key
        var key: [UInt8] = []
        var keyOverflow = false
        var afterTitleKey = false  // saw "title" and are waiting for ':' then the value
        var sawColon = false
        var capturing = false      // inside the title value string
        var value: [UInt8] = [quote]
        var read = 0
        try? handle.seek(toOffset: 0)
        while read < min(size, maxScanBytes) {
            guard let chunk = try? handle.read(upToCount: scanChunk), !chunk.isEmpty else { return nil }
            read += chunk.count
            for b in chunk {
                if inString {
                    if capturing {
                        value.append(b)
                        if value.count > 8192 { return nil }
                    }
                    if escaped { escaped = false; if isKey { key.append(b) }; continue }
                    if b == slash { escaped = true; if isKey { keyOverflow = true }; continue }
                    if b == quote {
                        inString = false
                        if capturing {
                            return (try? JSONSerialization.jsonObject(with: Data(value), options: .fragmentsAllowed)) as? String
                        }
                        if isKey { afterTitleKey = !keyOverflow && key == want; sawColon = false }
                        isKey = false
                        continue
                    }
                    if isKey { if key.count < 16 { key.append(b) } else { keyOverflow = true } }
                    continue
                }
                switch b {
                case quote:
                    if afterTitleKey && sawColon && depth == 1 { capturing = true; inString = true; continue }
                    inString = true
                    isKey = depth == 1 && expectKey
                    if isKey { key = []; keyOverflow = false; expectKey = false }
                    afterTitleKey = false
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    if afterTitleKey && sawColon { return nil }
                    depth += 1
                    expectKey = depth == 1 && b == UInt8(ascii: "{")
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    if afterTitleKey && sawColon { return nil }
                    depth -= 1
                    if depth <= 0 { return nil }
                    expectKey = false
                case UInt8(ascii: ","):
                    if afterTitleKey && sawColon { return nil }
                    expectKey = depth == 1
                case UInt8(ascii: ":"):
                    if afterTitleKey { sawColon = true }
                case 0x20, 0x0A, 0x0D, 0x09:
                    break
                default:
                    if afterTitleKey && sawColon { return nil }  // title is not a string
                }
            }
        }
        return nil
    }

    private static func isHealthy(_ url: URL, using titles: ChatTitles) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: url.path) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16 * 1024), !head.isEmpty else { return false }
        let size = stat(url)?.size ?? 0
        // A title in the first 16 KB is the normal case, but it only proves a title exists, not that
        // the file is whole: a file cut off after its title would still match. So it still has to end like an object.
        if earlyTitleLiteral(head) != nil || size > titles.parseLimit {
            return looksLikeObject(handle, head: head, size: size)
        }
        return titles.parsed(url, handle: handle, size: size)?.healthy ?? false
    }

    private func allFiles() -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        for account in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                files += ((try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
            }
        }
        return files
    }

    func title(for id: String) -> String? {
        guard id.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
              let url = paths[id] ?? find(id) else { return nil }
        guard let handle = FileHandle(forReadingAtPath: url.path) else { paths[id] = nil; return nil }
        paths[id] = url
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16 * 1024) else { return nil }
        let title: String
        if let matched = Self.earlyTitleLiteral(head) {
            let literal = Data(matched.dropFirst(8).utf8)  // the quoted JSON string after "title":
            guard let t = (try? JSONSerialization.jsonObject(with: literal, options: .fragmentsAllowed)) as? String
            else { return nil }
            title = t
        } else {
            // Title past the first 16 KB: parse the file once (cached) when it is small enough.
            // Bigger files are scanned in chunks for the top-level key only (also cached).
            guard let st = Self.stat(url) else { return nil }
            let found = st.size <= parseLimit
                ? parsed(url, handle: handle, size: st.size)?.title
                : scannedTitle(url, handle: handle, stat: st)
            guard let t = found else { return nil }
            title = t
        }
        let line = Store.oneLine(title, 60)
        return line.isEmpty ? nil : line
    }

    /// <root>/<account>/<organization>/<id>.json
    private func find(_ id: String) -> URL? {
        let fm = FileManager.default
        for account in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let file = org.appendingPathComponent(id + ".json")
                if fm.fileExists(atPath: file.path) { return file }
            }
        }
        return nil
    }
}

/// Row geometry shared by the list view, the window size and swipe hit-testing.
enum RowLayout {
    static let height: CGFloat = 46
    static let spacing: CGFloat = 2
    /// Rows visible before the list scrolls.
    static let visible = 6

    /// The start of a finished chat's answer, under its two lines: two lines folded, up to twelve opened.
    static let answerLine: CGFloat = 14
    static let foldedLines = 2, openLines = 12

    static func height(answerLines: Int, open: Bool) -> CGFloat {
        answerLines == 0 ? height : height + 4 + CGFloat(min(answerLines, open ? openLines : foldedLines)) * answerLine
    }

    static func listHeight(rows: Int) -> CGFloat { listHeight(Array(repeating: height, count: rows)) }

    /// Rows of these heights, up to six plain rows tall; then the list scrolls.
    static func listHeight(_ heights: [CGFloat], tallest: CGFloat = 0) -> CGFloat {
        let all = heights.reduce(0) { $0 + $1 + spacing }
        // A question is shown whole, up to a point.
        return min(max(all, height + spacing), max(CGFloat(visible) * (height + spacing), min(tallest + spacing, 460)))
    }

    /// Which row is under a point `y` below the top of the list, given how far it has scrolled.
    static func index(atDistanceIntoList y: CGFloat, scrolled: CGFloat, count: Int) -> Int? {
        index(atDistanceIntoList: y, scrolled: scrolled, heights: Array(repeating: height, count: count))
    }

    static func index(atDistanceIntoList y: CGFloat, scrolled: CGFloat, heights: [CGFloat]) -> Int? {
        guard y >= 0 else { return nil }
        var bottom: CGFloat = 0
        for (i, h) in heights.enumerated() {
            bottom += h + spacing
            if y + scrolled < bottom { return i }
        }
        return nil
    }
}

/// Reads the reset time out of Claude Code's limit message, e.g.
/// "You've hit your session limit · resets 3:30pm (America/Chicago)" or a weekly one with a
/// date ("resets Oct 20, 9am (America/Chicago)").
enum ResetTime {
    private static let pattern =
        #"resets\s+(?:([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2}),?\s+(?:at\s+)?)?(\d{1,2})(?::(\d{2}))?\s*([ap]m)\s*\(([^)]+)\)"#

    static func parse(_ message: String, after date: Date) -> Date? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)) else { return nil }
        func group(_ i: Int) -> String? {
            Range(m.range(at: i), in: message).map { String(message[$0]) }
        }
        guard let zoneName = group(6), let zone = TimeZone(identifier: zoneName.trimmingCharacters(in: .whitespaces)),
              var hour = group(3).flatMap(Int.init), (1...12).contains(hour) else { return nil }
        let minute = group(4).flatMap(Int.init) ?? 0
        let pm = group(5)?.lowercased() == "pm"
        hour = hour % 12 + (pm ? 12 : 0)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var parts = calendar.dateComponents([.year, .month, .day], from: date)
        parts.hour = hour
        parts.minute = minute
        if let monthName = group(1), let day = group(2).flatMap(Int.init) {
            let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
            guard let month = months.firstIndex(of: monthName.lowercased()) else { return nil }
            parts.month = month + 1
            parts.day = day
            guard var result = calendar.date(from: parts) else { return nil }
            if result < date.addingTimeInterval(-86400) {  // "Jan 2" seen in late December
                result = calendar.date(byAdding: .year, value: 1, to: result) ?? result
            }
            return result
        }
        guard var result = calendar.date(from: parts) else { return nil }
        if result <= date.addingTimeInterval(-60) {  // "resets 1am" said at 11pm
            result = calendar.date(byAdding: .day, value: 1, to: result) ?? result
        }
        return result
    }
}

/// Finds Claude app chats that a usage limit paused before Buddy was listening: recent,
/// unarchived chats whose transcript ends on a limit message. Transcripts are re-read only
/// when they change. Runs off the main thread; the app only ever uses it from one serial
/// queue, which is what makes the unchecked Sendable safe.
final class PausedScan: @unchecked Sendable {
    /// How far back to look; a weekly limit can pause a chat for days.
    static let lookBack: TimeInterval = 8 * 86400
    /// Connection drops older than this are left alone (they are not retried).
    static let connectionLookBack: TimeInterval = 6 * 3600

    let sessionsRoot: URL
    let projectsRoot: URL
    private var cache: [String: (modified: Date, pause: (error: String, message: String, date: Date)?)] = [:]

    init(sessionsRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true),
         projectsRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)) {
        self.sessionsRoot = sessionsRoot
        self.projectsRoot = projectsRoot
    }

    func run(now: Date = Date()) -> [Session] {
        let fm = FileManager.default
        let projectDirs = (try? fm.contentsOfDirectory(at: projectsRoot, includingPropertiesForKeys: nil)) ?? []
        var found: [Session] = []
        for file in chatFiles() {
            guard let modified = Self.modified(file), now.timeIntervalSince(modified) < Self.lookBack,
                  let head = try? FileHandle(forReadingFrom: file).read(upToCount: 16 * 1024) else { continue }
            let text = String(decoding: head, as: UTF8.self)
            guard !text.contains(#""isArchived":true"#),
                  let cli = Self.string("cliSessionId", in: text),
                  cli.range(of: #"^[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
                  let transcript = projectDirs.lazy.map({ $0.appendingPathComponent(cli + ".jsonl") })
                    .first(where: { fm.fileExists(atPath: $0.path) }),
                  let pause = pause(at: transcript) else { continue }

            let cwd = Self.string("cwd", in: text) ?? ""
            var s = Session(id: cli, project: Store.project(cwd), cwd: cwd)
            s.title = Self.string("title", in: text).map { Store.oneLine($0, 60) } ?? ""
            s.host = Host(bundleID: Jump.claudeApp, desktopSessionID: file.deletingPathExtension().lastPathComponent)
            s.transcriptPath = transcript.path
            s.mood = .paused
            if pause.error == "rate_limit" {
                s.activity = "Paused by your usage limit"
                s.limitResetsAt = ResetTime.parse(pause.message, after: pause.date)
            } else {
                // Only recent drops: never auto-retry a chat that stopped hours ago.
                guard now.timeIntervalSince(pause.date) < Self.connectionLookBack else { continue }
                s.pauseReason = .connection
                s.activity = Store.connectionLostText
            }
            s.updated = pause.date
            s.acknowledged = true
            s.fromScan = true
            found.append(s)
        }
        return found
    }

    private func pause(at transcript: URL) -> (error: String, message: String, date: Date)? {
        guard let modified = Self.modified(transcript) else { return nil }
        if let hit = cache[transcript.path], hit.modified == modified { return hit.pause }
        let pause = Transcript.stoppedEntry(at: transcript.path)
        cache[transcript.path] = (modified, pause)
        return pause
    }

    /// <root>/<account>/<organization>/local_*.json
    private func chatFiles() -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        for account in (try? fm.contentsOfDirectory(at: sessionsRoot, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let chats = (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? []
                files += chats.filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
            }
        }
        return files
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// A top-level "key":"value" string from compact JSON, decoded.
    static func string(_ key: String, in text: String) -> String? {
        guard let range = text.range(of: "\"\(key)\":\"((?:[^\"\\\\]|\\\\.)*)\"", options: .regularExpression) else { return nil }
        let literal = Data(text[range].dropFirst(key.count + 3).utf8)
        return (try? JSONSerialization.jsonObject(with: literal, options: .fragmentsAllowed)) as? String
    }
}
