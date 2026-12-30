import Foundation

// Logic tests for Buddy. Run with ./build.sh test, which points HOME at a throwaway folder.
// Nothing here opens windows, plays sounds, switches apps or posts keys: sounds, the clock and
// the Mac (ContinueSystem) are injected, and Jump is only asked for its target, never performed.

/// The name for a test's own `UserDefaults` suite, as a path in the temporary folder.
///
/// A plain name makes cfprefsd write `~/Library/Preferences/<name>.plist`. Removing the domain only empties that file, and
/// deleting it does not last, because cfprefsd writes it again a few seconds later. A suite named by an absolute path keeps
/// its file at that path, so nothing reaches the real folder, even when a test fails or crashes.
func scratchSuite(_ name: String) -> String {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-defaults", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appendingPathComponent(name).path
}

/// Waits for a hook and fails the suite unless it exited 0. A hook ended by a signal crashed, except for `sent`, the one
/// signal a test sends itself.
func expectHookExit(_ p: Process, _ what: String, sent: Int32? = nil, line: Int = #line) {
    if p.isRunning { p.waitUntilExit() }  // it costs about 60 ms even for a process that has already ended
    let signalled = p.terminationReason == .uncaughtSignal
    expect(signalled ? p.terminationStatus == sent : p.terminationStatus == 0,
           "\(what): the hook \(signalled ? "was ended by signal" : "exited with") \(p.terminationStatus)", line: line)
}

var failures = 0
var checks = 0
func expect(_ ok: @autoclosure () -> Bool, _ what: String, line: Int = #line) {
    checks += 1
    if !ok() { failures += 1; print("FAIL line \(line): \(what)") }
}

let home = NSHomeDirectory()
guard home.contains("buddy-tests") else {
    print("refusing to run: HOME is not a throwaway folder (\(home)); use ./build.sh test")
    exit(2)
}
let scratch = URL(fileURLWithPath: home).appendingPathComponent("scratch", isDirectory: true)
try! FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

func event(_ json: String, host: String = "com.apple.Terminal\t\tttys004", at date: Date) -> HookEvent {
    HookEvent(data: Data((host + "\n" + json).utf8), date: date)!
}

MainActor.assumeIsolated {
    // MARK: wording
    expect(Store.describe("Bash", ["command": "npm test", "description": "Run the test suite"]) == "Run the test suite", "bash description")
    expect(Store.describe("Bash", ["command": "ls -la"]) == "Running ls -la", "bash command")
    expect(Store.describe("Edit", ["file_path": "/a/b/View.swift"]) == "Editing View.swift", "edit")
    expect(Store.describe("mcp__notion__search_pages", [:]) == "Using search pages", "mcp tool")
    expect(Store.oneLine(Store.withoutTags("<system-reminder>\nx\n</system-reminder>  fix it"), 60) == "fix it", "strip tags")
    expect(Store.project("/Users/me/Code/Acme") == "Acme", "plain project")
    expect(Store.project("/Users/me/Code/Acme/.claude/worktrees/login-fix") == "Acme › login-fix", "app worktree")
    expect(Store.project("/Users/me/_worktrees/Widgets/refcheck/src") == "Widgets › refcheck", "_worktrees")
    expect(Store.shortCountdown(4465) == "1h 14m" && Store.shortCountdown(3600) == "1h 0m", "hours and minutes")
    expect(Store.shortCountdown(865) == "14:25" && Store.shortCountdown(59.2) == "1:00" && Store.shortCountdown(-3) == "0:00",
           "minutes and seconds under an hour, got \(Store.shortCountdown(865)) \(Store.shortCountdown(59.2))")
    expect(Store.duration(42) == "42s" && Store.duration(192) == "3m 12s" && Store.duration(3900) == "1h 5m", "durations")

    // MARK: header
    let h = event(#"{"session_id":"A"}"#, host: "com.anthropic.claudefordesktop\tlocal_abc-123\t", at: Date())
    expect(h.host == Host(bundleID: "com.anthropic.claudefordesktop", desktopSessionID: "local_abc-123", tty: ""), "header fields")

    // MARK: a turn: working → needs you → answered → finished → seen
    var clock = Date()
    var played: [String] = []
    let defaults = UserDefaults(suiteName: scratchSuite("buddy-tests-\(UUID().uuidString)"))!
    let store = Store(defaults: defaults, sound: { played.append($0) }, now: { clock })

    store.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"A","cwd":"/p/Acme","prompt":"fix login","transcript_path":"/t.jsonl"}"#, at: clock)])
    var a = store.sessions["A"]!
    expect(a.mood == .working && a.prompt == "fix login" && a.turnStarted == clock, "prompt starts a turn")
    expect(a.transcriptPath == "/t.jsonl" && a.host.tty == "ttys004", "remembers transcript and tty")
    expect(store.hasNews && store.peek == nil, "working shows the pill without opening it")

    store.apply([event(#"{"hook_event_name":"PermissionRequest","session_id":"A","tool_name":"Bash","tool_input":{"command":"git push","description":"Push the fix"}}"#, at: clock)])
    store.apply([event(#"{"hook_event_name":"Notification","session_id":"A","notification_type":"permission_prompt","message":"Claude needs permission"}"#, at: clock)])
    a = store.sessions["A"]!
    expect(a.mood == .attention && a.attentionText == "Needs your OK: Push the fix", "permission keeps the richer text")
    expect(played == ["Ping"], "one ping for one request, got \(played)")
    expect(store.peek == "A", "opens for a session that needs you")

    store.apply([event(#"{"hook_event_name":"PostToolUse","session_id":"A"}"#, at: clock)])
    expect(store.sessions["A"]!.mood == .working && store.peek == nil, "answering closes the peek")

    clock = clock.addingTimeInterval(65)
    store.apply([event(#"{"hook_event_name":"Stop","session_id":"A"}"#, at: clock)])
    a = store.sessions["A"]!
    expect(a.mood == .done && a.activity == "Finished in 1m 5s" && !a.acknowledged, "finish with duration")
    expect(played == ["Ping", "Glass"] && store.unseenDoneCount == 1 && store.hasNews, "finished waits for you")
    store.markFinishedSeen()
    expect(store.unseenDoneCount == 0 && !store.hasNews && store.overallMood == .idle, "hover marks finished as seen")

    // MARK: quiet paths
    store.apply([event(#"{"hook_event_name":"Notification","session_id":"A","notification_type":"idle_prompt","message":"waiting"}"#, at: clock)])
    expect(store.sessions["A"]!.mood == .done, "idle_prompt ignored")
    store.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"B","prompt":"old"}"#, at: clock.addingTimeInterval(-60)),
                 event(#"{"hook_event_name":"PermissionRequest","session_id":"B","tool_name":"Bash","tool_input":{}}"#, at: clock.addingTimeInterval(-59))])
    expect(store.sessions["B"]!.mood == .attention && played.count == 2 && store.peek != "B", "replayed events stay silent")
    store.apply([event(#"{"hook_event_name":"SessionEnd","session_id":"B"}"#, at: clock)])
    expect(store.sessions["B"] == nil, "session end removes")

    // A session first seen mid-turn (e.g. after Buddy restarts) still gets its project name.
    store.apply([event(#"{"hook_event_name":"PostToolUse","session_id":"D"}"#, at: clock)])
    expect(store.sessions["D"] == nil, "a trimmed PostToolUse does not create a nameless session")
    store.apply([event(#"{"hook_event_name":"Stop","session_id":"D"}"#, at: clock),
                 event(#"{"hook_event_name":"PreToolUse","session_id":"D","cwd":"/p/Notes","tool_name":"Read","tool_input":{}}"#, at: clock)])
    expect(store.sessions["D"]?.project == "Notes", "project filled in from a later event")
    store.dismiss("D")

    // MARK: chat titles from the Claude app's session files
    let titleRoot = scratch.appendingPathComponent("claude-code-sessions/acct/org", isDirectory: true)
    try! FileManager.default.createDirectory(at: titleRoot, withIntermediateDirectories: true)
    let padding = String(repeating: "x", count: 50_000)
    try! Data(#"{"sessionId":"local_aaa-1","cwd":"/p/my-app","title":"Fix \"login\" flow","big":"\#(padding)"}"#.utf8)
        .write(to: titleRoot.appendingPathComponent("local_aaa-1.json"))
    let titles = ChatTitles(root: scratch.appendingPathComponent("claude-code-sessions"))
    expect(titles.title(for: "local_aaa-1") == "Fix \"login\" flow", "title with escaped quotes")
    expect(titles.title(for: "local_missing") == nil && titles.title(for: "../../etc") == nil, "missing or malformed id")

    // Chat files changed: notice only when files exist and none is readable; logged once.
    let ctRoot = scratch.appendingPathComponent("chatfiles", isDirectory: true)
    func ctDir(_ name: String) -> URL {
        let d = ctRoot.appendingPathComponent(name + "/acct/org", isDirectory: true)
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    var ctLogs: [String] = []
    let none = ChatTitles(root: ctRoot.appendingPathComponent("none"), note: { ctLogs.append($0) }, waiter: { _ in })
    expect(!none.filesUnreadable() && ctLogs.isEmpty, "no chat files: no notice, no log")
    let allBad = ctDir("bad")
    try! Data("{oops".utf8).write(to: allBad.appendingPathComponent("local_b1.json"))
    try! Data(#"["not","an","object"]"#.utf8).write(to: allBad.appendingPathComponent("local_b2.json"))
    let badTitles = ChatTitles(root: ctRoot.appendingPathComponent("bad"), note: { ctLogs.append($0) }, waiter: { _ in })
    expect(badTitles.filesUnreadable(), "all malformed: notice")
    expect(badTitles.filesUnreadable() && badTitles.filesUnreadable() && ctLogs.count == 1, "logged once per launch, got \(ctLogs.count)")
    let mixed = ctDir("mixed")
    try! Data("{oops".utf8).write(to: mixed.appendingPathComponent("local_m1.json"))
    try! Data(#"{"sessionId":"local_m2","title":"Fine"}"#.utf8).write(to: mixed.appendingPathComponent("local_m2.json"))
    expect(!ChatTitles(root: ctRoot.appendingPathComponent("mixed"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "one good file: no notice")
    // (a) valid file whose title sits after 16 KB, (b) valid file with no title key, (d) small titled file.
    let lateRoot = ctDir("late")
    let lateFill = String(repeating: "y", count: 40_000)
    try! Data(#"{"sessionId":"local_l1","big":"\#(lateFill)","title":"Late"}"#.utf8).write(to: lateRoot.appendingPathComponent("local_l1.json"))
    expect(!ChatTitles(root: ctRoot.appendingPathComponent("late"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "title after 16 KB: healthy")
    let noKey = ctDir("nokey")
    try! Data(#"{"sessionId":"local_n1","cwd":"/p"}"#.utf8).write(to: noKey.appendingPathComponent("local_n1.json"))
    expect(!ChatTitles(root: ctRoot.appendingPathComponent("nokey"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "no title key: healthy")
    let small = ctDir("small")
    try! Data(#"{"sessionId":"local_s1","title":"Hi"}"#.utf8).write(to: small.appendingPathComponent("local_s1.json"))
    expect(!ChatTitles(root: ctRoot.appendingPathComponent("small"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "small titled file: healthy")
    // (c) truncated JSON with no title in the head is malformed.
    let trunc = ctDir("trunc")
    try! Data(#"{"sessionId":"local_t1","big":"\#(lateFill)"#.utf8).write(to: trunc.appendingPathComponent("local_t1.json"))
    expect(ChatTitles(root: ctRoot.appendingPathComponent("trunc"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "malformed large file: notice")
    // Over 4 MB the file is not parsed: it is healthy only if it starts with { and ends with }
    // (ignoring whitespace), so one cut off mid-write is not. No title key in the first 16 KB.
    let hugeFill = String(repeating: "z", count: ChatTitles.maxParseBytes + 1024)
    let cutOff = ctDir("cutoff")
    try! Data(#"{"sessionId":"local_c1","big":"\#(hugeFill)"#.utf8).write(to: cutOff.appendingPathComponent("local_c1.json"))
    expect(ChatTitles(root: ctRoot.appendingPathComponent("cutoff"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "over 4 MB, cut off mid-write: notice")
    let whole = ctDir("whole")
    try! Data("{\"sessionId\":\"local_w1\",\"big\":\"\(hugeFill)\"}\n \r\n\t ".utf8).write(to: whole.appendingPathComponent("local_w1.json"))
    expect(!ChatTitles(root: ctRoot.appendingPathComponent("whole"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "over 4 MB, complete with trailing whitespace: healthy")
    // An early title proves a title exists, not that the file is whole (small and large files alike).
    let earlyCut = ctDir("earlycut")
    try! Data(#"{"sessionId":"local_e1","title":"Early","big":"\#(lateFill)"#.utf8).write(to: earlyCut.appendingPathComponent("local_e1.json"))
    expect(ChatTitles(root: ctRoot.appendingPathComponent("earlycut"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "early title, file cut off: notice")
    let earlyWhole = ctDir("earlywhole")
    try! Data("{\"sessionId\":\"local_e2\",\"title\":\"Early\",\"big\":\"\(lateFill)\"}\n".utf8).write(to: earlyWhole.appendingPathComponent("local_e2.json"))
    expect(!ChatTitles(root: ctRoot.appendingPathComponent("earlywhole"), note: { ctLogs.append($0) }, waiter: { _ in }).filesUnreadable(), "early title, file complete: healthy")
    // Mid-save grace: a file changed within the last few seconds that fails is looked at once more.
    var pauses: [TimeInterval] = []
    let msFull = #"{"sessionId":"local_ms1","title":"Saved"}"#
    let ms = ctDir("midsave")
    let msFile = ms.appendingPathComponent("local_ms1.json")
    try! Data(#"{"sessionId":"local_ms1","tit"#.utf8).write(to: msFile)
    let msTitles = ChatTitles(root: ctRoot.appendingPathComponent("midsave"), note: { ctLogs.append($0) },
                              waiter: { pauses.append($0); try! Data(msFull.utf8).write(to: msFile) })
    expect(!msTitles.filesUnreadable() && pauses == [ChatTitles.midSaveRecheckDelay], "fresh cut-off file completed before the re-check: not unreadable, one pause")
    let ms2 = ctDir("midsave2")
    try! Data(#"{"sessionId":"local_ms2","tit"#.utf8).write(to: ms2.appendingPathComponent("local_ms2.json"))
    var pauses2 = 0
    expect(ChatTitles(root: ctRoot.appendingPathComponent("midsave2"), note: { ctLogs.append($0) }, waiter: { _ in pauses2 += 1 }).filesUnreadable() && pauses2 == 1,
           "fresh file that stays cut off: unreadable after exactly one re-check")
    let ms3 = ctDir("midsave3")
    let ms3File = ms3.appendingPathComponent("local_ms3.json")
    try! Data(#"{"sessionId":"local_ms3","tit"#.utf8).write(to: ms3File)
    try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: ms3File.path)
    var pauses3 = 0
    expect(ChatTitles(root: ctRoot.appendingPathComponent("midsave3"), note: { ctLogs.append($0) }, waiter: { _ in pauses3 += 1 }).filesUnreadable() && pauses3 == 0,
           "old cut-off file: unreadable at once, no pause")

    // Late title (after 16 KB): read from a one-time parse, cached by path + mtime + size.
    let lt = ctDir("latetitle")
    let ltFile = lt.appendingPathComponent("local_lt1.json")
    try! Data(#"{"sessionId":"local_lt1","big":"\#(lateFill)","title":"Late one"}"#.utf8).write(to: ltFile)
    let ltTitles = ChatTitles(root: ctRoot.appendingPathComponent("latetitle"), note: { ctLogs.append($0) }, waiter: { _ in })
    expect(ltTitles.title(for: "local_lt1") == "Late one", "late title (after 16 KB) is shown")
    expect(ltTitles.title(for: "local_lt1") == "Late one" && !ltTitles.filesUnreadable(), "late title again (cached) and healthy")
    try! Data(#"{"sessionId":"local_lt1","big":"\#(lateFill)","title":"Newer late title"}"#.utf8).write(to: ltFile)
    expect(ltTitles.title(for: "local_lt1") == "Newer late title", "edited late title: cache invalidates")
    let ntFile = ctDir("notitle").appendingPathComponent("local_nt1.json")
    try! Data(#"{"sessionId":"local_nt1","big":"\#(lateFill)"}"#.utf8).write(to: ntFile)
    expect(ChatTitles(root: ctRoot.appendingPathComponent("notitle")).title(for: "local_nt1") == nil, "no title at all: still nil")
    let cutLate = ctDir("cutlate")
    try! Data(#"{"sessionId":"local_cl1","big":"\#(lateFill)","title":"Cut"#.utf8).write(to: cutLate.appendingPathComponent("local_cl1.json"))
    let cutLateTitles = ChatTitles(root: ctRoot.appendingPathComponent("cutlate"), note: { ctLogs.append($0) }, waiter: { _ in })
    expect(cutLateTitles.title(for: "local_cl1") == nil && cutLateTitles.filesUnreadable(), "cut-off file with late title: no title, unhealthy")
    // Big chats (over the parse limit): the top-level title is found by a streaming scan.
    func bigTitle(_ name: String, _ json: String, limit: Int = ChatTitles.maxParseBytes) -> String? {
        let d = ctDir(name)
        try! Data(json.utf8).write(to: d.appendingPathComponent("local_\(name).json"))
        return ChatTitles(root: ctRoot.appendingPathComponent(name), note: { _ in }, waiter: { _ in }, parseLimit: limit).title(for: "local_\(name)")
    }
    let realBig = String(repeating: "q", count: ChatTitles.maxParseBytes + 4096)
    let bigFile = ctDir("bigreal").appendingPathComponent("local_bigreal.json")
    try! Data(#"{"sessionId":"x","big":"\#(realBig)","messages":[{"title":"Nested late","text":"} ] {"}],"title":"Real big \u00e9"}"#.utf8).write(to: bigFile)
    let bigTitles = ChatTitles(root: ctRoot.appendingPathComponent("bigreal"), note: { _ in }, waiter: { _ in })
    expect(((try? FileManager.default.attributesOfItem(atPath: bigFile.path)[.size] as? Int) ?? 0) > ChatTitles.maxParseBytes, "big test file is over the real 4 MB limit")
    expect(bigTitles.title(for: "local_bigreal") == "Real big \u{e9}", "over 4 MB: top-level title after the head is found (real path)")
    expect(bigTitles.title(for: "local_bigreal") == "Real big \u{e9}" && !bigTitles.filesUnreadable(), "over 4 MB: title cached, file healthy")
    try! Data(#"{"sessionId":"x","big":"\#(realBig)","title":"Edited big"}"#.utf8).write(to: bigFile)
    expect(bigTitles.title(for: "local_bigreal") == "Edited big", "over 4 MB: edited file invalidates the scan cache")
    let fill = String(repeating: "f", count: 40_000)
    expect(bigTitle("bigs1", #"{"a":"\#(fill)","title":"Small limit"}"#, limit: 1000) == "Small limit", "streamed title across chunks (limit 1000)")
    expect(bigTitle("bigs2", #"{"a":"\#(fill)","list":[{"title":"Nested"}],"o":{"title":"Deep"}}"#, limit: 1000) == nil, "nested titles only: none")
    expect(bigTitle("bigs3", #"{"a":"\#(fill)","text":"x \"title\":\"In string\" y","n":"{{[","title":"Real"}"#, limit: 1000) == "Real", "title text and braces inside strings are ignored")
    expect(bigTitle("bigs4", #"{"a":"\#(fill)","text":"\"title\":\"Only in string\""}"#, limit: 1000) == nil, "title only inside a string value: none")
    expect(bigTitle("bigs5", #"{"a":"\#(fill)","title":42}"#, limit: 1000) == nil, "non-string title: none")
    expect(bigTitle("bigs6", #"{"a":"\#(fill)","title" : "Spaced \" quote"}"#, limit: 1000) == "Spaced \" quote", "spaces and escapes in the title value")
    let ctStore = Store(defaults: defaults, sound: { _ in }, titles: badTitles)
    ctStore.refreshChatFilesHealth()
    expect(ctStore.chatTitlesUnavailable, "store shows the notice when all files are malformed")

    // Launch path: the check runs off the main thread, publishes on main, logs one line.
    var launchLogs: [String] = []
    var offMain: Bool?
    let launchTitles = ChatTitles(root: ctRoot.appendingPathComponent("bad"), note: { _ in offMain = !Thread.isMainThread }, waiter: { _ in })
    let launchStore = Store(defaults: defaults, sound: { _ in }, titles: launchTitles)
    expect(!launchStore.chatTitlesUnavailable, "launch store starts without the notice")
    var launchFinished = false
    launchStore.checkChatFilesAtLaunch(queue: DispatchQueue(label: "test.chat-health"), log: { launchLogs.append($0) }, done: { _ in launchFinished = true })
    var launchWaited = 0
    while !launchFinished && launchWaited < 500 {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01)); launchWaited += 1
    }
    expect(launchStore.chatTitlesUnavailable, "launch check sets the notice for a malformed chat file")
    expect(offMain == true, "launch check read the files off the main thread")
    expect(launchLogs.count == 1 && launchLogs[0].contains("unavailable"), "launch check logs one line, got \(launchLogs)")

    var titleClock = Date()
    let named = Store(defaults: defaults, sound: { _ in }, now: { titleClock }, titles: titles)
    let appHost = "com.anthropic.claudefordesktop\tlocal_aaa-1\t"
    named.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"N","cwd":"/p/my-app","prompt":"go"}"#, host: appHost, at: titleClock)])
    expect(named.sessions["N"]?.name == "Fix \"login\" flow", "chat title replaces the folder name")

    // MARK: click or swipe clears a row until something new happens
    named.apply([event(#"{"hook_event_name":"PermissionRequest","session_id":"N","tool_name":"Bash","tool_input":{}}"#, host: appHost, at: titleClock)])
    expect(named.attentionCount == 1 && named.peek == "N", "needs you")
    named.dismiss("N")
    expect(named.ordered.isEmpty && named.attentionCount == 0 && !named.hasNews && named.peek == nil, "cleared: gone from list, badge and peek")
    named.apply([event(#"{"hook_event_name":"PostToolUse","session_id":"N"}"#, host: appHost, at: titleClock)])
    expect(named.ordered.isEmpty, "routine activity keeps it cleared")
    titleClock = titleClock.addingTimeInterval(5)
    named.apply([event(#"{"hook_event_name":"Stop","session_id":"N"}"#, host: appHost, at: titleClock)])
    expect(named.ordered.first?.id == "N" && named.unseenDoneCount == 1, "finishing brings it back")
    named.dismiss("N")
    named.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"N","prompt":"next"}"#, host: appHost, at: titleClock)])
    expect(named.ordered.first?.id == "N" && named.workingCount == 1, "a new prompt brings it back")

    // MARK: scrolling list geometry (rows are 46 pt + 2 pt spacing)
    expect(RowLayout.listHeight(rows: 0) == 48 && RowLayout.listHeight(rows: 3) == 144, "list grows with rows")
    expect(RowLayout.listHeight(rows: 20) == RowLayout.listHeight(rows: 6), "list stops growing at six rows, then scrolls")
    expect(RowLayout.index(atDistanceIntoList: 10, scrolled: 0, count: 9) == 0, "first row")
    expect(RowLayout.index(atDistanceIntoList: 50, scrolled: 0, count: 9) == 1, "second row")
    expect(RowLayout.index(atDistanceIntoList: 10, scrolled: 144, count: 9) == 3, "scrolled three rows down")
    expect(RowLayout.index(atDistanceIntoList: 280, scrolled: 144, count: 9) == 8, "ninth row once scrolled")
    expect(RowLayout.index(atDistanceIntoList: 300, scrolled: 144, count: 9) == nil, "past the last row")
    expect(RowLayout.index(atDistanceIntoList: -5, scrolled: 0, count: 9) == nil, "above the list (header)")

    // MARK: usage-limit reset times
    func at(_ text: String, _ zone: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: zone)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: text)!
    }
    let limitText = "You've hit your session limit · resets 3:30pm (America/Chicago)"
    expect(ResetTime.parse(limitText, after: at("2026-10-18 13:05", "America/Chicago")) == at("2026-10-18 15:30", "America/Chicago"), "same-day reset")
    expect(ResetTime.parse("You've hit your session limit · resets 1am (Europe/London)", after: at("2026-10-18 23:10", "Europe/London"))
           == at("2026-10-19 01:00", "Europe/London"), "reset after midnight")
    expect(ResetTime.parse("You've hit your weekly limit · resets Oct 20, 9am (America/Chicago)", after: at("2026-10-18 10:00", "America/Chicago"))
           == at("2026-10-20 09:00", "America/Chicago"), "weekly reset with a date")
    expect(ResetTime.parse("You've hit your weekly limit · resets Jan 2 at 9am (America/Chicago)", after: at("2026-12-30 10:00", "America/Chicago"))
           == at("2027-01-02 09:00", "America/Chicago"), "date in the new year")
    expect(ResetTime.parse("resets 12pm (America/Chicago)", after: at("2026-10-18 09:00", "America/Chicago")) == at("2026-10-18 12:00", "America/Chicago"), "noon")
    expect(ResetTime.parse("Rate limited, try again", after: Date()) == nil, "no time in the message")
    expect(ResetTime.parse("resets 3pm (Not/AZone)", after: Date()) == nil, "unknown time zone")

    // MARK: a usage limit pauses chats; the backup gets the ones still paused
    var limitClock = at("2026-10-18 13:05", "America/Chicago")
    var handedOver: [String] = []
    let limited = Store(defaults: defaults, sound: { _ in }, now: { limitClock }, titles: titles)
    limited.onContinue = { sessions, _ in handedOver = sessions.map(\.id).sorted() }
    for id in ["L1", "L2"] {
        limited.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"\#(id)","prompt":"work"}"#, at: limitClock),
                       event(#"{"hook_event_name":"StopFailure","session_id":"\#(id)","error":"rate_limit","last_assistant_message":"\#(limitText)"}"#, at: limitClock)])
    }
    expect(limited.pausedSessions.count == 2 && limited.sessions["L1"]?.activity == "Paused by your usage limit", "limit pauses chats")
    expect(limited.limitResetsAt == at("2026-10-18 15:30", "America/Chicago") && !limited.limitHasReset, "countdown target")
    expect(limited.hasNews && limited.workingCount == 0, "paused chats keep the pill up")
    defaults.set(true, forKey: "autoTypeContinue")
    expect(limited.autoContinueAt == at("2026-10-18 15:36", "America/Chicago"), "backup waits six minutes past the reset")
    limitClock = at("2026-10-18 15:31", "America/Chicago")
    expect(limited.limitHasReset, "reset reached")
    // Claude Code's own auto-continue resumes L1; only L2 is handed to the typer.
    limited.apply([event(#"{"hook_event_name":"PreToolUse","session_id":"L1","tool_name":"Read","tool_input":{}}"#, at: limitClock)])
    expect(limited.sessions["L1"]?.mood == .working && limited.sessions["L1"]?.limitResetsAt == nil, "resumed chat leaves paused")
    limited.continuePaused()
    expect(handedOver == ["L2"], "only still-paused chats are continued, got \(handedOver)")
    limited.clearFinished()
    expect(limited.sessions["L2"] != nil, "Clear Finished keeps paused chats")
    limited.apply([event(#"{"hook_event_name":"StopFailure","session_id":"L3","error":"overloaded"}"#, at: limitClock)])
    expect(limited.sessions["L3"]?.mood == .attention && limited.sessions["L3"]?.attentionText == "Stopped by an API error (overloaded)", "other API errors need you")
    defaults.removeObject(forKey: "autoTypeContinue")

    // MARK: finding chats paused before Buddy was listening
    let appRoot = scratch.appendingPathComponent("scan/claude-code-sessions/acct/org", isDirectory: true)
    let projects = scratch.appendingPathComponent("scan/projects/-p-Purplelink-LLC", isDirectory: true)
    try! FileManager.default.createDirectory(at: appRoot, withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    func chat(_ local: String, cli: String, archived: Bool = false, title: String, transcript lines: [String]) {
        let meta = #"{"sessionId":"\#(local)","cliSessionId":"\#(cli)","cwd":"/p/my-app","isArchived":\#(archived),"title":"\#(title)","big":"\#(padding)"}"#
        try! Data(meta.utf8).write(to: appRoot.appendingPathComponent("\(local).json"))
        try! (lines.joined(separator: "\n") + "\n").write(to: projects.appendingPathComponent("\(cli).jsonl"), atomically: true, encoding: .utf8)
    }
    let userPrompt = #"{"type":"user","message":{"role":"user","content":"do it"},"timestamp":"2026-10-18T19:00:00.000Z"}"#
    let limitHit = #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","timestamp":"2026-10-18T20:05:00.000Z","message":{"role":"assistant","content":[{"type":"text","text":"You've hit your session limit · resets 3:30pm (America/Chicago)"}]}}"#
    let costState = #"{"type":"cost-state"}"#
    let reply = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"done"}]},"timestamp":"2026-10-18T23:00:00.000Z"}"#
    chat("local_p1", cli: "cli-paused", title: "Paused chat", transcript: [userPrompt, limitHit, costState])
    chat("local_p2", cli: "cli-archived", archived: true, title: "Archived chat", transcript: [userPrompt, limitHit])
    chat("local_p3", cli: "cli-moved-on", title: "Moved on", transcript: [userPrompt, limitHit, userPrompt, reply])
    chat("local_p4", cli: "cli-cleared", title: "Cleared by you", transcript: [userPrompt, limitHit])

    let scanner = PausedScan(sessionsRoot: scratch.appendingPathComponent("scan/claude-code-sessions"),
                             projectsRoot: scratch.appendingPathComponent("scan/projects"))
    let scanned = scanner.run().sorted { $0.id < $1.id }
    expect(scanned.map(\.id) == ["cli-cleared", "cli-paused"], "finds only paused, unarchived chats, got \(scanned.map(\.id))")
    let p1 = scanned.first { $0.id == "cli-paused" }
    expect(p1?.title == "Paused chat" && p1?.mood == .paused && p1?.host.desktopSessionID == "local_p1", "scanned chat has its title and jump target")
    expect(p1?.limitResetsAt == at("2026-10-18 15:30", "America/Chicago"), "reset read from the transcript, got \(String(describing: p1?.limitResetsAt))")

    var scanClock = at("2026-10-18 14:00", "America/Chicago")
    let merged = Store(defaults: defaults, sound: { _ in }, now: { scanClock }, titles: titles)
    merged.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"cli-cleared","cwd":"/p","prompt":"x"}"#, at: scanClock)])
    merged.dismiss("cli-cleared")
    merged.adoptScan(scanned)
    expect(merged.sessions["cli-paused"]?.mood == .paused && merged.pausedSessions.count == 1, "scan adds paused chats it had not heard of")
    expect(merged.sessions["cli-cleared"]?.mood == .working && merged.sessions["cli-cleared"]?.hidden == true, "live events win over the scan")
    expect(merged.limitResetsAt == at("2026-10-18 15:30", "America/Chicago") && merged.hasNews, "countdown from scanned chats")
    merged.adoptScan(scanned)
    expect(merged.pausedSessions.count == 1, "rescanning does not duplicate")
    merged.dismiss("cli-paused")
    merged.adoptScan(scanned)
    expect(merged.sessions["cli-paused"]?.hidden == true, "rescan keeps a cleared scanned chat cleared")
    merged.adoptScan([])
    expect(merged.sessions["cli-paused"] == nil && merged.sessions["cli-cleared"] != nil, "a scanned pause that ended drops out; live ones stay")
    scanClock = scanClock.addingTimeInterval(1)

    // MARK: connecting to Claude Code from the app
    let guardHook: [String: Any] = ["matcher": "Bash", "hooks": [["type": "command", "command": "python3 guard.py"]]]
    let existing: [String: Any] = ["model": "x", "hooks": ["PreToolUse": [guardHook]]]
    let merged1 = try! HookSetup.merged(existing)
    let pre = (merged1["hooks"] as? [String: Any])?["PreToolUse"] as? [Any] ?? []
    expect(pre.count == 2 && !HookSetup.isBuddy(pre[0]) && HookSetup.isBuddy(pre[1]), "keeps the user's hook, adds Buddy's after it")
    expect(HookSetup.hasBuddy(merged1) && (merged1["model"] as? String) == "x", "other settings untouched")
    let merged2 = try! HookSetup.merged(merged1)
    expect(NSDictionary(dictionary: merged1).isEqual(to: merged2), "connecting twice changes nothing")
    let back = HookSetup.unmerged(merged2)
    expect(NSDictionary(dictionary: back).isEqual(to: existing), "disconnect restores the original exactly")
    expect(HookSetup.unmerged(try! HookSetup.merged([:])).isEmpty, "no settings before, none after")

    let claudeDir = scratch.appendingPathComponent("claude-home/.claude", isDirectory: true)
    let fakeHook = scratch.appendingPathComponent("fake-hook")
    try! Data("#!/bin/sh\n".utf8).write(to: fakeHook)
    try! FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: existing).write(to: claudeDir.appendingPathComponent("settings.json"))
    let setup = HookSetup(claudeDir: claudeDir, bundledHook: fakeHook)
    expect(!setup.isConnected, "starts disconnected")
    try! setup.connect()
    let backups = (try? FileManager.default.contentsOfDirectory(atPath: claudeDir.path))?.filter { $0.hasPrefix("settings.json.bak-buddy-") } ?? []
    expect(setup.isConnected && FileManager.default.isExecutableFile(atPath: setup.hookURL.path) && backups.count == 1,
           "connect installs the hook, wires settings, keeps one backup")
    try! setup.connect()
    let backupsAfter = (try? FileManager.default.contentsOfDirectory(atPath: claudeDir.path))?.filter { $0.hasPrefix("settings.json.bak-buddy-") } ?? []
    expect(backupsAfter.count == 1, "a second connect writes nothing new")
    try! setup.disconnect()
    expect(!setup.isConnected && !FileManager.default.fileExists(atPath: setup.hookURL.path), "disconnect removes entries and the hook")

    // MARK: only Buddy's own hook is ever removed or replaced
    func userHook(_ name: String) -> [String: Any] { ["type": "command", "command": "python3 \(name).py"] }
    func buddyHook(_ name: String) -> [String: Any] { ["type": "command", "command": HookSetup.command(for: name), "timeout": 5] }
    func same(_ a: [String: Any]?, _ b: [String: Any]) -> Bool { a.map { NSDictionary(dictionary: $0).isEqual(to: b) } ?? false }
    func groupsIn(_ settings: [String: Any], _ event: String) -> [Any] { (settings["hooks"] as? [String: Any])?[event] as? [Any] ?? [] }
    func has(_ settings: [String: Any], _ event: String, _ group: [String: Any]) -> Bool {
        groupsIn(settings, event).contains { same($0 as? [String: Any], group) }
    }
    /// How many times Buddy's entry for `name` is in the settings, however it is grouped.
    func entries(_ settings: [String: Any], _ name: String) -> Int {
        (settings["hooks"] as? [String: Any] ?? [:]).values.flatMap { $0 as? [Any] ?? [] }
            .flatMap { ($0 as? [String: Any])?["hooks"] as? [Any] ?? [] }
            .filter { ($0 as? [String: Any])?["command"] as? String == HookSetup.command(for: name) }.count
    }
    /// A scratch ~/.claude holding this settings.json.
    func home(_ text: Data) -> HookSetup {
        let dir = scratch.appendingPathComponent("own-\(UUID().uuidString)/.claude", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? text.write(to: dir.appendingPathComponent("settings.json"))
        return HookSetup(claudeDir: dir, bundledHook: fakeHook)
    }
    func home(_ settings: [String: Any]) -> HookSetup { home((try? JSONSerialization.data(withJSONObject: settings)) ?? Data()) }
    func bytes(_ s: HookSetup) -> Data { (try? Data(contentsOf: s.settingsURL)) ?? Data() }
    func saved(_ s: HookSetup) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: bytes(s))) as? [String: Any]) ?? [:] }
    func backupCount(_ s: HookSetup) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: s.claudeDir.path)) ?? []).filter { $0.hasPrefix("settings.json.bak-buddy-") }.count
    }

    // A group you share with Buddy, your hooks before and after its own.
    let slots = [("PreToolUse", "Bash", "PreToolUse"), ("PermissionRequest", "AskUserQuestion", "Answer"),
                 ("PermissionRequest", HookSetup.approvalMatcher, "Approve")]
    var shared: [String: [[String: Any]]] = [:], yours: [String: [[String: Any]]] = [:]
    for (event, matcher, name) in slots {
        shared[event, default: []].append(["matcher": matcher, "note": "mine", "hooks": [userHook("before"), buddyHook(name), userHook("after")]])
        yours[event, default: []].append(["matcher": matcher, "note": "mine", "hooks": [userHook("before"), userHook("after")]])
    }
    let sharedSettings: [String: Any] = ["model": "x", "hooks": shared]
    let yoursSettings: [String: Any] = ["model": "x", "hooks": yours]
    func yoursKept(_ settings: [String: Any]) -> Bool {
        yours.allSatisfy { event, groups in groups.allSatisfy { has(settings, event, $0) } }
    }
    expect(same(HookSetup.unmerged(sharedSettings), yoursSettings), "shared group: removing takes only Buddy's hook")
    let operations: [(String, (HookSetup) throws -> Void, Int, Int)] = [
        ("repair", { try $0.connect() }, 1, 1),
        ("answers on", { try $0.setAnswers(true) }, 1, 1),
        ("answers off", { try $0.setAnswers(false) }, 0, 1),
        ("approvals on", { try $0.setApprovals(true) }, 1, 1),
        ("approvals off", { try $0.setApprovals(false) }, 1, 0),
    ]
    for (what, run, answerCount, approveCount) in operations {
        let s = home(sharedSettings)
        do { try run(s) } catch { expect(false, "shared group, \(what): threw \(error)") }
        let after = saved(s)
        expect(yoursKept(after), "shared group, \(what): your hooks, matcher and keys stay")
        expect(entries(after, "PreToolUse") == 1 && entries(after, "Answer") == answerCount && entries(after, "Approve") == approveCount,
               "shared group, \(what): one entry each, choices kept")
        let once = bytes(s), count = backupCount(s)
        try? s.connect()
        expect(bytes(s) == once && backupCount(s) == count, "shared group, \(what): connecting again writes nothing")
    }
    let first = home(yoursSettings)
    try? first.connect()
    expect(yoursKept(saved(first)) && entries(saved(first), "PreToolUse") == 1 && entries(saved(first), "Answer") == 1
           && entries(saved(first), "Approve") == 0, "first connection: your groups stay, Buddy's entries are added once")
    let sharedGone = home(sharedSettings)
    try? sharedGone.disconnect()
    expect(same(saved(sharedGone), yoursSettings), "shared group, disconnect: only Buddy's hook goes")

    // One element that is not an object hides nothing and is not lost.
    let answerGroup: [String: Any] = ["matcher": "AskUserQuestion", "hooks": ["odd", buddyHook("Answer")]]
    let approveGroup: [String: Any] = ["matcher": HookSetup.approvalMatcher, "hooks": [buddyHook("Approve")]]
    let oddSettings: [String: Any] = ["hooks": ["PermissionRequest": ["junk", answerGroup, approveGroup] as [Any],
                                                "Stop": [["hooks": [7, buddyHook("Stop")] as [Any]]]]]
    expect(HookSetup.hasBuddy(oddSettings) && HookSetup.hasAnswers(oddSettings) && HookSetup.hasApprovals(oddSettings),
           "odd element: Buddy's entries and both choices are still seen")
    let oddLeft: [String: Any] = ["hooks": ["PermissionRequest": ["junk", ["matcher": "AskUserQuestion", "hooks": ["odd"]] as [String: Any]] as [Any],
                                            "Stop": [["hooks": [7]]]]]
    expect(same(HookSetup.unmerged(oddSettings), oddLeft), "odd element: stays when Buddy's hook goes")
    let odd = home(oddSettings)
    try? odd.connect()
    expect(entries(saved(odd), "Answer") == 1 && entries(saved(odd), "Approve") == 1 && entries(saved(odd), "Stop") == 1,
           "odd element: a repair keeps both choices and adds no duplicate")
    expect(groupsIn(saved(odd), "PermissionRequest").first as? String == "junk", "odd element: a repair keeps it")

    // Values Buddy cannot parse: removing leaves them, connecting refuses before writing anything.
    let unparsed: [(String, [String: Any])] = [
        ("event is text", ["hooks": ["Stop": "later"]]),
        ("event is an object", ["hooks": ["PermissionRequest": ["matcher": "x"]]]),
        ("event is null", ["hooks": ["Stop": NSNull()]]),
        ("hooks is a list", ["hooks": ["a", "b"]]),
        ("hooks is text", ["hooks": "off"]),
    ]
    for (what, settings) in unparsed {
        expect(same(HookSetup.unmerged(settings), settings), "\(what): removing leaves it alone")
        expect((try? HookSetup.merged(settings)) == nil, "\(what): there is nothing safe to merge")
        let s = home(settings), before = bytes(s)
        var refused = false
        do { try s.connect() } catch HookSetup.SetupError.unreadableSettings { refused = true } catch {}
        expect(refused && bytes(s) == before && backupCount(s) == 0 && !FileManager.default.fileExists(atPath: s.hookURL.path),
               "\(what): connect refuses and writes nothing, the hook included")
    }
    // A toggle that would have to add to such a value refuses too.
    let stuck = home(["hooks": ["Stop": "later", "PreToolUse": [["hooks": [buddyHook("PreToolUse")]]]] as [String: Any]])
    let stuckBefore = bytes(stuck)
    var stuckRefused = false
    do { try stuck.setAnswers(true) } catch { stuckRefused = true }
    expect(stuckRefused && bytes(stuck) == stuckBefore, "toggle with an unreadable event: refuses, writes nothing")
    try? stuck.disconnect()
    expect(same(saved(stuck), ["hooks": ["Stop": "later"]]), "disconnect removes what it can and leaves the rest")
    // Under an event Buddy does not use, anything may stay while Buddy comes and goes.
    let elsewhere: [String: Any] = ["hooks": ["Custom": ["a": 1], "Other": "text"] as [String: Any]]
    let elsewhereHome = home(elsewhere)
    try? elsewhereHome.connect()
    expect(elsewhereHome.isConnected, "another event's odd value does not block connecting")
    try? elsewhereHome.disconnect()
    expect(same(saved(elsewhereHome), elsewhere), "another event's odd value survives connect and disconnect")

    // Your own empty arrays and objects stay.
    for empty: [String: Any] in [["hooks": [String: Any]()], ["hooks": ["Stop": [Any]()]], ["hooks": ["Stop": [["hooks": [Any]()]]]]] {
        expect(same(HookSetup.unmerged(empty), empty), "your own empty values stay: \(empty)")
    }
    let ownEmpty: [String: Any] = ["hooks": ["Custom": [Any](), "PreToolUse": [["hooks": [Any]()]]] as [String: Any]]
    let ownEmptyHome = home(ownEmpty)
    try? ownEmptyHome.connect(); try? ownEmptyHome.disconnect()
    expect(same(saved(ownEmptyHome), ownEmpty), "your own empty values survive connect and disconnect")

    // With no Buddy hook there, disconnect and the toggles leave the file exactly as it was.
    let handWritten = Data(#"{"model":"x",   "hooks": {"Stop": [], "PreToolUse": [ {"hooks": []} ], "Custom": "text"}}"#.utf8)
    let without: [(String, (HookSetup) throws -> Void)] = [
        ("disconnect", { try $0.disconnect() }),
        ("answers on", { try $0.setAnswers(true) }), ("answers off", { try $0.setAnswers(false) }),
        ("approvals on", { try $0.setApprovals(true) }), ("approvals off", { try $0.setApprovals(false) }),
    ]
    for (what, run) in without {
        let s = home(handWritten)
        do { try run(s) } catch { expect(false, "no Buddy hook, \(what): threw \(error)") }
        expect(bytes(s) == handWritten && backupCount(s) == 0, "no Buddy hook, \(what): byte-identical, no backup")
    }
    let again = home(["model": "x"])
    try? again.connect()
    let firstBytes = bytes(again)
    try? again.connect()
    expect(bytes(again) == firstBytes && backupCount(again) == 1, "a second connect writes nothing")

    // MARK: a linked settings.json, its mode, and one that cannot be read (scratch folders only)
    let files = FileManager.default
    /// A scratch folder holding .claude and dotfiles; settings.json is left to the test.
    func box() -> (root: URL, dotfiles: URL, setup: HookSetup) {
        let root = scratch.appendingPathComponent("files-\(UUID().uuidString)", isDirectory: true)
        let dir = root.appendingPathComponent(".claude", isDirectory: true), dotfiles = root.appendingPathComponent("dotfiles", isDirectory: true)
        for folder in [dir.appendingPathComponent("hooks"), dotfiles] { try! files.createDirectory(at: folder, withIntermediateDirectories: true) }
        return (root, dotfiles, HookSetup(claudeDir: dir, bundledHook: fakeHook))
    }
    let oldBytes = Data(#"{"env":{"TOKEN":"not-a-real-one"},"model":"x"}"#.utf8)
    let oldSettings: [String: Any] = ["env": ["TOKEN": "not-a-real-one"], "model": "x"]
    func put(_ data: Data, _ url: URL, mode: Int = 0o644) {
        try! data.write(to: url)
        try! files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
    func chmod(_ url: URL, _ mode: Int) { try! files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
    func link(_ url: URL, to destination: String) { try! files.createSymbolicLink(atPath: url.path, withDestinationPath: destination) }
    func destination(_ url: URL) -> String? { try? files.destinationOfSymbolicLink(atPath: url.path) }
    /// The mode of the item itself (a link is not followed).
    func mode(_ url: URL) -> Int { ((try? files.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) ?? -1 }
    func regular(_ url: URL) -> Bool { (try? files.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular }
    func names(_ folder: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    func data(_ url: URL) -> Data? { try? Data(contentsOf: url) }
    func object(_ url: URL) -> [String: Any]? { data(url).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
    func backupFiles(_ s: HookSetup) -> [URL] {
        names(s.claudeDir).filter { $0.hasPrefix("settings.json.bak-buddy-") }.map { s.claudeDir.appendingPathComponent($0) }
    }

    // Links: each stays as it was, and the file at the end of it is the one that changes.
    for kind in ["file link", "relative link", "two-step chain", "linked claudeDir", "linked claudeDir and a relative link"] {
        let (root, dotfiles, s) = box()
        let real = dotfiles.appendingPathComponent("real.json")
        var links: [URL] = []
        put(oldBytes, real, mode: 0o600)
        switch kind {
        case "file link": link(s.settingsURL, to: real.path); links = [s.settingsURL]
        case "relative link": link(s.settingsURL, to: "../dotfiles/real.json"); links = [s.settingsURL]
        case "two-step chain":
            let hop = dotfiles.appendingPathComponent("hop.json")
            link(hop, to: "real.json"); link(s.settingsURL, to: "../dotfiles/hop.json"); links = [s.settingsURL, hop]
        default:
            // ~/.claude is a link into a folder one level deeper, so a relative link inside it only works from there.
            let inner = root.appendingPathComponent("deep/claude", isDirectory: true)
            try! files.createDirectory(at: inner.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! files.moveItem(at: s.claudeDir, to: inner)
            link(s.claudeDir, to: inner.path); links = [s.claudeDir]
            if kind == "linked claudeDir" { try! files.moveItem(at: real, to: inner.appendingPathComponent("settings.json")) }
            else { link(inner.appendingPathComponent("settings.json"), to: "../../dotfiles/real.json"); links.append(s.settingsURL) }
        }
        let changed = kind == "linked claudeDir" ? s.settingsURL : real
        let before = links.map(destination), beside = names(dotfiles)
        do { try s.connect() } catch { expect(false, "\(kind): connect threw \(error)") }
        expect(links.map(destination) == before && before.allSatisfy { $0 != nil }, "\(kind): the links stay links")
        expect(object(changed).map(HookSetup.hasBuddy) == true && mode(changed) == 0o600, "\(kind): the file is updated, still 0600")
        let kept = backupFiles(s)
        expect(kept.count == 1 && regular(kept[0]) && data(kept[0]) == oldBytes && mode(kept[0]) == 0o600,
               "\(kind): the backup is a 0600 file with the old bytes")
        do { try s.setAnswers(false); try s.disconnect() } catch { expect(false, "\(kind): switching off and disconnecting threw \(error)") }
        expect(links.map(destination) == before && same(object(changed), oldSettings) && mode(changed) == 0o600,
               "\(kind): disconnect puts the settings back through the links")
        expect(names(dotfiles) == beside, "\(kind): no temp file beside the target")
    }
    for wanted in [0o600, 0o400, 0o664] {
        let (_, _, s) = box()
        put(oldBytes, s.settingsURL, mode: wanted)
        do { try s.connect() } catch { expect(false, "mode \(String(wanted, radix: 8)): connect threw \(error)") }
        expect(mode(s.settingsURL) == wanted && backupFiles(s).map(mode) == [wanted],
               "mode \(String(wanted, radix: 8)): kept, and the backup is no wider")
    }
    let unset = box().setup
    do { try unset.connect() } catch { expect(false, "no settings yet: connect threw \(error)") }
    expect(unset.isConnected && regular(unset.settingsURL) && backupFiles(unset).isEmpty, "no settings yet: connects, nothing to back up")

    // Something is there that cannot be read: every change throws, and nothing is written.
    let every: [(String, (HookSetup) throws -> Void)] = [("connect", { try $0.connect() })] + without
    let connected = try! JSONSerialization.data(withJSONObject: try! HookSetup.merged(oldSettings, answers: true))
    let oldHook = Data("old hook\n".utf8)
    for kind in ["mode 000", "a directory", "a link to nothing", "a link into a missing folder", "a link loop"] {
        let (_, dotfiles, s) = box()
        let gone = dotfiles.appendingPathComponent(kind == "a link into a missing folder" ? "unmounted/real.json" : "real.json")
        switch kind {
        case "mode 000": put(connected, s.settingsURL, mode: 0)
        case "a directory": try! files.createDirectory(at: s.settingsURL, withIntermediateDirectories: false)
        case "a link loop": link(s.settingsURL, to: "settings.json")
        default: link(s.settingsURL, to: gone.path)
        }
        put(oldHook, s.hookURL)
        let folder = names(s.claudeDir), pointed = destination(s.settingsURL)
        for (what, run) in every {
            var threw = false
            do { try run(s) } catch { threw = true }
            expect(threw, "\(kind), \(what): throws")
            expect(names(s.claudeDir) == folder && names(dotfiles).isEmpty && destination(s.settingsURL) == pointed,
                   "\(kind), \(what): nothing is written")
            expect(data(s.hookURL) == oldHook, "\(kind), \(what): the hook file is untouched")
        }
        if kind == "mode 000" {
            expect(s.health == .entryMissing, "health: settings that cannot be read, hook there")
            try? files.removeItem(at: s.hookURL)
            expect(s.health == .notInstalled, "health: settings that cannot be read, no hook")
            expect(mode(s.settingsURL) == 0, "mode 000: the mode is unchanged")
            chmod(s.settingsURL, 0o600)
            expect(data(s.settingsURL) == connected, "mode 000: the bytes are unchanged")
        }
    }

    // A save that cannot finish: throws, and leaves the link, the target and no temp file.
    for kind in ["a target folder that cannot be written", "a locked target"] {
        let (_, dotfiles, s) = box()
        let real = dotfiles.appendingPathComponent("real.json")
        put(connected, real)
        link(s.settingsURL, to: real.path)
        put(oldHook, s.hookURL)
        let locked = kind == "a locked target"  // the temp file is written, then the rename over the target fails
        if locked { expect(chflags(real.path, UInt32(UF_IMMUTABLE)) == 0, "\(kind): set up") } else { chmod(dotfiles, 0o500) }
        for (what, run) in [every[1], every[3]] {  // disconnect and answers off, which both have something to write
            var threw = false
            do { try run(s) } catch { threw = true }
            expect(threw && destination(s.settingsURL) == real.path && data(real) == connected, "\(kind), \(what): throws, link and target as they were")
            expect(names(dotfiles) == ["real.json"] && data(s.hookURL) == oldHook, "\(kind), \(what): no temp file, hook untouched")
            expect(backupFiles(s).isEmpty, "\(kind), \(what): no backup left of a save that did not happen")
        }
        if locked { _ = chflags(real.path, 0) } else { chmod(dotfiles, 0o700) }
    }

    // The signature follows the link, so an edit to the file behind it is noticed.
    let (_, watchedFiles, watched) = box()
    let watchedReal = watchedFiles.appendingPathComponent("real.json")
    put(oldBytes, watchedReal)
    link(watched.settingsURL, to: watchedReal.path)
    let signature = watched.changeSignature
    put(Data("{}".utf8), watchedReal)
    expect(watched.changeSignature != signature, "signature moves when a linked settings.json is edited")

    // MARK: settings.json edited while Buddy is saving (scratch folders only)
    func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    func adding(_ key: String, _ value: Int, to settings: [String: Any]) -> [String: Any] {
        var settings = settings
        settings[key] = value
        return settings
    }
    let plain = try! HookSetup.merged(oldSettings)
    let answering = try! HookSetup.merged(oldSettings, answers: true)
    /// Each entry point with settings it has something to change in, and what it should make of the newer ones.
    let entryPoints: [(String, [String: Any], (HookSetup) throws -> Void, ([String: Any]) -> [String: Any])] = [
        ("connect", oldSettings, { try $0.connect() }, { try! HookSetup.merged($0, answers: true) }),
        ("answers off", answering, { try $0.setAnswers(false) }, { try! HookSetup.merged($0) }),
        ("approvals on", answering, { try $0.setApprovals(true) }, { try! HookSetup.merged($0, answers: true, approvals: true) }),
        ("disconnect", answering, { try $0.disconnect() }, HookSetup.unmerged),
    ]
    /// A linked, 0600 settings.json holding `settings`, with a hook file in place.
    func linked(_ settings: [String: Any]) -> (real: URL, dotfiles: URL, setup: HookSetup) {
        let (_, dotfiles, s) = box()
        let real = dotfiles.appendingPathComponent("real.json")
        put(json(settings), real, mode: 0o600)
        link(s.settingsURL, to: real.path)
        put(oldHook, s.hookURL)
        return (real, dotfiles, s)
    }
    let tidy = ["hooks", "settings.json"]  // ~/.claude with no backup and no temp file
    for (what, start, run, expected) in entryPoints {
        var (real, dotfiles, s) = linked(start)
        let newer = json(adding("injected", 1, to: start))
        var rounds: [Int] = []
        s.beforeReplace = { rounds.append($0); if $0 == 1 { try! newer.write(to: real) } }
        do { try run(s) } catch { expect(false, "one edit, \(what): threw \(error)") }
        expect(rounds == [1, 2] && same(object(real), expected(adding("injected", 1, to: start))),
               "one edit, \(what): the result holds the edit and Buddy's change")
        expect(destination(s.settingsURL) == real.path && mode(real) == 0o600, "one edit, \(what): link and mode kept")
        let kept = backupFiles(s)
        expect(kept.count == 1 && data(kept[0]) == newer && mode(kept[0]) == 0o600, "one edit, \(what): one backup, of the bytes replaced")
        expect(names(dotfiles) == ["real.json"] && names(s.claudeDir).count == 3, "one edit, \(what): no temp file left")

        var (busy, busyFiles, b) = linked(start)
        var last = Data(), tries = 0
        b.beforeReplace = { tries += 1; last = json(adding("round", $0, to: start)); try! last.write(to: busy) }
        var gaveUp = false
        do { try run(b) } catch HookSetup.SetupError.changedMeanwhile { gaveUp = true } catch { expect(false, "every round, \(what): threw \(error)") }
        expect(gaveUp && tries == HookSetup.saveRounds && data(busy) == last, "every round, \(what): gives up and leaves the last edit")
        expect(names(busyFiles) == ["real.json"] && names(b.claudeDir) == tidy, "every round, \(what): no temp file or backup left")
        expect(destination(b.settingsURL) == busy.path, "every round, \(what): the link stays")
        // connect has installed its hook by then; disconnect must not have removed it.
        expect(data(b.hookURL) == (what == "connect" ? data(fakeHook) : oldHook), "every round, \(what): the hook file is as expected")
        if what == "connect" { expect(b.health == .entryMissing, "every round, connect: health asks for a repair") }

        var (bad, badFiles, c) = linked(start)
        let garbage = Data("{ half".utf8)
        c.beforeReplace = { _ in try! garbage.write(to: bad) }
        var threw = false
        do { try run(c) } catch { threw = true }
        expect(threw && data(bad) == garbage, "invalid JSON in between, \(what): throws and leaves it")
        expect(names(badFiles) == ["real.json"] && names(c.claudeDir) == tidy, "invalid JSON in between, \(what): nothing left behind")
        expect(data(c.hookURL) == (what == "connect" ? data(fakeHook) : oldHook), "invalid JSON in between, \(what): the hook file is as expected")
    }
    // Choices are read from the newer file, not the one read first.
    let choices: [(String, [String: Any], (HookSetup) throws -> Void, [String: Any], [String: Any])] = [
        ("answers off keeps approvals just turned on", answering, { try $0.setAnswers(false) },
         try! HookSetup.merged(oldSettings, answers: true, approvals: true), try! HookSetup.merged(oldSettings, approvals: true)),
        ("approvals on keeps answers just turned off", answering, { try $0.setApprovals(true) },
         plain, try! HookSetup.merged(oldSettings, approvals: true)),
        ("connect keeps answers off in a connection just made", oldSettings, { try $0.connect() },
         adding("injected", 1, to: plain), adding("injected", 1, to: plain)),
    ]
    for (what, start, run, newer, wanted) in choices {
        var (real, _, s) = linked(start)
        s.beforeReplace = { if $0 == 1 { try! json(newer).write(to: real) } }
        do { try run(s) } catch { expect(false, "\(what): threw \(error)") }
        expect(same(object(real), wanted), "\(what)")
    }
    // Buddy's hooks removed in between: the switches must not put them back.
    let switches: [(String, (HookSetup) throws -> Void)] = [("answers on", { try $0.setAnswers(true) }), ("approvals on", { try $0.setApprovals(true) })]
    for (what, run) in switches {
        var (real, dotfiles, s) = linked(plain)
        var tries = 0
        s.beforeReplace = { _ in tries += 1; try! oldBytes.write(to: real) }
        do { try run(s) } catch { expect(false, "disconnected in between, \(what): threw \(error)") }
        expect(tries == 1 && data(real) == oldBytes, "disconnected in between, \(what): writes nothing")
        expect(names(dotfiles) == ["real.json"] && names(s.claudeDir) == tidy, "disconnected in between, \(what): nothing left behind")
    }
    var unmergeable = linked(oldSettings)
    let textHooks = json(["hooks": "off"])
    unmergeable.setup.beforeReplace = { [real = unmergeable.real] _ in try! textHooks.write(to: real) }
    var unmergeableRefused = false
    do { try unmergeable.setup.connect() } catch HookSetup.SetupError.unreadableSettings { unmergeableRefused = true } catch {}
    expect(unmergeableRefused && data(unmergeable.real) == textHooks && names(unmergeable.setup.claudeDir) == tidy,
           "hooks made unreadable in between: connect refuses and leaves it")
    // The link pointed somewhere else in between, at the same bytes.
    var (first1, moved, retargeted) = linked(oldSettings)
    let second = moved.appendingPathComponent("second.json")
    put(json(oldSettings), second)
    let firstBefore = data(first1)
    retargeted.beforeReplace = { [url = retargeted.settingsURL] in
        if $0 == 1 { try! files.removeItem(at: url); link(url, to: second.path) }
    }
    do { try retargeted.connect() } catch { expect(false, "retargeted link: connect threw \(error)") }
    expect(data(first1) == firstBefore && object(second).map(HookSetup.hasBuddy) == true && destination(retargeted.settingsURL) == second.path,
           "retargeted link: the file it now points to is the one changed")
    expect(names(moved) == ["real.json", "second.json"], "retargeted link: no temp file left")
    // A file that appears, or vanishes, while Buddy is saving.
    var created = box().setup
    created.beforeReplace = { [url = created.settingsURL] in if $0 == 1 { try! oldBytes.write(to: url) } }
    do { try created.connect() } catch { expect(false, "created in between: connect threw \(error)") }
    expect(same(object(created.settingsURL), answering), "created in between: its settings are kept")
    expect(backupFiles(created).count == 1 && backupFiles(created).first.flatMap(data) == oldBytes, "created in between: backed up")
    var deleted = box().setup
    put(oldBytes, deleted.settingsURL)
    deleted.beforeReplace = { [url = deleted.settingsURL] in if $0 == 1 { try! files.removeItem(at: url) } }
    do { try deleted.connect() } catch { expect(false, "deleted in between: connect threw \(error)") }
    expect(same(object(deleted.settingsURL), try! HookSetup.merged([:], answers: true)) && names(deleted.claudeDir) == tidy,
           "deleted in between: what was deleted does not come back, and there is nothing to back up")

    // MARK: scripts/hooks.py refuses a settings.json that changed while it worked
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/hooks.py")
    // Runs the script with an edit made right after it has read the settings.
    let driver = """
    import sys
    script, action, newer = sys.argv[1:4]
    module = {"__name__": "hooks", "__file__": script}
    exec(compile(open(script).read(), script, "exec"), module)
    strip = module["strip"]
    def strip_then_edit(settings):
        strip(settings)
        if newer:
            module["SETTINGS"].write_text(newer)
    module["strip"] = strip_then_edit
    sys.argv = [script, action]
    module["main"]()
    """
    for action in ["install", "uninstall"] {
        for newer in [#"{"injected":1}"#, ""] {
            let (root, _, s) = box()
            put(json(action == "install" ? oldSettings : answering), s.settingsURL)  // something to change
            put(oldHook, s.hookURL)
            let oldScript = s.claudeDir.appendingPathComponent("hooks/buddy-hook.sh")
            put(oldHook, oldScript)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["python3", "-c", driver, script.path, action, newer]
            p.environment = ProcessInfo.processInfo.environment.merging(["HOME": root.path]) { _, new in new }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit() } catch { expect(false, "hooks.py \(action): did not run: \(error)") }
            if newer.isEmpty {
                expect(p.terminationStatus == 0 && !files.fileExists(atPath: oldScript.path), "hooks.py \(action), no edit: succeeds")
                expect(files.fileExists(atPath: s.hookURL.path) == (action == "install"), "hooks.py \(action), no edit: hook file")
            } else {
                expect(p.terminationStatus == 1 && data(s.settingsURL) == Data(newer.utf8), "hooks.py \(action): a changed file is refused")
                expect(backupFiles(s).isEmpty && files.fileExists(atPath: oldScript.path) && files.fileExists(atPath: s.hookURL.path),
                       "hooks.py \(action): no backup, and no hook file is removed")
            }
        }
    }

    // MARK: hook health (scratch home only)
    let healthDir = scratch.appendingPathComponent("health-home/.claude", isDirectory: true)
    let healthBundled = scratch.appendingPathComponent("health-bundled-hook")
    try! Data("#!/bin/sh\necho new\n".utf8).write(to: healthBundled)
    func healthNow() -> HookSetup.Health { HookSetup.health(claudeDir: healthDir, bundledHook: healthBundled) }
    expect(healthNow() == .notInstalled, "health: nothing installed yet")
    let healthSetup = HookSetup(claudeDir: healthDir, bundledHook: healthBundled)
    try! healthSetup.connect()
    expect(healthNow() == .healthy && !healthNow().needsRepair, "health: connected is healthy")
    let healthSig = healthSetup.changeSignature
    try! Data("#!/bin/sh\necho old\n".utf8).write(to: healthSetup.hookURL)
    expect(healthNow() == .binaryStale && healthNow().needsRepair, "health: a different hook binary is stale")
    expect(healthSetup.changeSignature != healthSig, "health: signature moves when the hook changes")
    try! healthSetup.connect()
    expect(healthNow() == .healthy, "health: connect repairs a stale hook")
    try! FileManager.default.removeItem(at: healthSetup.hookURL)
    expect(healthNow() == .binaryMissing, "health: entry present, binary missing")
    try! healthSetup.connect()
    try! Data("{}".utf8).write(to: healthSetup.settingsURL)
    expect(healthNow() == .entryMissing, "health: binary present, settings entry removed")
    try! Data("not json".utf8).write(to: healthSetup.settingsURL)
    expect(healthNow() == .entryMissing, "health: unreadable settings counts as entry missing")
    expect(HookSetup.health(claudeDir: healthDir, bundledHook: nil) == .entryMissing, "health: no bundled hook never reads as stale")
    try! Data("{}".utf8).write(to: healthSetup.settingsURL)
    try! healthSetup.connect()
    expect(HookSetup.health(claudeDir: healthDir, bundledHook: nil) == .healthy, "health: no bundled hook, connected is healthy")
    // MARK: a failed change says why, and the switches show the real state (scratch folders only)
    typealias Failed = HookSetup.SetupError
    let did = "Buddy did not change"
    let jsonError: Error = { do { _ = try JSONSerialization.jsonObject(with: Data("{ half".utf8)); return Failed.missingHook } catch { return error } }()
    let denied: Error = POSIXError(.EACCES)
    let causes: [(String, Error, [String])] = [
        ("missing hook", Failed.missingHook, ["missing its hook program", "Download Buddy again"]),
        ("unreadable settings", Failed.unreadableSettings, ["not laid out as Buddy expects", "Fix it, then try again."]),
        ("changed meanwhile", Failed.changedMeanwhile, ["kept changing", "Try again in a moment."]),
        ("not connected", Failed.notConnected, ["is not in", "Press Connect on the Status tab."]),
        ("invalid JSON", jsonError, ["is not valid JSON", "Fix it, then try again."]),
        ("permission", denied, [denied.localizedDescription + ". " + did, "read and write", "then try again."]),
        ("hook not copied", Failed.hookNotCopied(denied), [denied.localizedDescription + ". Buddy could not copy its hook into ~/.claude/hooks", "did not change ~/.claude/settings.json", "that folder, then try again."]),
    ]
    for (what, error, parts) in causes {
        let words = HookSetup.failureWords(error)
        expect(parts.allSatisfy(words.contains), "words, \(what): \(words)")
        expect(what == "not connected" || what == "hook not copied" || words.contains(did), "words, \(what): says settings.json was not changed")
        expect(!words.contains("\u{2014}") && !words.contains("backup") && !words.lowercased().contains("nothing was"), "words, \(what): no claim that may be false")
    }
    let fileError = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
    expect(HookSetup.failureWords(fileError).hasPrefix(fileError.localizedDescription), "words: a file error keeps the system's description")

    typealias Control = HookConnection.Control
    let changes: [(String, Control, (inout HookConnection, Bool) -> Void, (HookConnection) -> Bool)] = [
        ("answers", .answers, { $0.setAnswers($1) }, { $0.answers }),
        ("approvals", .approvals, { $0.setApprovals($1) }, { $0.approvals }),
    ]
    /// A connection on a scratch home with both switches as given, read once.
    func connection(_ on: Bool) -> HookConnection {
        let s = box().setup
        put(json(try! HookSetup.merged(oldSettings, answers: on, approvals: on)), s.settingsURL)
        try! files.copyItem(at: fakeHook, to: s.hookURL)
        var c = HookConnection(setup: s)
        c.refresh()
        return c
    }
    /// Each breaks a connected home so the next save throws, and returns how to mend it.
    let breakages: [(String, (inout HookConnection) -> () -> Void, String)] = [
        ("an event that is not a list", { c in
            let url = c.setup.settingsURL, good = data(url)!
            var settings = object(url)!
            var hooks = settings["hooks"] as! [String: Any]
            hooks["Stop"] = "off"
            settings["hooks"] = hooks
            put(json(settings), url)
            return { put(good, url) }
        }, "not laid out"),
        ("invalid JSON", { c in
            let url = c.setup.settingsURL, good = data(url)!
            put(Data("{ half".utf8), url)
            return { put(good, url) }
        }, "not valid JSON"),
        ("a folder that cannot be written", { c in
            let dir = c.setup.claudeDir
            chmod(dir, 0o500)
            return { chmod(dir, 0o700) }
        }, "read and write"),
        ("a file that keeps changing", { c in
            let url = c.setup.settingsURL
            var settings = object(url)!
            c.setup.beforeReplace = { settings["round"] = $0; try! json(settings).write(to: url) }
            return {}
        }, "kept changing"),
    ]
    for (name, control, set, value) in changes {
        for (breakage, damage, words) in breakages {
            for wasOn in [true, false] {
                let what = "\(name) turned \(wasOn ? "off" : "on"), \(breakage)"
                var c = connection(wasOn)
                expect(value(c) == wasOn && c.failure == nil, "\(what): set up")
                let mend = damage(&c)
                var before = data(c.setup.settingsURL)!
                set(&c, !wasOn)
                if breakage == "a file that keeps changing" { before = data(c.setup.settingsURL)!; c.setup.beforeReplace = nil }
                expect(c.failure?.control == control && c.failure?.message.contains(words) == true, "\(what): says why, got \(c.failure?.message ?? "nothing")")
                expect(value(c) == wasOn, "\(what): the switch stays as it was")
                expect(data(c.setup.settingsURL) == before, "\(what): settings.json is byte for byte the same")
                c.refresh()
                expect(c.failure != nil && value(c) == wasOn, "\(what): the next look keeps the message")
                mend()
                set(&c, !wasOn)
                expect(c.failure == nil && value(c) == !wasOn, "\(what): a success clears it")
            }
        }
        // Switching on with Buddy's entries gone, or with `hooks` that cannot hold them, is not a silent nothing.
        for (settings, words) in [(oldBytes, "Press Connect"), (json(["hooks": "off"]), "not laid out")] {
            var c = connection(false)
            put(settings, c.setup.settingsURL)
            set(&c, true)
            expect(c.failure?.message.contains(words) == true && !value(c) && data(c.setup.settingsURL) == settings, "\(name) on with no entry: \(words)")
            expect(!c.connected, "\(name) on with no entry: the message is there with the switch disabled")
            set(&c, false)
            expect(c.failure == nil && !value(c) && data(c.setup.settingsURL) == settings, "\(name) off with no entry: already off")
        }
        // The message goes when the file is fixed, without another click.
        var c = connection(true)
        let mend = breakages[1].1(&c)
        set(&c, false)
        expect(c.failure != nil, "\(name): failed")
        mend()
        c.refresh()
        expect(c.failure == nil && value(c), "\(name): a fixed file clears the message")
    }

    // Connect.
    let broken: [(String, Data?, String)] = [
        ("invalid JSON", Data("{ half".utf8), "not valid JSON"),
        ("not an object", Data("[]".utf8), "not laid out"),
        ("hooks not an object", json(["hooks": "off"]), "not laid out"),
        ("a dangling link", nil, "is a link"),
    ]
    for (what, content, words) in broken {
        let (_, dotfiles, s) = box()
        if let content { put(content, s.settingsURL) } else { link(s.settingsURL, to: dotfiles.appendingPathComponent("gone.json").path) }
        var c = HookConnection(setup: s)
        c.refresh()
        c.connect()
        expect(c.failure?.control == .connect && c.failure?.message.contains(words) == true, "connect, \(what): \(c.failure?.message ?? "nothing")")
        expect(content.map { data(s.settingsURL) == $0 } ?? (destination(s.settingsURL) != nil), "connect, \(what): settings.json as it was")
        c.refresh()
        expect(c.failure != nil && !c.connected, "connect, \(what): the message stays")
        try? files.removeItem(at: s.settingsURL)
        put(oldBytes, s.settingsURL)
        c.refresh()
        expect(c.failure == nil, "connect, \(what): gone once the file is fixed")
        c.connect()
        expect(c.failure == nil && c.connected && c.answers, "connect, \(what): then connects")
    }
    var bare = box().setup
    bare = HookSetup(claudeDir: bare.claudeDir, bundledHook: nil)
    put(oldBytes, bare.settingsURL)
    var noHook = HookConnection(setup: bare)
    noHook.connect()
    expect(noHook.failure?.message == HookSetup.failureWords(Failed.missingHook) && data(bare.settingsURL) == oldBytes, "connect, no bundled hook: says so")
    // A connect that gives up has already copied the hook: the message must outlast its own refresh.
    var half = box().setup
    put(oldBytes, half.settingsURL)
    chmod(half.claudeDir, 0o500)
    var halfway = HookConnection(setup: half)
    halfway.refresh()
    halfway.connect()
    expect(files.fileExists(atPath: half.hookURL.path) && halfway.failure != nil && data(half.settingsURL) == oldBytes,
           "connect, folder that cannot be written: hook copied, settings untouched, message shown")
    halfway.refresh()
    expect(halfway.failure != nil, "connect, folder that cannot be written: the message stays")
    chmod(half.claudeDir, 0o700)
    halfway.connect()
    expect(halfway.failure == nil && halfway.connected, "connect, folder mended: clears")

    // Disconnect.
    for (breakage, damage, words) in breakages where breakage != "an event that is not a list" {
        var c = connection(true)
        let mend = damage(&c)
        var before = data(c.setup.settingsURL)!
        c.disconnect()
        if breakage == "a file that keeps changing" { before = data(c.setup.settingsURL)!; c.setup.beforeReplace = nil }
        expect(c.failure?.control == .disconnect && c.failure?.message.contains(words) == true, "disconnect, \(breakage): \(c.failure?.message ?? "nothing")")
        expect(data(c.setup.settingsURL) == before && files.fileExists(atPath: c.setup.hookURL.path), "disconnect, \(breakage): settings and hook stay")
        expect(c.answers, "disconnect, \(breakage): the switches stay")
        mend()
        c.disconnect()
        expect(c.failure == nil && !c.connected && !c.answers, "disconnect, \(breakage): then disconnects")
    }

    // The quiet refresh after an update.
    var outdated = connection(true)
    let hooksDir = outdated.setup.hookURL.deletingLastPathComponent()
    put(Data("older\n".utf8), outdated.setup.hookURL)
    chmod(hooksDir, 0o500)
    outdated.updateHook()
    expect(outdated.failure?.control == .connect && outdated.failure?.message.contains("into ~/.claude/hooks") == true && outdated.health == .binaryStale,
           "hook refresh that fails: says why where the banner shows")
    let settingsBefore = data(outdated.setup.settingsURL)
    outdated.connect()
    expect(outdated.failure?.message.contains("into ~/.claude/hooks") == true && data(outdated.setup.settingsURL) == settingsBefore,
           "connect with a hooks folder that cannot be written: names that folder, settings untouched")
    chmod(hooksDir, 0o700)
    outdated.updateHook()
    expect(outdated.failure == nil && outdated.health == .healthy, "hook refresh that works: clears")

    // MARK: launch action after an update
    typealias LA = HookSetup.LaunchAction
    expect(HookSetup.launchAction(lastSeenVersion: "1 (1)", currentVersion: "2 (2)", health: .binaryStale) == LA.silentRefresh, "launch: updated app + stale hook refreshes silently")
    expect(HookSetup.launchAction(lastSeenVersion: nil, currentVersion: "2 (2)", health: .binaryStale) == LA.silentRefresh, "launch: first launch + stale hook refreshes silently")
    expect(HookSetup.launchAction(lastSeenVersion: "2 (2)", currentVersion: "2 (2)", health: .binaryStale) == LA.showBanner, "launch: same version + stale hook shows the banner")
    expect(HookSetup.launchAction(lastSeenVersion: "1 (1)", currentVersion: "2 (2)", health: .entryMissing) == LA.showBanner, "launch: entry missing shows the banner even after an update")
    expect(HookSetup.launchAction(lastSeenVersion: nil, currentVersion: "2 (2)", health: .entryMissing) == LA.showBanner, "launch: entry missing on first launch shows the banner")
    expect(HookSetup.launchAction(lastSeenVersion: "1 (1)", currentVersion: "2 (2)", health: .binaryMissing) == LA.showBanner, "launch: binary missing shows the banner")
    expect(HookSetup.launchAction(lastSeenVersion: "1 (1)", currentVersion: "2 (2)", health: .healthy) == LA.nothing, "launch: healthy does nothing")
    expect(HookSetup.launchAction(lastSeenVersion: "1 (1)", currentVersion: "2 (2)", health: .notInstalled) == LA.nothing, "launch: not installed does nothing")
    // end to end on a scratch home: silent refresh leaves the hook healthy
    try! Data("#!/bin/sh\necho old\n".utf8).write(to: healthSetup.hookURL)
    let launchHealth = HookSetup.health(claudeDir: healthDir, bundledHook: healthBundled)
    if HookSetup.launchAction(lastSeenVersion: "1", currentVersion: "2", health: launchHealth) == .silentRefresh {
        try! healthSetup.installHook(from: healthBundled)
    }
    expect(healthNow() == .healthy, "launch: silent refresh makes a stale hook healthy")
    // MARK: Accessibility notice (trust is injected; the real permission API is never called)
    typealias AXN = AccessibilityNotice
    expect(AXN.needed(autoOn: false, continueNow: false, trusted: false) == nil, "ax notice: both features off, untrusted shows nothing")
    expect(AXN.needed(autoOn: false, continueNow: false, trusted: true) == nil, "ax notice: both features off, trusted shows nothing")
    expect(AXN.needed(autoOn: true, continueNow: false, trusted: true) == nil, "ax notice: Auto on and trusted shows nothing")
    expect(AXN.needed(autoOn: false, continueNow: true, trusted: true) == nil, "ax notice: Continue now and trusted shows nothing")
    let axAuto = AXN.needed(autoOn: true, continueNow: false, trusted: false)
    expect(axAuto != nil && axAuto!.detail.hasPrefix("Auto-continue needs"), "ax notice: Auto on and untrusted shows the notice")
    let axNow = AXN.needed(autoOn: false, continueNow: true, trusted: false)
    expect(axNow != nil && axNow!.detail.hasPrefix("Continue now needs"), "ax notice: Continue now and untrusted shows the notice")
    expect(AXN.needed(autoOn: true, continueNow: true, trusted: false)?.detail.hasPrefix("Auto-continue and Continue now") == true, "ax notice: both on and untrusted names both")
    expect(axAuto?.title == "Buddy can't type: Accessibility is off" && axAuto?.button == "Open Privacy Settings", "ax notice: wording")
    expect(AXN.settingsURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility", "ax notice: opens the Accessibility pane")
    // MARK: Accessibility trust is read at launch and whenever the list opens
    var axTrust = false
    var axReads = 0
    var axMon = AccessibilityMonitor(check: { axReads += 1; return axTrust })
    expect(axReads == 1 && axMon.trusted == false, "ax monitor: reads trust at launch")
    axTrust = true
    expect(axMon.update(open: false) == false && axMon.trusted == false && axReads == 1, "ax monitor: closed list does not re-read")
    expect(axMon.update(open: true) == true && axMon.trusted == true && axReads == 2, "ax monitor: auto-open picks up a grant made while closed")
    axTrust = false
    expect(axMon.update(open: true) == false && axMon.trusted == true && axReads == 2, "ax monitor: staying open does not re-read")
    _ = axMon.update(open: false)
    expect(axMon.update(open: true) == true && axMon.trusted == false && axReads == 3, "ax monitor: reopening picks up a revoke")
    var axMon2 = AccessibilityMonitor(check: { true })
    expect(axMon2.trusted == true && axMon2.update(open: true) == false, "ax monitor: unchanged trust reports no change")
    // MARK: Accessibility watcher: polls only while the list is open
    var wTrust = false
    var wReads = 0
    var wChanges = 0
    let watcher = AccessibilityWatcher(interval: 60, check: { wReads += 1; return wTrust })
    watcher.onChange = { wChanges += 1 }
    expect(!watcher.isPolling && !watcher.trusted, "ax watcher: no timer while closed")
    wTrust = true
    watcher.tick()
    expect(wReads == 1 && !watcher.trusted, "ax watcher: a tick on a closed list does not read")
    watcher.update(open: true)
    expect(watcher.isPolling && watcher.trusted && wChanges == 1, "ax watcher: opening starts the timer and picks up a grant")
    wTrust = false
    watcher.tick()
    expect(!watcher.trusted && wChanges == 2, "ax watcher: a tick picks up a revoke while open")
    watcher.tick()
    expect(wChanges == 2, "ax watcher: an unchanged tick reports nothing")
    watcher.update(open: true)
    expect(watcher.isPolling, "ax watcher: staying open keeps one timer")
    watcher.update(open: false)
    let readsClosed = wReads
    wTrust = true
    watcher.tick()
    expect(!watcher.isPolling && wReads == readsClosed && !watcher.trusted, "ax watcher: closing stops the timer and reads stop")
    // MARK: Jump fallback message (decision is pure; nothing is opened)
    struct JumpFail: Error {}
    typealias JO = Jump.Outcome
    expect(JO.forDeepLink(claudeRunning: true, openError: nil) == .opened, "jump: link opened")
    expect(JO.opened.message == nil, "jump: success says nothing")
    expect(JO.forDeepLink(claudeRunning: true, openError: JumpFail()) == .fellBackToApp, "jump: link failed falls back to the app")
    expect(JO.fellBackToApp.message == "Opened Claude; couldn't open that chat", "jump: fallback wording")
    expect(JO.forDeepLink(claudeRunning: false, openError: nil) == .notRunning && JO.notRunning.message != nil, "jump: Claude not running says so")
    let jumpStore = Store()
    jumpStore.showJumpNotice(JO.opened.message)
    expect(jumpStore.jumpNotice == nil, "jump: success shows no notice")
    jumpStore.showJumpNotice(JO.fellBackToApp.message)
    expect(jumpStore.jumpNotice == "Opened Claude; couldn't open that chat", "jump: fallback shows the notice")
    // MARK: Auto continues each chat at its own reset (2026-10-20: chats paused together reset
    // at 8:50 and 9:40 PM, and the old single countdown waited for the later one)
    var autoClock = at("2026-10-20 20:40", "America/New_York")
    var autoHanded: [[String]] = []
    let auto = Store(defaults: defaults, sound: { _ in }, now: { autoClock }, titles: titles)
    auto.onContinue = { sessions, manual in if !manual { autoHanded.append(sessions.map(\.id).sorted()) } }
    defaults.set(true, forKey: "autoTypeContinue")
    let appHost2 = "com.anthropic.claudefordesktop\tlocal_aaa-1\t"
    func pauseEvent(_ id: String, _ reset: String, host: String) -> [HookEvent] {
        [event(#"{"hook_event_name":"UserPromptSubmit","session_id":"\#(id)","prompt":"work"}"#, host: host, at: autoClock),
         event(#"{"hook_event_name":"StopFailure","session_id":"\#(id)","error":"rate_limit","last_assistant_message":"You've hit your session limit · resets \#(reset) (America/New_York)"}"#, host: host, at: autoClock)]
    }
    auto.apply(pauseEvent("early", "8:50pm", host: appHost2) + pauseEvent("late", "9:40pm", host: appHost2)
               + pauseEvent("term", "8:50pm", host: "com.apple.Terminal\t\tttys004"))
    expect(auto.limitResetsAt == at("2026-10-20 20:50", "America/New_York"), "countdown shows the next reset, not the last")
    expect(auto.autoContinueAt == at("2026-10-20 20:51", "America/New_York"), "a Claude app chat is due one minute after its own reset")
    autoClock = at("2026-10-20 20:51", "America/New_York")
    auto.runAutoContinue()
    expect(autoHanded == [["early"]], "8:51: only the chat whose limit reset is continued, got \(autoHanded)")
    expect(auto.limitHasReset && auto.limitResetsAt == at("2026-10-20 21:40", "America/New_York"), "banner: one ready, counting to the next")
    autoClock = at("2026-10-20 20:56", "America/New_York")
    auto.runAutoContinue()
    expect(autoHanded.last == ["early", "term"], "8:56: the terminal session (six-minute wait) and a retry of the still-paused chat, got \(autoHanded)")
    autoClock = at("2026-10-20 21:41", "America/New_York")
    auto.runAutoContinue()
    expect(autoHanded.last?.contains("late") == true, "9:41: the later chat at its own reset, got \(String(describing: autoHanded.last))")
    for minute in stride(from: 45, through: 59, by: 3) {
        autoClock = at("2026-10-20 21:\(minute)", "America/New_York")
        auto.runAutoContinue()
    }
    let earlyTries = autoHanded.filter { $0.contains("early") }.count
    expect(earlyTries == 3 && auto.sessions["early"]?.continueAttempts == 3, "at most three tries per chat, got \(earlyTries)")

    // MARK: Skipped tries don't count, and unlocking retries them at once (2026-10-22: the Mac
    // locked overnight and the tries ran out without ever reaching the chats)
    var lockClock = at("2026-10-21 21:22", "America/New_York")
    var lockHanded = 0
    let locked = Store(defaults: defaults, sound: { _ in }, now: { lockClock }, titles: titles)
    locked.onContinue = { sessions, manual in if !manual { lockHanded += 1; sessions.forEach { locked.continueSkipped($0.id) } } }
    locked.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"night","prompt":"work"}"#, host: appHost2, at: lockClock),
                  event(#"{"hook_event_name":"StopFailure","session_id":"night","error":"rate_limit","last_assistant_message":"You've hit your session limit · resets 12:20am (America/New_York)"}"#, host: appHost2, at: lockClock)])
    for minute in stride(from: 21, through: 57, by: 3) {
        lockClock = at("2026-10-22 00:\(minute)", "America/New_York")
        locked.runAutoContinue()
    }
    expect(lockHanded == 13 && locked.sessions["night"]?.continueAttempts == 0,
           "skipped tries (locked screen) keep coming every 3 minutes and use up none of the three, got \(lockHanded) tries, \(locked.sessions["night"]?.continueAttempts ?? -1) counted")
    lockClock = at("2026-10-22 01:00", "America/New_York")
    locked.runAutoContinue()
    expect(lockHanded == 14, "a try is due again after the gap")
    lockClock = at("2026-10-22 01:01", "America/New_York")
    locked.screenUnlocked()
    expect(lockHanded == 15, "unlocking retries a skipped chat at once, without waiting for the gap")
    locked.onContinue = { _, manual in if !manual { lockHanded += 1 } }  // this time it reaches the chat
    lockClock = at("2026-10-22 01:05", "America/New_York")
    locked.runAutoContinue()
    expect(locked.sessions["night"]?.continueAttempts == 1, "a try that reaches the chat counts")
    defaults.set(true, forKey: "keepAwakeForAuto")
    expect(locked.keepAwakeOn && locked.autoContinuePending, "keep-awake wants the display on while Auto still has a chat to try")
    defaults.set(false, forKey: "autoTypeContinue")
    expect(!locked.autoContinuePending, "nothing pending once Auto is off")
    defaults.set(true, forKey: "autoTypeContinue")
    defaults.removeObject(forKey: "keepAwakeForAuto")

    // A pause from yesterday is left alone; a rescan of the same pause keeps the count.
    let rescanStore = Store(defaults: defaults, sound: { _ in }, now: { autoClock }, titles: titles)
    var stale = auto.sessions["early"]!
    stale.fromScan = true
    stale.limitResetsAt = at("2026-10-19 08:00", "America/New_York")
    stale.continueAttempts = 0
    stale.lastContinueAttempt = nil
    rescanStore.adoptScan([stale])
    expect(rescanStore.autoContinueAt == nil, "Auto ignores a chat whose limit reset over 12 hours ago")
    var fresh = stale
    fresh.limitResetsAt = at("2026-10-20 21:58", "America/New_York")
    rescanStore.adoptScan([fresh])
    autoClock = at("2026-10-20 21:59", "America/New_York")
    var scanHanded = 0
    rescanStore.onContinue = { _, manual in if !manual { scanHanded += 1 } }
    rescanStore.runAutoContinue()
    rescanStore.adoptScan([fresh])  // the 10-minute rescan finds the same pause
    expect(rescanStore.sessions[fresh.id]?.continueAttempts == 1 && scanHanded == 1, "rescan keeps the attempt count")
    defaults.removeObject(forKey: "autoTypeContinue")

    // MARK: list order: orange, then green, then blue, even after hovering marks green as seen
    let orderClock = Date()
    let order = Store(defaults: defaults, sound: { _ in }, now: { orderClock }, titles: titles)
    order.apply([
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"green","prompt":"a"}"#, at: orderClock.addingTimeInterval(-300)),
        event(#"{"hook_event_name":"Stop","session_id":"green"}"#, at: orderClock.addingTimeInterval(-200)),
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"blue","prompt":"b"}"#, at: orderClock.addingTimeInterval(-10)),
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"orange","prompt":"c"}"#, at: orderClock.addingTimeInterval(-400)),
        event(#"{"hook_event_name":"PermissionRequest","session_id":"orange","tool_name":"Bash","tool_input":{}}"#, at: orderClock.addingTimeInterval(-390)),
    ])
    expect(order.ordered.map(\.id) == ["orange", "green", "blue"], "orange, green, blue, got \(order.ordered.map(\.id))")
    order.markFinishedSeen()
    expect(order.ordered.map(\.id) == ["orange", "green", "blue"], "green stays above blue after hovering, got \(order.ordered.map(\.id))")

    // MARK: settings: two sounds, the old single switch carried over, retries switchable
    let soundDefaults = UserDefaults(suiteName: scratchSuite("buddy-tests-sound-\(UUID().uuidString)"))!
    soundDefaults.set(true, forKey: "muted")  // a pre-0.4 "Sounds off"
    var heard: [String] = []
    let soundClock = Date()
    let sounds = Store(defaults: soundDefaults, sound: { heard.append($0) }, now: { soundClock }, titles: titles)
    expect(!sounds.soundForAttention && !sounds.soundForDone && soundDefaults.object(forKey: "muted") == nil,
           "the old Sounds off becomes both sounds off, once")
    sounds.soundForAttention = true
    sounds.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"S1","prompt":"x"}"#, at: soundClock),
                  event(#"{"hook_event_name":"PermissionRequest","session_id":"S1","tool_name":"Bash","tool_input":{}}"#, at: soundClock),
                  event(#"{"hook_event_name":"Stop","session_id":"S1"}"#, at: soundClock)])
    expect(heard == ["Ping"], "only the needs-you sound plays, got \(heard)")
    sounds.retryConnectionsOn = false
    var retriedWhileOff = 0
    sounds.onRetry = { _ in retriedWhileOff += 1 }
    sounds.apply([event(#"{"hook_event_name":"StopFailure","session_id":"S2","error":"server_error","last_assistant_message":"API Error: Connection lost mid-response."}"#, at: soundClock)])
    sounds.retryDisconnected(fresh: true)
    expect(retriedWhileOff == 0, "no automatic retries when the setting is off")

    // MARK: usage estimate and exact usage parsing
    expect(UsageEstimate.weight(model: "claude-sonnet-4-5", input: 100, output: 10, cacheWrite: 0, cacheRead: 1000) == 250,
           "weights: input 1, output 5, cache read 0.1 (Sonnet)")
    expect(abs(UsageEstimate.weight(model: "claude-opus-5-5", input: 100, output: 0, cacheWrite: 0, cacheRead: 0) - 167) < 0.01, "Opus counts 1.67x")
    let base = at("2026-10-21 08:00", "America/New_York")
    func estReply(_ minutes: Double, _ w: Double) -> UsageReply { UsageReply(date: base.addingTimeInterval(minutes * 60), weight: w) }
    // One past limit: window 08:00-13:00 hit at 12:00 after 1000 units.
    let pastLimit = UsageLimit(hitAt: base.addingTimeInterval(4 * 3600), resetsAt: base.addingTimeInterval(5 * 3600))
    let replies = [estReply(10, 400), estReply(120, 600), estReply(310, 100), estReply(330, 150)]  // 13:10 and 13:30 start a new window
    expect(UsageEstimate.capacity(replies: replies, limits: [pastLimit]) == 1000, "capacity is what the limit took")
    let afternoon = base.addingTimeInterval(6 * 3600)  // 14:00
    let win = UsageEstimate.currentWindow(replies: replies, limits: [pastLimit], now: afternoon)
    expect(win?.start == base.addingTimeInterval(310 * 60) && win?.end == base.addingTimeInterval(610 * 60), "window starts at the first reply after the reset")
    let est = UsageEstimate.reading(replies: replies, limits: [pastLimit], now: afternoon)
    expect(est.session?.percent == 25 && !est.exact, "250 of 1000 = 25%, got \(String(describing: est.session?.percent))")
    expect(UsageEstimate.reading(replies: replies, limits: [], now: afternoon).session == nil, "no estimate before any limit")
    let pending = UsageEstimate.currentWindow(replies: replies, limits: [pastLimit], now: base.addingTimeInterval(4.5 * 3600))
    expect(pending?.end == pastLimit.resetsAt, "while limited, the window is the one the limit names")

    // The scanner counts a streamed reply once and uses session limits only.
    let usageProjects = scratch.appendingPathComponent("usage/projects/-p", isDirectory: true)
    try! FileManager.default.createDirectory(at: usageProjects, withIntermediateDirectories: true)
    let iso2 = ISO8601DateFormatter()
    let t = Date().addingTimeInterval(-3600)
    func usageLine(_ id: String, _ out: Int, _ date: Date) -> String {
        #"{"type":"assistant","timestamp":"\#(iso2.string(from: date))","message":{"id":"\#(id)","model":"claude-sonnet-4-5","usage":{"input_tokens":0,"output_tokens":\#(out),"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"#
    }
    let weeklyLimit = #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","timestamp":"\#(iso2.string(from: t))","message":{"content":[{"type":"text","text":"You've hit your weekly limit · resets Oct 30, 9am (America/Chicago)"}]}}"#
    try! ([usageLine("m1", 10, t), usageLine("m1", 40, t), usageLine("m2", 20, t), weeklyLimit].joined(separator: "\n") + "\n")
        .write(to: usageProjects.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
    _ = UsageScanner(projectsRoot: scratch.appendingPathComponent("usage/projects")).scan()  // no session limit: no estimate, no crash
    expect(true, "scanner runs on synthetic transcripts")

    let exactJSON = #"{"five_hour":{"utilization":42.5,"resets_at":"2026-10-21T18:20:00+00:00"},"seven_day":{"utilization":17,"resets_at":"2026-10-25T13:00:00+00:00"},"seven_day_opus":null}"#
    let exactReading = ExactUsage.parse(Data(exactJSON.utf8))
    expect(exactReading?.exact == true && exactReading?.session?.percent == 42.5 && exactReading?.week?.percent == 17, "exact usage parses")
    expect(ExactUsage.parse(Data(#"{"error":"x"}"#.utf8)) == nil, "unexpected answers are rejected")
    expect(ExactUsage.Failure.noSignIn.signInHelps && ExactUsage.Failure.expired.signInHelps
           && ExactUsage.Failure.refused(401).signInHelps, "sign-in failures offer Sign In")
    expect(!ExactUsage.Failure.keychainDenied.signInHelps, "a refused keychain prompt does not offer Sign In")
    expect(!ExactUsage.Failure.offline.signInHelps && !ExactUsage.Failure.unreadable.signInHelps,
           "network and format failures do not offer Sign In")

    // MARK: exact usage, rate limits (injected answers and clock; fetch() is never called)
    do {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ s: TimeInterval) -> Date { start.addingTimeInterval(s) }
        func body(session: TimeInterval, week: TimeInterval) -> Data {
            let f = ISO8601DateFormatter()
            return Data(#"{"five_hour":{"utilization":40,"resets_at":"\#(f.string(from: at(session)))"},"seven_day":{"utilization":17,"resets_at":"\#(f.string(from: at(week)))"}}"#.utf8)
        }
        func answer(_ status: Int, _ headers: [String: String] = [:], _ data: Data = Data(), at s: TimeInterval = 0) -> Result<UsageReading, ExactUsage.Failure> {
            ExactUsage.answer(status: status, headers: headers, body: data, now: at(s))
        }
        let good = body(session: 4 * 3600, week: 3 * 86400)
        let local = UsageReading(session: .init(percent: 5, resetsAt: nil), week: nil, exact: false)

        // What an answer means.
        if case .failure(let f) = answer(429) {
            expect(!f.signInHelps, "a 429 does not offer Sign In")
            expect(f.message == "Anthropic is limiting usage requests right now. Buddy will try again by itself.", "429 message: \(f.message)")
            expect(!f.message.lowercased().contains("sign") && !f.message.contains("Terminal"), "429 gives no sign-in advice")
        } else { expect(false, "a 429 is a failure") }
        if case .failure(let f) = answer(401) {
            expect(f == .refused(401) && f.signInHelps && f.message.contains("refresh the sign-in"), "401 keeps its sign-in advice")
        } else { expect(false, "a 401 is a failure") }
        if case .failure(let f) = answer(503) {
            expect(!f.signInHelps && !f.message.contains("sign-in"), "a 5xx gives no sign-in advice")
        } else { expect(false, "a 503 is a failure") }
        expect((try? answer(200, [:], good).get())?.session?.percent == 40, "200 parses")
        expect(answer(200, [:], Data("{}".utf8)) == .failure(.unreadable), "200 with another shape is unreadable")

        // Retry-After.
        func after(_ v: String?) -> TimeInterval? { ExactUsage.retryAfter(v, now: start) }
        expect(after("600") == 600 && after(" 90 ") == 90, "Retry-After seconds")
        expect(after("5") == 60 && after("999999") == 3600 && after(String(repeating: "9", count: 400)) == 3600, "Retry-After clamped")
        for junk in [nil, "", "0", "-30", "1.5", "nan", "inf", "soon"] { expect(after(junk) == nil, "Retry-After ignores \(junk ?? "nil")") }
        let http = DateFormatter()
        http.locale = Locale(identifier: "en_US_POSIX"); http.timeZone = TimeZone(identifier: "GMT")
        http.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        expect(after(http.string(from: at(900))) == 900, "Retry-After HTTP date")
        expect(after(http.string(from: at(-900))) == nil, "a past Retry-After date is ignored")
        expect(answer(429, ["retry-after": "700"]) == .failure(.rateLimited(retryAfter: 700)), "header name in any case")

        // Waits: no ticket until they are over, longer each 429 in a row, capped, reset by a success.
        var gate = ExactUsageGate()
        var clock: TimeInterval = 0
        func ask(_ result: Result<UsageReading, ExactUsage.Failure>) -> (reading: UsageReading, log: String?)? {
            guard let t = gate.begin(now: at(clock)) else { return nil }
            return gate.finish(t, result, local: local, now: at(clock))
        }
        func waited() -> TimeInterval { (gate.waitUntil ?? at(clock)).timeIntervalSince(at(clock)) }
        var waits: [TimeInterval] = [], logs = 0
        for _ in 0..<5 {
            let out = ask(answer(429))
            if out?.log != nil { logs += 1 }
            waits.append(waited())
            let w = waited()
            expect(gate.begin(now: at(clock + w - 1)) == nil, "no request during the wait")
            clock += w
        }
        expect(waits == [300, 600, 1200, 1800, 1800], "backoff doubles to a cap: \(waits)")
        expect(logs == 1, "a run of 429s is logged once, got \(logs)")
        expect(ask(answer(200, [:], good)) != nil && gate.waitUntil == nil, "a success ends the wait")
        _ = ask(answer(429))
        expect(waited() == 300, "a success starts the backoff over")
        clock += 300
        _ = ask(answer(429, ["Retry-After": "3000"]))
        expect(waited() == 3000, "a longer Retry-After is honoured")
        clock += 3000
        _ = ask(answer(429, ["Retry-After": "90"]))
        expect(waited() == 1200, "a shorter Retry-After never shortens the backoff")
        clock += 1200
        expect(ask(answer(429))?.log == nil, "still the same run")
        clock += ExactUsageGate.quietAfterLimit
        expect(ask(answer(429))?.log != nil, "logged again after a quiet hour")

        // The pattern in the log: success, 429, success, 429, on the 3-minute tick.
        gate = ExactUsageGate(); clock = 0; logs = 0
        var serviceAnswers = 0, skipped = 0
        for tick in 0..<12 {
            clock = TimeInterval(tick) * 180
            let status = serviceAnswers % 2 == 0 ? 200 : 429
            guard let out = ask(answer(status, [:], good)) else {
                skipped += 1
                let held = gate.shownWhileLimited(local: local, now: at(clock))
                expect(held.exact && !held.needsSignIn && held.session?.percent == 40, "numbers stay exact through the wait")
                continue
            }
            serviceAnswers += 1
            if out.log != nil { logs += 1 }
            expect(out.reading.exact && !out.reading.needsSignIn && out.reading.week?.percent == 17, "numbers stay exact, never a sign-in flag")
        }
        expect(skipped > 0 && logs == 1, "alternating 429s skip a tick and log once: skipped \(skipped), logs \(logs)")

        // The kept reading: stamped with its own time, windows drop at their reset, then the estimate.
        gate = ExactUsageGate(); clock = 0
        _ = ask(answer(200, [:], body(session: 3600, week: 7200)))
        clock = 180
        let held = ask(answer(429))!.reading
        expect(held.exact && held.asOf == at(0) && held.note != nil, "kept numbers carry the time they were read")
        expect(held == gate.shownWhileLimited(local: local, now: at(400)), "the kept reading is equal from tick to tick")
        let weekOnly = gate.shownWhileLimited(local: local, now: at(3600))
        expect(weekOnly.session == nil && weekOnly.week != nil && weekOnly.exact, "a reset window is dropped")
        let gone = gate.shownWhileLimited(local: local, now: at(7200))
        expect(!gone.exact && gone.session?.percent == 5 && gone.asOf == nil && !gone.needsSignIn && gone.note != nil,
               "nothing valid left: the estimate with the note")
        gate = ExactUsageGate(); clock = 0
        _ = ask(.success(UsageReading(session: .init(percent: 0, resetsAt: nil), week: nil, exact: true)))
        expect(!gate.shownWhileLimited(local: local, now: at(UsageReading.sessionLength)).exact, "a window with no reset still ages out")
        gate = ExactUsageGate()
        expect(ask(answer(429))!.reading.exact == false, "a 429 before any success shows the estimate")

        // A sign-in failure drops the kept numbers; a dropped connection does not.
        gate = ExactUsageGate(); clock = 0
        _ = ask(answer(200, [:], good))
        _ = ask(.failure(.offline))
        expect(gate.shownWhileLimited(local: local, now: at(1)).exact, "offline keeps the last numbers for a later 429")
        let refused = ask(answer(401))!
        expect(refused.reading.needsSignIn && refused.log != nil, "401 asks for sign-in and is logged")
        expect(ask(answer(401))!.log == nil, "the same problem is logged once")
        expect(ask(answer(429))!.reading.exact == false, "a sign-in failure dropped the kept numbers")

        // A change of account forgets the numbers and the wait; an unreadable account file does not.
        gate = ExactUsageGate(); clock = 0
        gate.follow(account: AccountTag(app: "a", code: "one"))
        _ = ask(answer(200, [:], good))
        _ = ask(answer(429))
        gate.follow(account: nil)
        gate.follow(account: AccountTag(app: "a", code: nil))
        gate.follow(account: AccountTag(app: "a", code: "one"))
        expect(gate.isWaiting(now: at(1)), "an account that cannot be read is not a change")
        gate.follow(account: AccountTag(app: "a", code: "two"))
        expect(!gate.isWaiting(now: at(1)) && !gate.shownWhileLimited(local: local, now: at(1)).exact,
               "a new account clears the wait and the numbers")

        // One request at a time, and an answer from before a reset is dropped.
        gate = ExactUsageGate()
        let first = gate.begin(now: at(0))!
        expect(gate.begin(now: at(0)) == nil, "no second request while one is out")
        gate.reset()
        expect(gate.finish(first, answer(429), local: local, now: at(1)) == nil && gate.waitUntil == nil, "a stale answer is dropped")
        expect(gate.begin(now: at(1)) != nil, "a reset allows a new request")

        // Settings' status row.
        let row = StatusSummary.usageRow(exactUsageOn: true, usage: held, now: at(720))
        expect(row.value == "On, rate limited; showing numbers from 12 min ago", "status row says the age: \(row.value)")
    }
    expect(ClaudeAccount.parse(Data(#"{"loggedIn":true,"email":"a@b.c","orgName":"Org"}"#.utf8)) == ClaudeAccount(email: "a@b.c", orgName: "Org"),
           "auth status gives the signed-in account")
    expect(ClaudeAccount.parse(Data(#"{"loggedIn":false}"#.utf8)) == nil, "signed out reads as no account")
    expect(ClaudeAccount.parse(Data(#"{"loggedIn":true,"email":"a@b.c","orgName":""}"#.utf8))?.orgName == nil, "empty org is dropped")

    // MARK: chats stopped by a dropped connection
    for message in ["API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)",
                    "API Error: Connection lost mid-response. The response above may be incomplete.",
                    "API Error: Your computer went to sleep mid-response. The response above may be incomplete."] {
        expect(Store.isConnectionError("server_error", message), "network error: \(message.prefix(40))")
    }
    expect(!Store.isConnectionError("server_error", "API Error: 500 Internal server error"), "a plain 500 is not a dropped connection")
    expect(!Store.isConnectionError("rate_limit", "Can't reach the API server"), "a limit is never a connection drop")
    expect(!Store.isConnectionError("authentication_failed", "Not logged in"), "auth errors are not connection drops")

    let netClock = Date()
    var retried: [[String]] = []
    var stoppedWhenCalled = -1
    let net = Store(defaults: defaults, sound: { _ in }, now: { netClock }, titles: titles)
    net.onRetry = { retried.append($0.map(\.id)) }
    net.onConnectionLost = { stoppedWhenCalled = net.disconnectedSessions.count }
    net.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"X","cwd":"/p/acme","prompt":"go"}"#, at: netClock),
               event(#"{"hook_event_name":"StopFailure","session_id":"X","error":"server_error","last_assistant_message":"API Error: Connection lost mid-response."}"#, at: netClock)])
    expect(net.disconnectedSessions.map(\.id) == ["X"] && net.pausedSessions.isEmpty && net.hasNews,
           "connection drop is its own kind of pause (no limit banner)")
    expect(net.sessions["X"]?.activity == Store.connectionLostText, "row says it will retry")
    expect(stoppedWhenCalled == 1, "the app is told after the chat is saved as stopped, got \(stoppedWhenCalled)")
    for _ in 0..<4 { net.retryDisconnected(fresh: false) }
    expect(retried.count == 3, "at most three automatic tries, got \(retried.count)")
    net.retryDisconnected(fresh: true)
    expect(retried.count == 4, "network back: tries start over")
    net.apply([event(#"{"hook_event_name":"PreToolUse","session_id":"X","tool_name":"Read","tool_input":{}}"#, at: netClock)])
    expect(net.disconnectedSessions.isEmpty && net.workingCount == 1, "a retried chat that resumes is working again")
    net.apply([event(#"{"hook_event_name":"StopFailure","session_id":"Y","error":"server_error","last_assistant_message":"API Error: 500 Internal server error"}"#, at: netClock)])
    expect(net.sessions["Y"]?.mood == .attention, "other server errors still need you")

    // The scan adopts a recent drop but never an old one.
    let iso = ISO8601DateFormatter()
    let dropText = "API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)"
    func dropEntry(_ date: Date) -> String {
        #"{"type":"assistant","isApiErrorMessage":true,"error":"server_error","timestamp":"\#(iso.string(from: date))","message":{"role":"assistant","content":[{"type":"text","text":"\#(dropText)"}]}}"#
    }
    chat("local_n1", cli: "cli-net-recent", title: "Dropped just now", transcript: [userPrompt, dropEntry(Date().addingTimeInterval(-120))])
    chat("local_n2", cli: "cli-net-old", title: "Dropped long ago", transcript: [userPrompt, dropEntry(Date().addingTimeInterval(-7 * 3600))])
    let netScan = scanner.run()
    let recent = netScan.first { $0.id == "cli-net-recent" }
    expect(recent?.pauseReason == .connection && recent?.limitResetsAt == nil, "scan finds a recent connection drop")
    expect(!netScan.contains { $0.id == "cli-net-old" }, "scan leaves a 7-hour-old drop alone")

    // MARK: interrupt detection from the transcript tail
    func transcript(_ name: String, _ lines: [String]) -> String {
        let url = scratch.appendingPathComponent(name)
        try! (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
    let assistant = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"working"}]}}"#
    let marker = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
    let mention = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"23 [Request interrupted by user]"}]}}"#
    let bookkeeping = #"{"type":"queue-operation"}"#
    expect(Transcript.wasInterrupted(at: transcript("i1", [assistant, marker, bookkeeping, bookkeeping])), "marker then bookkeeping")
    expect(!Transcript.wasInterrupted(at: transcript("i2", [assistant, mention])), "a mention in tool output is not an interrupt")
    expect(!Transcript.wasInterrupted(at: transcript("i3", [marker, assistant])), "Claude carried on after the marker")
    expect(!Transcript.wasInterrupted(at: scratch.appendingPathComponent("missing").path), "missing transcript")
    let big = #"{"type":"attachment","x":""# + String(repeating: "y", count: 80_000) + #""}"#
    expect(Transcript.wasInterrupted(at: transcript("i4", [assistant, marker, big])) == false,
           "marker beyond the 64 KB tail is not seen (safe direction)")
    expect(Transcript.wasInterrupted(at: transcript("i5", [big, assistant, marker])), "partial first line is skipped")

    let path = transcript("i6", [assistant, marker])
    store.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"C","prompt":"go","transcript_path":"\#(path)"}"#, at: clock)])
    clock = clock.addingTimeInterval(30)
    store.checkQuietSessions()
    let c = store.sessions["C"]!
    expect(c.mood == .idle && c.activity == "Interrupted" && !store.hasNews, "Esc no longer leaves a session stuck")

    // MARK: where a click goes
    let desktop = Host(bundleID: Jump.claudeApp, desktopSessionID: "local_fc2ceb26-6a42-4333", tty: "")
    expect(Jump.target(host: desktop, cwd: "/p") == .desktopChat(sessionID: "local_fc2ceb26-6a42-4333"), "Claude app chat")
    let forged = Host(bundleID: Jump.claudeApp, desktopSessionID: "local_x&foo=bar", tty: "")
    expect(Jump.target(host: forged, cwd: "/p") == .app(bundleID: Jump.claudeApp), "malformed id falls back to the app")
    expect(Jump.target(host: Host(bundleID: Jump.terminal, tty: "ttys004"), cwd: "/p") == .terminalTab(bundleID: Jump.terminal, tty: "ttys004"), "Terminal tab")
    expect(Jump.target(host: Host(bundleID: Jump.terminal, tty: "ttys004\" & quit"), cwd: "/p") == .app(bundleID: Jump.terminal), "bad tty never reaches AppleScript")
    expect(Jump.target(host: Host(bundleID: "com.microsoft.VSCode"), cwd: "/p/x") == .folder(bundleID: "com.microsoft.VSCode", path: "/p/x"), "editor folder")
    expect(Jump.target(host: Host(), cwd: "/p") == .none, "unknown host")

    // MARK: inbox
    let box = scratch.appendingPathComponent("inbox", isDirectory: true)
    try! FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
    try! Data("x\t\t\n{\"session_id\":\"1\"}".utf8).write(to: box.appendingPathComponent("tmp.a.json"))
    Thread.sleep(forTimeInterval: 0.01)
    try! Data("x\t\t\n{\"session_id\":\"2\"}".utf8).write(to: box.appendingPathComponent("tmp.b.json"))
    try! Data("half-written".utf8).write(to: box.appendingPathComponent("tmp.c"))
    var got: [String] = []
    Inbox(url: box) { got = $0.map(\.sessionID) }.drain()
    let left = (try? FileManager.default.contentsOfDirectory(atPath: box.path)) ?? []
    expect(got == ["1", "2"] && left == ["tmp.c"], "inbox drains complete files in order, got \(got), left \(left)")
}

// MARK: the hook binary itself
if let hook = ProcessInfo.processInfo.environment["BUDDY_HOOK"] {
    func run(_ event: String, _ input: String, env extra: [String: String] = [:]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: hook)
        p.arguments = [event]
        p.environment = ["HOME": home, "__CFBundleIdentifier": "com.apple.Terminal",
                         "CLAUDE_CODE_HOST_SESSION_ID": "local_1\tx"].merging(extra) { $1 }
        let pipe = Pipe()
        p.standardInput = pipe
        try! p.run()
        try? pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))  // fails if the hook is already gone
        try? pipe.fileHandleForWriting.close()
        expectHookExit(p, "hook \(event)")
    }
    let inbox = URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Buddy/inbox")
    run("Stop", #"{"session_id":"S"}"#)
    expect(!FileManager.default.fileExists(atPath: inbox.path), "no inbox: hook writes nothing")

    try! FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    let huge = String(repeating: "z", count: 500_000)
    run("PostToolUse", #"{"session_id":"S-1","hook_event_name":"PostToolUse","tool_response":"\#(huge)"}"#)
    let files = try! FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
    let data = try! Data(contentsOf: files[0])
    let parsed = HookEvent(data: data, date: Date())
    expect(files.count == 1 && files[0].pathExtension == "json", "hook leaves one complete .json")
    expect(data.count < 200 && parsed?.sessionID == "S-1" && parsed?.name == "PostToolUse", "PostToolUse trimmed to \(data.count) bytes")
    // The hook ran straight from this test, so the "Claude process" it names is this one.
    expect(parsed?.process?.pid == getpid() && parsed?.process?.isRunning == true, "hook names the process above it: \(String(describing: parsed?.process))")
    try! FileManager.default.removeItem(at: files[0])
    run("PostToolUse", #"{"session_id":"S-1","agent_id":"h-7","hook_event_name":"PostToolUse","tool_response":"x"}"#)
    let helperFile = try! FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)[0]
    expect(HookEvent(data: try! Data(contentsOf: helperFile), date: Date())?.agent == "h-7", "PostToolUse keeps the helper's id")
    try! FileManager.default.removeItem(at: helperFile)
    run("PostToolUse", #"{"session_id":"S-1","hook_event_name":"PostToolUse","tool_response":"\"tool_use_id\":\"fake\"\#(huge)","tool_use_id":"toolu_9","duration_ms":4}"#)
    let usedFile = try! FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)[0]
    expect(HookEvent(data: try! Data(contentsOf: usedFile), date: Date())?.toolUseID == "toolu_9", "and the call's id, not one in its output")
    expect(parsed?.host == Host(bundleID: "com.apple.Terminal", desktopSessionID: "local_1x", tty: ""), "header sanitized: \(String(describing: parsed?.host))")
    try! FileManager.default.removeItem(at: usedFile)

    // Every entry point, on input it should shrug off. "Answer" and "Approve" wait for a reply, so each gets an empty one.
    let odd: [Data] = [Data(), Data(#"{"session_id":"S","tool_name":"Ba"#.utf8), Data([0xff, 0xfe, 0x00, 0x80]),
                       Data((#"{"session_id":"\#(String(repeating: "a", count: 9000))","tool_name":"Bash"}"#).utf8),
                       Data(#"{"session_id":"S","tool_name":"Bash","x":""#.utf8) + Data(repeating: UInt8(ascii: "y"), count: 65536)]
    let names = HookSetup.events.map { [$0] } + [["Answer"], ["Approve"], [], ["Unknown"]]
    for arguments in names {
        for (index, input) in odd.enumerated() {
            let what = "hook \(arguments.first ?? "with no event"), odd input \(index)"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: hook)
            p.arguments = arguments
            p.environment = ["HOME": home]
            let file = URL(fileURLWithPath: home).appendingPathComponent("odd.in")
            try! input.write(to: file)
            p.standardInput = try! FileHandle(forReadingFrom: file)
            p.standardOutput = FileHandle.nullDevice
            try! p.run()
            let deadline = Date().addingTimeInterval(2)
            while p.isRunning && Date() < deadline {
                for f in (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                    // "tmp.XXXXXX.json": the hook waits for "answer.XXXXXX".
                    try? Data().write(to: inbox.appendingPathComponent("answer." + f.deletingPathExtension().pathExtension), options: .atomic)
                    try? FileManager.default.removeItem(at: f)
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            let stuck = p.isRunning
            if stuck { p.terminate() }
            expectHookExit(p, what, sent: stuck ? SIGTERM : nil)
            expect(!stuck, "\(what): finishes")
            for f in (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
        }
    }
} else {
    print("skipped hook binary tests (BUDDY_HOOK not set)")
}

// MARK: pace and the weekly window (docs/designs/weekly-usage-pace.md)
do {
    let h: TimeInterval = 3600, d = 24 * h
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func pace(_ p: Double, elapsed: TimeInterval, length: TimeInterval) -> UsagePace? {
        UsagePace.pace(percent: p, resetsAt: now.addingTimeInterval(length - elapsed), length: length, now: now)
    }
    let even = pace(50, elapsed: 2.5 * h, length: UsageReading.sessionLength)
    expect(even?.projected == 100 && even?.runsOutAt == nil, "session 50% halfway: 100%, no run-out")
    let hot = pace(60, elapsed: 2.5 * h, length: UsageReading.sessionLength)
    let start = now.addingTimeInterval(-2.5 * h)
    expect(hot?.projected == 120 && hot?.runsOutAt == start.addingTimeInterval(4 * h + 10 * 60),
           "session 60% at 2.5 h: 120%, runs out 4 h 10 min in, got \(String(describing: hot))")
    let week = pace(60, elapsed: 3.5 * d, length: UsageReading.weekLength)
    let weekStart = now.addingTimeInterval(-3.5 * d)
    expect(week?.projected == 120 && week?.runsOutAt == weekStart.addingTimeInterval(5 * d + 20 * h),
           "week 60% at 3.5 d: 120%, runs out at 5 d 20 h, got \(String(describing: week))")
    let light = pace(20, elapsed: 3.5 * d, length: UsageReading.weekLength)
    expect(light?.projected == 40 && light?.runsOutAt == nil, "a light week: 40%, no run-out")
    expect(pace(30, elapsed: 59 * 60, length: UsageReading.sessionLength) == nil, "no session pace before an hour")
    expect(pace(30, elapsed: 23 * h + 59 * 60, length: UsageReading.weekLength) == nil, "no week pace before 24 hours")
    expect(pace(2, elapsed: 3 * h, length: UsageReading.sessionLength) == nil, "no pace under 3%")
    expect(pace(100, elapsed: 3 * h, length: UsageReading.sessionLength) == nil, "no pace at the limit")
    expect(UsagePace.pace(percent: 40, resetsAt: now.addingTimeInterval(-60), length: UsageReading.sessionLength, now: now) == nil,
           "no pace once the reset has passed")
    expect(UsagePace.pace(percent: 40, resetsAt: nil, length: UsageReading.sessionLength, now: now) == nil, "no pace without a reset")
    expect(UsagePace.pace(percent: 40, resetsAt: now.addingTimeInterval(6 * h), length: UsageReading.sessionLength, now: now) == nil,
           "no pace when the reset does not fit the window (moved or stale)")
    let out = hot!.runsOutAt!.timeIntervalSinceReferenceDate
    expect(out.truncatingRemainder(dividingBy: 300) == 0, "the run-out time is rounded to 5 minutes")
    expect(hot!.sentence(resetsAt: now.addingTimeInterval(2.5 * h), weekly: false).hasPrefix("At this rate, 120% of the limit by the reset"),
           "the hover sentence says 'at this rate'")
    expect(light!.sentence(resetsAt: now, weekly: true).hasSuffix("about 60% left then."), "a light week says what is left")

    let s = UsageReading.Window(percent: 30, resetsAt: now.addingTimeInterval(h))
    let w = UsageReading.Window(percent: 45, resetsAt: now.addingTimeInterval(2 * d))
    let exact = UsageReading(session: s, week: w, exact: true)
    expect(exact.shown(.week, limitPaused: false)?.isWeek == true, "week chosen and exact: the week")
    expect(exact.shown(.session, limitPaused: false)?.isWeek == false, "session chosen: the session")
    expect(exact.shown(.week, limitPaused: true)?.isWeek == false, "a limit pause shows the session, matching its countdown")
    expect(UsageReading(session: s, week: nil, exact: true).shown(.week, limitPaused: false)?.isWeek == false, "no week reading: the session")
    expect(UsageReading(session: s, week: w, exact: false).shown(.week, limitPaused: false)?.isWeek == false, "an estimate never shows a week")
    expect(UsageReading(session: s, week: .init(percent: 45, resetsAt: nil), exact: true).shown(.week, limitPaused: false)?.isWeek == false,
           "a week with no reset time: the session")
    MainActor.assumeIsolated {
        let st = Store(defaults: UserDefaults(suiteName: scratchSuite("buddy-tests-window-\(UUID().uuidString)"))!, sound: { _ in }, now: { now })
        expect(st.notchWindow == .session, "the pill shows the session by default")
        st.notchWindow = .week
        expect(st.notchWindow == .week, "the choice is kept")
    }
}

// MARK: usage habits (Sources/Habits.swift; design v3.1). All in UTC so the numbers are exact.
do {
    let utc = TimeZone(identifier: "UTC")!
    let hr: TimeInterval = 3600, dy = 24 * hr
    let monday = ISO8601DateFormatter().date(from: "2026-11-02T00:00:00Z")!     // a Monday, 00:00 UTC
    func hourOf(_ d: Date) -> Int { Int(floor(d.timeIntervalSince1970 / hr)) }
    // Four past weeks of a 9-to-5 weekday habit: 100 weighted tokens an hour, nothing at night or on weekends.
    var data = HabitData()
    var past: [Int: Double] = [:]
    let first = monday.addingTimeInterval(-28 * dy)
    for h in hourOf(first)..<hourOf(monday) {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: utc, from: Date(timeIntervalSince1970: Double(h) * hr))
        let weekday = parts.weekday!, hour = parts.hour!
        if (2...6).contains(weekday), (9..<17).contains(hour) { past[h] = 100 }
    }
    data.set(past, fromHour: hourOf(first), throughHour: hourOf(monday) - 1, offset: { _ in 0 })
    let profile = HabitProfile(data, now: monday)!
    expect(HabitProfile.index(hour: hourOf(monday.addingTimeInterval(10 * hr)), offset: 0) == 24 + 10, "Monday 10:00 is hour 34 of the week")
    expect(HabitProfile.index(hour: hourOf(monday.addingTimeInterval(15 * hr)), offset: -5 * 3600) == 24 + 10,
           "an hour is placed by its own recorded offset (15:00 UTC at UTC-5 is 10:00 local)")
    expect(profile.perHour[24 + 10] > 99 && profile.perHour[24 + 3] < 1, "the profile learns busy days and empty nights")
    let floorValue = 0.02 * (28.0 / 7 * 4000) / Double(28 * 24)
    expect(abs(profile.perHour[24 + 3] - floorValue) < 1e-9, "an unused hour keeps a small floor")
    var young = HabitData()
    young.set([:], fromHour: hourOf(monday) - 20 * 24, throughHour: hourOf(monday) - 1, offset: { _ in 0 })
    expect(HabitProfile(young, now: monday) == nil, "not ready before 21 days")
    let reset = monday.addingTimeInterval(7 * dy)

    // A heavy Monday (double the usual) does not project the heavy day onto the rest of the week.
    var week = data
    var mon: [Int: Double] = [:]
    for h in 9..<17 { mon[hourOf(monday) + h] = 200 }
    week.set(mon, fromHour: hourOf(monday), throughHour: hourOf(monday) + 23, offset: { _ in 0 })
    let tuesday = monday.addingTimeInterval(dy)
    let heavy = UsagePace.weekPace(percent: 40, resetsAt: reset, now: tuesday,
                                   habits: HabitInputs(profile: profile, data: week, recent2h: 0), timeZone: utc)
    let byTime = UsagePace.pace(percent: 40, resetsAt: reset, length: UsageReading.weekLength, now: tuesday)
    expect(heavy?.basis == .habits && heavy!.projected > 115 && heavy!.projected < 130 && byTime!.projected > 250,
           "a heavy Monday: about 122% by habits, not 280% by time; got \(heavy?.projected ?? -1) vs \(byTime?.projected ?? -1)")

    // Working at 3 am, when the habit says nothing happens: the recent burn holds the projection up and sets the run-out.
    var night = week
    var tue: [Int: Double] = [:]
    for h in 9..<17 { tue[hourOf(tuesday) + h] = 100 }
    tue[hourOf(tuesday) + 25] = 200; tue[hourOf(tuesday) + 26] = 200          // Wed 01:00-03:00
    night.set(tue, fromHour: hourOf(tuesday), throughHour: hourOf(tuesday) + 26, offset: { _ in 0 })
    let wed3 = tuesday.addingTimeInterval(27 * hr)                               // Wednesday 03:00
    let burn = UsagePace.weekPace(percent: 50, resetsAt: reset, now: wed3,
                                  habits: HabitInputs(profile: profile, data: night, recent2h: 400), timeZone: utc)
    let calm = UsagePace.weekPace(percent: 50, resetsAt: reset, now: wed3,
                                  habits: HabitInputs(profile: profile, data: night, recent2h: 0), timeZone: utc)
    expect(burn != nil && calm != nil && burn!.projected > calm!.projected, "the recent burn raises the projection at 3 am")
    // This week on this Mac: 1600 + 800 + 400 = 2800 tokens for 50%, so k = 50/2800. The other 50% at the recent burn
    // (400 tokens per 2 hours) takes 14 hours; the habit alone would not get there before the reset.
    expect(burn?.runsOutAt == ISO8601DateFormatter().date(from: "2026-11-04T17:00:00Z"),
           "at that burn it runs out Wednesday 17:00, got \(String(describing: burn?.runsOutAt))")
    expect(burn!.sentence(resetsAt: reset, weekly: true).hasPrefix("At your usual pace"), "habit mode says so")

    // Use mostly from another device (almost nothing on this Mac this week): no habit pace, the caller uses time.
    var elsewhere = data
    elsewhere.set([hourOf(monday) + 10: 1], fromHour: hourOf(monday), throughHour: hourOf(tuesday), offset: { _ in 0 })
    expect(UsagePace.weekPace(percent: 40, resetsAt: reset, now: tuesday,
                              habits: HabitInputs(profile: profile, data: elsewhere, recent2h: 0), timeZone: utc) == nil,
           "too little local use falls back to time")
    expect(UsagePace.weekPace(percent: 40, resetsAt: reset, now: monday.addingTimeInterval(20 * hr),
                              habits: HabitInputs(profile: profile, data: week, recent2h: 0), timeZone: utc) == nil,
           "no week pace in the first 24 hours")

    // The store: set, prune, the edge hour, round trip, a corrupt file, 0600.
    var store = HabitData()
    store.set([10: 5], fromHour: 10, throughHour: 12, offset: { _ in -18000 })
    expect(store.hours["10"] == [5, -18000] && store.hours["11"] == [0, -18000] && store.hours.count == 3,
           "set writes every hour in range, 0 when empty")
    store.set([30: 1], fromHour: 30, throughHour: 30, offset: { _ in 0 })
    store.prune(now: Date(timeIntervalSince1970: (30 + 28 * 24) * hr - 1))
    expect(store.hours.keys.sorted() == ["30"], "hours older than 28 days are pruned")
    let habitsURL = scratch.appendingPathComponent("habits/habits.json")
    let keeper = HabitKeeper(url: habitsURL)
    keeper.load()
    keeper.save()
    let mode = (try? FileManager.default.attributesOfItem(atPath: habitsURL.path)[.posixPermissions] as? NSNumber)?.intValue
    expect(mode == 0o600, "the habits file is private to you, got \(String(describing: mode))")
    try! Data("not json".utf8).write(to: habitsURL)
    let fresh = HabitKeeper(url: habitsURL)
    fresh.load()
    expect(fresh.data == HabitData(), "a corrupt habits file starts empty")
    fresh.forget()
    expect(!FileManager.default.fileExists(atPath: habitsURL.path), "Forget Usage Habits deletes the file")

    // The scanner's whole hours leave out the partial edge hour after the 3-day cutoff.
    let projects = scratch.appendingPathComponent("habits/projects/p")
    try! FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    let isoF = ISO8601DateFormatter()
    isoF.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let scanNow = Date()
    let cutoff = scanNow.addingTimeInterval(-3 * dy)
    func line(_ id: String, _ out: Int, _ d: Date) -> String {
        #"{"type":"assistant","timestamp":"\#(isoF.string(from: d))","message":{"id":"\#(id)","model":"claude-sonnet-4-5","usage":{"input_tokens":0,"output_tokens":\#(out),"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"#
    }
    let edge = Date(timeIntervalSince1970: ceil(cutoff.timeIntervalSince1970 / hr) * hr - 1)   // in the partial edge hour
    let inside = Date(timeIntervalSince1970: ceil(cutoff.timeIntervalSince1970 / hr) * hr + 60)
    try! ([line("a", 10, edge), line("b", 10, inside), line("b", 30, inside)].joined(separator: "\n") + "\n")
        .write(to: projects.appendingPathComponent("t.jsonl"), atomically: true, encoding: .utf8)
    let hscan = UsageScanner(projectsRoot: scratch.appendingPathComponent("habits/projects"))
    _ = hscan.scan(now: scanNow)
    let totals = hscan.hourTotals(now: scanNow)
    let insideHour = Int(floor(inside.timeIntervalSince1970 / hr))
    expect(totals.fromHour == insideHour && totals.totals.count == 1 && (totals.totals[insideHour] ?? 0) > 0,
           "whole hours only: the partial edge hour is left out, a streamed reply counts once")
    let caught = hscan.catchUp(fromHour: insideHour - 5, toHour: insideHour, budget: 5)
    expect(caught != nil && caught![insideHour] == totals.totals[insideHour], "the catch-up reads the same reply, once")
}

// MARK: v4.1: learned share, grading, range, budget, Opus, strip (docs/designs/weekly-usage-pace.md)
do {
    let hr: TimeInterval = 3600, dy = 24 * hr
    // An older habits file (no v4 fields) still loads with its hours.
    let old = #"{"version":1,"scannedThrough":1800000000,"hours":{"500000":[12,0]}}"#
    let decoded = try? JSONDecoder().decode(HabitData.self, from: Data(old.utf8))
    expect(decoded?.hours["500000"] == [12, 0] && decoded?.weeks == [] && decoded?.lastWeek == nil,
           "a habits file from before v4 keeps its hours")

    // A week of local use, then readings through it and into the next week.
    let reset1 = Date(timeIntervalSince1970: 1_800_000_000 / 3600 * 3600)
    let start1 = reset1.addingTimeInterval(-7 * dy)
    var d = HabitData()
    var tot: [Int: Double] = [:]
    for h in Int(start1.timeIntervalSince1970 / hr)..<Int(reset1.timeIntervalSince1970 / hr) { tot[h] = 10 }   // 1680 tokens
    d.set(tot, fromHour: Int(start1.timeIntervalSince1970 / hr), throughHour: Int(reset1.timeIntervalSince1970 / hr) - 1, offset: { _ in 0 })
    d.scannedThrough = reset1.timeIntervalSince1970 + hr
    d.observe(percent: 20, resetsAt: reset1, now: start1.addingTimeInterval(2.5 * dy), projected: 70)
    d.observe(percent: 50, resetsAt: reset1, now: start1.addingTimeInterval(4.2 * dy), projected: 95)
    d.observe(percent: 55, resetsAt: reset1, now: start1.addingTimeInterval(4.9 * dy), projected: 99)      // day 4 already kept
    d.observe(percent: 80, resetsAt: reset1, now: start1.addingTimeInterval(6.5 * dy), projected: 85)
    d.observe(percent: 84, resetsAt: reset1.addingTimeInterval(1200), now: reset1.addingTimeInterval(-2 * hr), projected: 84) // jitter: same week
    expect(d.projections == ["2": 70, "4": 95, "6": 85] && d.weeks.isEmpty, "first projection at days 2, 4 and 6; jitter is the same week")
    let reset2 = reset1.addingTimeInterval(7 * dy)
    d.observe(percent: 1, resetsAt: reset2, now: reset1.addingTimeInterval(hr), projected: nil)
    expect(d.weeks.count == 1 && d.weeks[0][1] == 84 && d.weeks[0][2] == 1680, "the week ends when a later reset arrives")
    expect(Array(d.weeks[0][3...]) == [14, 11, 1], "graded by lead time: |70-84|, |95-84|, |85-84|")
    d.observe(percent: 2, resetsAt: reset2, now: reset1.addingTimeInterval(2 * hr), projected: nil)
    expect(d.weeks.count == 1 && d.projections.isEmpty, "the same reset again changes nothing")
    expect(abs(d.learnedK! - 84.0 / 1680) < 1e-12, "the learned share: percent per local token")
    expect(d.band(elapsedDays: 4.5) == (20 * 2 + 11) / 3, "one graded week moves the range a third of the way: \(d.band(elapsedDays: 4.5))")
    expect(HabitData().band(elapsedDays: 3) == 20, "no graded week: ±20")
    expect(d.midWeekAccuracy?.points == 11 && d.midWeekAccuracy?.weeks == 1, "Settings reads the day-4 error")

    var stale = HabitData()
    stale.observe(percent: 60, resetsAt: reset1, now: reset1.addingTimeInterval(-10 * hr), projected: nil)   // last read 10 h early
    stale.observe(percent: 1, resetsAt: reset2, now: reset1.addingTimeInterval(hr), projected: nil)
    expect(stale.weeks.isEmpty, "a week whose last reading was too early, or with no local hours, is not recorded")
    var full = d
    full.weeks.append([reset2.timeIntervalSince1970, 100, 500, -1, -1, -1])
    expect(abs(full.learnedK! - 84.0 / 1680) < 1e-12, "a week that hit the limit is left out of the learned share")

    // Daily budget.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    expect(UsagePace.dailyBudget(percent: 40, resetsAt: now.addingTimeInterval(3 * dy), now: now)?.hasPrefix("About 20% a day at an even pace") == true,
           "60% left over 3 days: about 20% a day")
    expect(UsagePace.dailyBudget(percent: 100, resetsAt: now.addingTimeInterval(dy), now: now) == nil, "no budget at the limit")

    // Opus window.
    let opus = ExactUsage.parse(Data(#"{"five_hour":{"utilization":10,"resets_at":"2026-10-21T18:20:00+00:00"},"seven_day":{"utilization":17,"resets_at":"2026-10-25T13:00:00+00:00"},"seven_day_opus":{"utilization":33,"resets_at":"2026-10-25T13:00:00+00:00"}}"#.utf8))
    expect(opus?.opusWeek?.percent == 33, "the Opus week is read")
    expect(ExactUsage.parse(Data(#"{"seven_day":{"utilization":17,"resets_at":"2026-10-25T13:00:00+00:00"},"seven_day_opus":null}"#.utf8))?.opusWeek == nil,
           "a null Opus week is hidden")

    // The strip's slots start at the window's start, 24 hours each.
    let slots = d.slots(windowStart: start1)
    expect(slots.count == 7 && slots.allSatisfy { $0 == 240 }, "seven 24-hour slots of 240 tokens, got \(slots)")
}

// MARK: account tag and usual limit times (Accounts.swift)
do {
    expect(AccountTag.appUuid(Data(#"{"lastKnownAccountUuid":"aaa","oauth:x":"y"}"#.utf8)) == "aaa", "the app's account uuid is read")
    expect(AccountTag.appUuid(Data("{}".utf8)) == nil, "no app account without the key")
    let code = AccountTag.codeAccount(Data(#"{"oauthAccount":{"accountUuid":"bbb","emailAddress":"me@example.com"}}"#.utf8))
    expect(code?.uuid == "bbb" && code?.email == "me@example.com", "Claude Code's account is read")

    let root = scratch.appendingPathComponent("home", isDirectory: true)
    let fm = FileManager.default
    for (name, uuid) in [("personal", "aaa"), ("work", "ccc")] {
        let dir = root.appendingPathComponent(".claude-accounts/\(name)", isDirectory: true)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try! Data("\(uuid)\n".utf8).write(to: dir.appendingPathComponent("account"))
    }
    let configDir = root.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
    try! fm.createDirectory(at: configDir, withIntermediateDirectories: true)
    try! Data(#"{"lastKnownAccountUuid":"ccc"}"#.utf8).write(to: configDir.appendingPathComponent("config.json"))
    try! Data(#"{"oauthAccount":{"accountUuid":"aaa","emailAddress":"me@example.com"}}"#.utf8).write(to: root.appendingPathComponent(".claude.json"))
    let tag = AccountTag.current(home: root)
    expect(tag == AccountTag(app: "work", code: "personal") && tag?.mismatch == true, "saved names are used and a mismatch is seen, got \(String(describing: tag))")
    try! Data(#"{"oauthAccount":{"accountUuid":"zzz9999999","emailAddress":"pat@example.com"}}"#.utf8).write(to: root.appendingPathComponent(".claude.json"))
    expect(AccountTag.current(home: root)?.code == "pat", "an unsaved account falls back to its email name")
    expect(AccountTag.current(home: scratch.appendingPathComponent("nobody")) == nil, "no tag with no files")

    // Usual times, in a fixed time zone.
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Chicago")!
    let day0 = cal.date(from: DateComponents(year: 2026, month: 10, day: 1))!
    func at(_ day: Int, _ h: Int, _ m: Int) -> Date { cal.date(byAdding: .minute, value: day * 1440 + h * 60 + m, to: day0)! }
    let now = at(20, 9, 0)
    let afternoon = [at(10, 14, 50), at(12, 15, 10), at(15, 15, 0), at(16, 15, 20)]
    expect(LimitTimes.usual(afternoon, now: now, calendar: cal) == [15 * 60 + 5], "four afternoons near 3 PM average to 3:05, got \(LimitTimes.usual(afternoon, now: now, calendar: cal))")
    expect(LimitTimes.usual(Array(afternoon.prefix(2)), now: now, calendar: cal).isEmpty, "two days is not yet usual")
    expect(LimitTimes.usual([at(3, 15, 0), at(3, 15, 30), at(3, 14, 45)], now: now, calendar: cal).isEmpty, "three hits on one day are one day")
    let late = [at(5, 23, 40), at(6, 0, 20), at(8, 0, 0)]
    expect(LimitTimes.usual(late, now: now, calendar: cal) == [0], "a cluster across midnight centres on midnight, got \(LimitTimes.usual(late, now: now, calendar: cal))")
    expect(LimitTimes.usual(afternoon + late, now: now, calendar: cal) == [0, 15 * 60 + 5], "two usual times, earliest first")
    expect(LimitTimes.usual(afternoon, now: at(60, 9, 0), calendar: cal).isEmpty, "hits older than four weeks don't count")
    let allHours = (0..<24).map { at($0, ($0 * 5) % 24, 0) }   // one limit a day, each at a different hour
    expect(LimitTimes.usual(allHours, now: at(25, 0, 0), calendar: cal).isEmpty,
           "3 of 24 limit days near any hour is under a quarter: no usual time")

    // The heads-up window: up to an hour before a usual time, today or tomorrow.
    expect(LimitTimes.upcoming([15 * 60], now: at(20, 14, 10), calendar: cal) == at(20, 15, 0), "50 minutes before 3 PM is in the window")
    expect(LimitTimes.upcoming([15 * 60], now: at(20, 13, 30), calendar: cal) == nil, "90 minutes before is too early")
    expect(LimitTimes.upcoming([15 * 60], now: at(20, 15, 1), calendar: cal) == nil, "just after is past")
    expect(LimitTimes.upcoming([10], now: at(20, 23, 30), calendar: cal) == at(21, 0, 10), "a usual time just after midnight is tomorrow's")

    // The log: dedup, account tagging, four-week window.
    var log = LimitLog()
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func lim(_ ago: TimeInterval, resetsIn: TimeInterval = 600) -> UsageLimit {
        UsageLimit(hitAt: t.addingTimeInterval(-ago), resetsAt: t.addingTimeInterval(-ago + resetsIn))
    }
    log.record([lim(3600), lim(300), lim(240)], account: "personal", now: t)
    expect(log.hits.count == 2, "hits minutes apart are one hit, got \(log.hits.count)")
    expect(log.hits[0].account == nil && log.hits[1].account == "personal", "only a recent hit is tagged with the account seen now")
    log.record([lim(3600)], account: "work", now: t)
    expect(log.hits.count == 2, "a hit seen again is not added twice")
    var retries = LimitLog()
    retries.record([lim(4 * 3600, resetsIn: 3 * 3600), lim(3 * 3600), lim(2 * 3600 + 60), lim(3600)], account: nil, now: t)
    expect(retries.hits.count == 2, "retries before the reset are the same limit; one after it is new, got \(retries.hits.count)")
    log.hits.append(LimitLog.Hit(at: t.timeIntervalSince1970 - 100, account: "work"))
    expect(log.dates(for: "personal").count == 2 && log.dates(for: "work").count == 2, "each account counts its own hits and the untagged ones")
    log.record([], account: nil, now: t.addingTimeInterval(LimitLog.keep))
    expect(log.hits.isEmpty, "hits past four weeks are dropped")

    // Backfill reads session limits from old transcripts, not weekly ones.
    let projects = scratch.appendingPathComponent("limit-projects/p", isDirectory: true)
    try! fm.createDirectory(at: projects, withIntermediateDirectories: true)
    let lines = [
        #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","timestamp":"2026-11-01T20:00:00.000Z","message":{"content":[{"type":"text","text":"You've hit your session limit · resets 7pm (America/Chicago)"}]}}"#,
        #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","timestamp":"2026-11-02T20:00:00.000Z","message":{"content":[{"type":"text","text":"You've hit your weekly limit · resets Nov 5, 7pm (America/Chicago)"}]}}"#,
        #"{"type":"user","timestamp":"2026-11-02T20:01:00.000Z","message":{"content":"rate_limit is a word"}}"#,
    ]
    try! Data(lines.joined(separator: "\n").utf8).write(to: projects.appendingPathComponent("a.jsonl"))
    let older = LimitKeeper.olderHits(in: projects.deletingLastPathComponent(), now: Date())
    expect(older.count == 1 && older.first?.hitAt == UsageScanner.parseDate("2026-11-01T20:00:00.000Z"), "one session limit backfilled, got \(older)")
}

// MARK: Settings status summary
do {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func summary(_ h: HookSetup.Health = .healthy, event: Date? = nil, ax: Bool = true, on: Bool = false, usage: UsageReading? = nil) -> StatusSummary {
        StatusSummary.build(hookHealth: h, appVersion: "0.12.0", lastEvent: event, now: now, accessibilityGranted: ax, exactUsageOn: on, usage: usage)
    }
    func value(_ s: StatusSummary, _ label: String) -> String { s.rows.first { $0.label == label }?.value ?? "missing" }
    expect(value(summary(), "Hook") == "Connected (hook 0.12.0)", "hook connected")
    expect(value(summary(.notInstalled), "Hook") == "Not connected", "hook not connected")
    expect(value(summary(.binaryStale), "Hook") == "Out of date", "hook out of date")
    expect(value(summary(.entryMissing), "Hook") == "Needs repair" && value(summary(.binaryMissing), "Hook") == "Needs repair", "hook needs repair")
    expect(value(summary(), "Last event") == "None since launch", "no event yet")
    expect(value(summary(event: now.addingTimeInterval(-20)), "Last event") == "Just now", "event seconds ago")
    expect(value(summary(event: now.addingTimeInterval(-120)), "Last event") == "2 min ago", "event minutes ago")
    expect(value(summary(event: now.addingTimeInterval(-3 * 3600 - 5)), "Last event") == "3 h ago", "event hours ago")
    expect(value(summary(event: now.addingTimeInterval(-2 * 86400)), "Last event") == "2 d ago", "event days ago")
    expect(value(summary(event: now.addingTimeInterval(30)), "Last event") == "Just now", "event slightly in the future")
    expect(value(summary(ax: true), "Accessibility") == "Granted" && !summary(ax: true).offersAccessibilitySettings, "AX granted")
    expect(value(summary(ax: false), "Accessibility") == "Not granted" && summary(ax: false).offersAccessibilitySettings, "AX not granted offers settings")
    expect(value(summary(on: false), "Exact usage").hasPrefix("Off"), "usage off")
    expect(value(summary(on: true), "Exact usage").contains("waiting"), "usage on, no reading")
    let est = UsageReading(session: nil, week: nil, exact: true)
    expect(value(summary(on: true, usage: est), "Exact usage") == "On, reading from Anthropic", "usage exact")
    var fail = UsageReading(session: nil, week: nil, exact: false); fail.note = "Anthropic did not answer"
    expect(value(summary(on: true, usage: fail), "Exact usage") == "On, but unavailable: Anthropic did not answer", "usage unavailable with note")
    fail.needsSignIn = true
    expect(value(summary(on: true, usage: fail), "Exact usage") == "On, but Claude Code is not signed in", "usage needs sign-in")
    expect(summary().rows.map(\.label) == ["Hook", "Last event", "Accessibility", "Exact usage"], "row order")
    // Copy Diagnostics: fixtures full of private names must never reach the text.
    let fixHome = NSHomeDirectory()
    let secrets = ["Quarterly payroll migration", "acme-internal-api", "\(fixHome)/Projects/acme-internal-api", "-Users-ben-Projects-acme-internal-api", "session-7f3a9c", "my secret prompt"]
    let projDir = URL(fileURLWithPath: fixHome).appendingPathComponent(".claude/projects/-Users-ben-Projects-acme-internal-api")
    try? FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
    try? "{\"title\":\"Quarterly payroll migration\",\"prompt\":\"my secret prompt\"}".write(to: projDir.appendingPathComponent("session-7f3a9c.jsonl"), atomically: true, encoding: .utf8)
    var leaky = UsageReading(session: nil, week: nil, exact: false)
    leaky.note = "failed reading \(fixHome)/Projects/acme-internal-api: Quarterly payroll migration"
    let diag = StatusSummary.diagnostics(hookHealth: .healthy, appVersion: "0.12.0", appBuild: "34", lastEvent: now.addingTimeInterval(-180), now: now,
                                         accessibilityGranted: true, exactUsageOn: true, usage: leaky,
                                         chatTitlesUnavailable: true, macOS: StatusSummary.macOSLine(OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)), arch: "Apple silicon (arm64)")
    for secret in secrets { expect(!diag.contains(secret), "diagnostics leaks \(secret)") }
    expect(!diag.contains(fixHome) && !diag.contains("/Users/"), "diagnostics has no home path")
    for line in ["App: 0.12.0 (34)", "macOS 26.2.0", "Hardware: Apple silicon (arm64)", "Hook: Connected (hook 0.12.0)",
                 "Last event: 3 min ago", "Accessibility: Granted", "Exact usage: On, but unavailable", "Chat titles: unavailable"] {
        expect(diag.split(separator: "\n").contains { $0 == Substring(line) }, "diagnostics missing line \(line)")
    }
    expect(diag.contains("Buddy diagnostics\nApp: 0.12.0 (34)\nmacOS 26.2.0\n"), "diagnostics names app version, build and macOS version")
    expect(!diag.contains("Version 26") && !diag.contains("Build "), "diagnostics macOS line is the plain number")
    expect(diag.split(separator: "\n").allSatisfy { !$0.contains(" /") && !$0.hasPrefix("/") && !$0.contains(NSUserName()) }, "diagnostics has no rooted path or user name")
    expect(diag.split(separator: "\n").contains { $0 == "Last Continue: none" }, "diagnostics: no Continue yet says none")
    // Last Continue: category word and time only, never the reason text, a title or a path.
    let leakyOutcome = "skipped: couldn't open \(fixHome)/Projects/acme-internal-api (Quarterly payroll migration)"
    let word = StatusSummary.continueWord(for: leakyOutcome)
    expect(word == "skipped" && StatusSummary.continueWord(for: "sent (not confirmed)") == "sent", "continue outcome word is a category")
    let diag2 = StatusSummary.diagnostics(hookHealth: .healthy, appVersion: "0.12.0", appBuild: "34", lastEvent: nil, now: now,
                                          accessibilityGranted: true, exactUsageOn: false, usage: nil,
                                          chatTitlesUnavailable: false, macOS: StatusSummary.macOSLine(OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)), arch: "x",
                                          lastContinue: (word, now))
    let contLine = diag2.split(separator: "\n").first { $0.hasPrefix("Last Continue:") }.map(String.init) ?? ""
    expect(contLine.range(of: #"^Last Continue: skipped at \d\d:\d\d$"#, options: .regularExpression) != nil, "diagnostics: Last Continue has the word and a time (\(contLine))")
    for secret in secrets { expect(!diag2.contains(secret), "diagnostics Last Continue leaks \(secret)") }
    expect(!diag2.contains("Quarterly") && !diag2.contains("/Users/") && !diag2.contains("couldn't"), "diagnostics Last Continue has no reason text")
}

// MARK: auto-continue safety rules (Tests/ContinueTests.swift), on the main actor with a fake clock
var continueTestsDone = false
MainActor.assumeIsolated { triageTests() }  // Tests/TriageTests.swift
Task { @MainActor in await askTests(); await approvalTests(); await continueTests(); continueTestsDone = true }
while !continueTestsDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

print(failures == 0 ? "all \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
