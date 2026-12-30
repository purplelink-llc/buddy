import Foundation

/// Answering permission requests from terminal chats, up to the real hook binary.
@MainActor
func approvalTests() async {
    func make(_ tool: String, _ input: [String: Any], id: String = "aB3xYz") -> Approval? {
        Approval(id: id, hook: nil, agent: "", tool: tool, input: input, headline: "x", asked: Date())
    }
    // MARK: what is shown
    let push = make("Bash", ["command": "git push\nrm -rf build", "description": "Push", "dangerouslyDisableSandbox": true])!
    expect(push.lines == ["git push", "rm -rf build", "dangerouslyDisableSandbox: true"], "the command and its options, got \(push.lines)")
    expect(make("mcp__x__send", ["to": "a@b.c", "n": 2])!.lines == ["mcp__x__send", "n: 2", "to: a@b.c"], "any other tool in full")
    expect(make("Write", ["file_path": "/x", "content": "a\nb"])!.lines == ["Write", "content: a", "b", "file_path: /x"], "a file in full")
    expect(Approval.wrap("ls \u{202E}x\u{200B}\u{7}\u{A0}é") == ["ls \\u{202e}x\\u{200b}\\u{7}\\u{a0}é"], "characters that hide or reorder text are written out")
    // Letters, marks and symbols that draw nothing, each between two letters.
    for v: UInt32 in [0x3164, 0x115F, 0x1160, 0xFFA0, 0x2800, 0x34F, 0xFE00, 0xFE0E, 0xFE0F, 0xE0100, 0x180B, 0x17B4] {
        let got = Approval.visible("a\(Unicode.Scalar(v)!)b"), want = "a\\u{\(String(v, radix: 16))}b"
        expect(got == want, "U+\(String(v, radix: 16)) is written out, got \(got)")
    }
    for (text, want) in [("\u{FE0F}x", "\\u{fe0f}x"), ("a \u{FE0F}", "a \\u{fe0f}"), ("\u{6F22}\u{FE0F}", "\u{6F22}\\u{fe0f}"),
                         ("1\u{FE0F}", "1\\u{fe0f}"), ("#\u{FE0F}x", "#\\u{fe0f}x"), ("a\u{FE0F}\u{20E3}", "a\\u{fe0f}\u{20E3}"),
                         ("\u{2764}\u{FE0F}\u{FE0F}", "\u{2764}\u{FE0F}\\u{fe0f}")] {
        let got = Approval.visible(text)
        expect(got.unicodeScalars.elementsEqual(want.unicodeScalars), "a selector with no emoji to change is written out, got \(got)")
    }
    // Compared scalar by scalar: == would call a decomposed accent and a precomposed one the same.
    for text in ["caf\u{E9}", "cafe\u{301}", "\u{D55C}\u{AE00}", "\u{1112}\u{1161}\u{11AB}", "\u{6F22}\u{5B57}", "\u{304B}\u{306A}\u{30AB}\u{30CA}",
                 "\u{1F600}", "\u{2764}\u{FE0F}", "\u{A9}\u{FE0F}", "\u{1F44D}\u{1F3FD}", "1\u{FE0F}\u{20E3} #\u{FE0F}\u{20E3} *\u{FE0F}\u{20E3}", "\u{2801}",
                 "\u{E17}\u{E35}\u{E48}", "\u{939}\u{93F}\u{928}\u{94D}\u{926}\u{940}"] {
        let got = Approval.visible(text)
        expect(got.unicodeScalars.elementsEqual(text.unicodeScalars), "ordinary text stays as it is, got \(got) for \(text)")
    }
    let long = Approval.wrap(String(repeating: "a", count: 52) + "b")
    expect(long == [String(repeating: "a", count: 52), "  b"], "a long line goes on indented, got \(long)")
    expect(Approval.wrap(String(repeating: "漢", count: 27)).count == 2, "wide letters count twice")
    expect(Approval.wrap("find . -name '*.log' -mtime +30 -print0 | xargs -0 rm -f")[1] == "  rm -f", "a word is not split")
    let joined = Approval.wrap(String(repeating: "xyz ", count: 100)).map { $0.hasPrefix("  ") ? String($0.dropFirst(2)) : $0 }.joined()
    expect(joined == String(repeating: "xyz ", count: 100), "wrapping loses nothing")
    expect(make("Bash", ["command": Array(repeating: "x", count: 16).joined(separator: "\n")])!.fits, "sixteen lines fit")
    expect(!make("Bash", ["command": Array(repeating: "x", count: 17).joined(separator: "\n")])!.fits, "seventeen do not")
    expect(!make("Bash", ["command": String(repeating: "\n", count: 400) + "rm -rf ~"])!.fits, "nor a command pushed out of sight")
    expect(make("AskUserQuestion", [:]) == nil && make("ExitPlanMode", [:]) == nil && make("Bash", [:], id: "") == nil && make("Bash", [:], id: "../x") == nil,
           "questions, plans and odd ids are not permission requests")
    func decision(_ allow: Bool) -> [String: Any] {
        let o = (try! JSONSerialization.jsonObject(with: Approval.reply(allow: allow)) as! [String: Any])["hookSpecificOutput"] as! [String: Any]
        expect(o["hookEventName"] as? String == "PermissionRequest", "the reply names its event")
        return o["decision"] as! [String: Any]
    }
    expect(NSDictionary(dictionary: decision(true)).isEqual(to: ["behavior": "allow"]), "allow says that and nothing else: no changed input, no rule")
    expect(decision(false)["behavior"] as? String == "deny" && decision(false)["interrupt"] == nil, "deny")

    // MARK: in the list
    var sent: [(String, String)] = [], released: [String] = [], taken = true, ended: [Int32: @MainActor () -> Void] = [:], clock = Date()
    func fresh() -> Store {
        sent = []; released = []; taken = true; ended = [:]
        let store = Store(defaults: UserDefaults(suiteName: scratchSuite("buddy-tests-approve-\(UUID().uuidString)"))!, sound: { _ in }, now: { clock }, processRuns: { _ in true })
        store.onAnswer = { d, id in sent.append((id, String(decoding: d, as: UTF8.self).contains("allow") ? "allow" : "deny")); return taken }
        store.onAnswerElsewhere = { released.append($0) }
        store.watchHook = { ended[$0.pid] = $1 }
        store.apply([event(#"{"hook_event_name":"UserPromptSubmit","session_id":"A","prompt":"go"}"#, at: clock)])
        return store
    }
    func send(_ store: Store, _ json: String, _ tail: String = "", after: TimeInterval = 0) {
        clock += after
        store.apply([event(json, host: "com.apple.Terminal\t\tttys004\t\t\(tail)", at: clock)])
    }
    func call(_ use: String, _ command: String, agent: String = "") -> String {
        #"{"hook_event_name":"PreToolUse","session_id":"A","agent_id":"\#(agent)","tool_name":"Bash","tool_use_id":"\#(use)","tool_input":{"command":"\#(command)"}}"#
    }
    func ask(_ command: String, agent: String = "") -> String {
        #"{"hook_event_name":"PermissionRequest","session_id":"A","agent_id":"\#(agent)","tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#
    }
    func ran(_ use: String, agent: String = "") -> String { #"{"hook_event_name":"PostToolUse","session_id":"A","agent_id":"\#(agent)","tool_use_id":"\#(use)"}"# }
    let settle = Duration.milliseconds(60)

    var store = fresh()
    var chat: Session { store.sessions["A"]! }
    send(store, ask("make"))
    expect(chat.mood == .attention && store.approval(chat) == nil, "without the waiting hook it is only a notice")
    send(store, ask("make"), "one111\t4242:9"); send(store, ask("make")); send(store, call("t1", "make"))
    expect(store.approval(chat)?.lines == ["make"] && chat.approvals.count == 1 && chat.mood == .attention, "one request, in any order of arrival")
    store.hideDetails = true
    expect(store.approval(chat) == nil, "hidden with the details")
    store.decide("A", "one111", allow: true)
    expect(sent.isEmpty, "and cannot be answered while hidden")
    store.hideDetails = false
    store.decide("A", "other", allow: true)
    expect(sent.isEmpty, "a click meant for another request does nothing")
    store.decide("A", "one111", allow: true); store.decide("A", "one111", allow: false)
    ended[4242]!()  // the hook ends as it passes the answer on
    try? await Task.sleep(for: settle)
    expect(sent.map(\.1) == ["allow"] && chat.mood == .working && chat.approvals.isEmpty && released.isEmpty, "answered once, then working")

    store = fresh()
    send(store, call("r1", "ls")); send(store, call("t1", "make")); send(store, ask("make"), "one111\t4242:9")
    send(store, ran("r1"), after: 1)
    expect(store.approval(chat) != nil && released.isEmpty, "a call beside it finishing answers nothing")
    send(store, ran("t1"), after: 5)
    expect(chat.approvals.isEmpty && chat.mood == .working && released == ["one111"], "allowed in the terminal: the card goes and the hook is let go")

    store = fresh()
    send(store, ask("make"), "one111\t4242:9")
    ended[4242]!()
    expect(chat.approvals.isEmpty && chat.mood == .working && sent.isEmpty, "answered no in the terminal: the card goes at once")
    send(store, ask("make"), "two222\t4243:9", after: 5)
    send(store, call("t9", "ls"), after: 5)
    expect(chat.approvals.isEmpty && chat.mood == .working && released.contains("two222"), "the chat moving on takes the card away")
    send(store, ask("make"), "three3\t4244:9", after: 5)
    send(store, #"{"hook_event_name":"Stop","session_id":"A"}"#, after: 5)
    expect(chat.approvals.isEmpty && chat.mood == .done && released.contains("three3"), "so does the end of the turn")
    clock += 1
    send(store, ask("make"), "four44\t4245:9")
    clock += TimeInterval(HookSetup.answerTimeout)
    ended[4245]!()
    expect(chat.approvals.isEmpty && chat.mood == .attention, "past the time limit the prompt is still open in the terminal")

    store = fresh()
    send(store, ask("make", agent: "h1"), "one111\t4242:9"); send(store, ask("test", agent: "h2"), "two222\t4243:9")
    expect(store.approval(chat)?.id == "one111" && chat.attentionText.contains("make"), "two helpers: the first request first")
    send(store, call("z", "ls", agent: "h2"), after: 1)
    expect(chat.approvals.count == 2, "a helper's other call settles nothing")
    store.decide("A", "one111", allow: false)
    try? await Task.sleep(for: settle)
    expect(sent.map(\.1) == ["deny"] && chat.mood == .attention && store.approval(chat)?.id == "two222" && chat.attentionText.contains("test"), "then the second")
    taken = false
    store.decide("A", "two222", allow: true)
    try? await Task.sleep(for: settle)
    expect(chat.mood == .attention && chat.approvals.isEmpty && chat.attentionText.contains("didn't arrive"), "a late answer says so")

    store = fresh()
    send(store, ask(Array(repeating: "x", count: 30).joined(separator: "\\n")), "one111\t4242:9")
    store.decide("A", "one111", allow: true)
    expect(sent.isEmpty, "what cannot be shown whole cannot be allowed")
    store.decide("A", "one111", allow: false)
    try? await Task.sleep(for: settle)
    expect(sent.map(\.1) == ["deny"], "but it can be denied")

    // MARK: answered in the terminal, as Claude Code 2.1.358 reports it
    let chats = FileManager.default.temporaryDirectory.appendingPathComponent("buddy-answered-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: chats) }
    var transcript = chats
    /// A chat that asked to run "make" (call t1): with Buddy's card, or with only the notice (switch off, Claude app).
    func asking(card: Bool = true, agent: String = "") -> Store {
        let store = fresh()
        transcript = chats.appendingPathComponent(UUID().uuidString + ".jsonl")
        try! FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        send(store, #"{"hook_event_name":"UserPromptSubmit","session_id":"A","prompt":"go","transcript_path":"\#(transcript.path)"}"#)
        if !agent.isEmpty { send(store, call("a0", "helper"), after: 1) }  // the call that started the helper
        send(store, call("t1", "make", agent: agent), after: 1)
        send(store, ask("make", agent: agent))
        if card { send(store, ask("make", agent: agent), "one111\t4242:9") }
        return store
    }
    func write(_ lines: [String], agent: String = "") {
        let file = agent.isEmpty ? transcript : transcript.deletingPathExtension().appendingPathComponent("subagents/agent-\(agent).jsonl")
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try! (old + lines.map { $0 + "\n" }.joined()).write(to: file, atomically: true, encoding: .utf8)
    }
    func result(_ use: String, _ text: String = "The user doesn't want to proceed with this tool use.") -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"\#(text)","is_error":true,"tool_use_id":"\#(use)"}]},"timestamp":"\#(format.string(from: clock))"}"#
    }
    let marker = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#
    let use = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make"}}]}}"#
    func tick(_ store: Store) { clock += 15; store.checkQuietSessions() }

    // Yes: no event and the hook stays until the command is over, but the transcript says it started.
    store = asking()
    write([use])
    tick(store); tick(store)
    expect(store.approval(chat)?.id == "one111" && released.isEmpty, "still asked: the card stays")
    let format = ISO8601DateFormatter()
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func started(_ use: String) -> String {
        clock += 2
        return #"{"type":"call-started","timestamp":"\#(format.string(from: clock))","toolUseId":"\#(use)","name":"Bash"}"#
    }
    write([started("t9")])
    tick(store)
    expect(store.approval(chat) != nil, "another call starting says nothing")
    write([started("t1")])
    tick(store)
    expect(chat.approvals.isEmpty && chat.mood == .working && released == ["one111"], "allowed: the card goes while the command runs, got \(chat.mood) \(released)")
    send(store, ran("t1"), after: 1)
    expect(chat.mood == .working && released == ["one111"], "and its end changes nothing")

    // Yes to a helper, and to any call Claude Code writes no start for: the card goes when the call is over.
    store = asking()
    write([use]); tick(store)
    send(store, ran("t1"), after: 1)
    expect(chat.approvals.isEmpty && chat.mood == .working && released == ["one111"], "until the command has run")

    // A plain No, or Escape: the hook is stopped, no event follows.
    store = asking()
    clock += 2; write([use, result("t1"), marker])
    ended[4242]!()
    expect(chat.approvals.isEmpty && chat.mood == .working && sent.isEmpty, "No or Escape: the card goes at once")
    tick(store)
    expect(chat.mood == .idle && chat.activity == "Interrupted", "and the chat is seen to have stopped")

    // No with an instruction: the hook stays, no event until Claude has written its whole reply.
    store = asking()
    clock += 2; write([use, result("t1", "The user said: do something else")])
    expect(store.approval(chat) != nil, "nothing has looked yet")
    tick(store)
    expect(chat.approvals.isEmpty && chat.mood == .working && released == ["one111"] && sent.isEmpty, "denied with an instruction: the card goes and the hook is let go, got \(chat.mood) \(released)")

    // Yes, and the command fails: PostToolUseFailure, which Buddy does not hear.
    store = asking()
    clock += 5; write([use, result("t1", "Exit code 1")])
    tick(store)
    expect(chat.approvals.isEmpty && chat.mood == .working && released == ["one111"], "a failed command was answered too")

    // A helper's plain No leaves its hook waiting, and its result is in the helper's own transcript.
    store = asking(agent: "h1")
    clock += 2; write([result("t1")], agent: "h1")
    send(store, ran("a0"))  // the helper is over
    expect(store.approval(chat) != nil, "that another call finished says nothing")
    tick(store)
    expect(chat.approvals.isEmpty && chat.mood == .working && released == ["one111"], "a helper denied: the card goes")

    // Without Buddy's card the chat only waits.
    store = asking(card: false)
    write([use]); tick(store)
    expect(chat.mood == .attention, "no card, still open: it waits")
    clock += 2; write([result("t1")])
    tick(store)
    expect(chat.mood == .working && chat.waitingSince == nil, "no card, denied with an instruction: no longer waiting")
    store = asking(card: false)
    clock += 2; write([use, result("t1"), marker])
    tick(store)
    expect(chat.mood == .idle && chat.activity == "Interrupted", "no card, No or Escape")

    // Never on less than a result for that call, written after it was asked.
    store = asking()
    write([result("t9"), #"{"type":"api-request-blob","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1"}]}}"#])
    write([result("t1")], agent: "h1")
    tick(store)
    expect(store.approval(chat) != nil && released.isEmpty, "another call, another kind of line or another file settles nothing")
    clock -= 3600; let early = result("t1"); clock += 3600
    write([early]); tick(store)
    expect(store.approval(chat) != nil, "nor a result from before the request")

    // Two helpers waiting, the first denied.
    store = asking(agent: "h1")
    send(store, call("t2", "test", agent: "h2")); send(store, ask("test", agent: "h2"), "two222\t4243:9")
    clock += 2; write([result("t1")], agent: "h1")
    tick(store)
    expect(store.approval(chat)?.id == "two222" && chat.mood == .attention && chat.attentionText.contains("test") && released == ["one111"], "the second is still asked")

    // A question that waits beside it is not answered by it.
    store = asking(agent: "h1")
    send(store, #"{"hook_event_name":"PreToolUse","session_id":"A","tool_name":"AskUserQuestion","tool_use_id":"q1","tool_input":{}}"#, after: 2)
    clock += 2; write([result("t1")], agent: "h1")
    tick(store)
    expect(chat.approvals.isEmpty && chat.mood == .attention && released == ["one111"], "the question still waits")

    // MARK: a quiet moment for an update
    store = fresh()
    clock += 3600
    expect(!store.restingFor(300), "not while a chat works")
    send(store, #"{"hook_event_name":"Stop","session_id":"A"}"#)
    clock += 3600
    expect(!store.restingFor(300), "nor before you saw that it finished")
    store.dismiss("A")
    expect(store.restingFor(300), "then")
    clock += 1

    // MARK: the settings entry
    let both = try! HookSetup.merged(["model": "opus"], answers: true, approvals: true)
    expect(HookSetup.hasApprovals(both) && HookSetup.hasAnswers(both) && !HookSetup.hasApprovals(try! HookSetup.merged(both, answers: true)), "its own entry, on and off")
    expect(NSDictionary(dictionary: HookSetup.unmerged(both)).isEqual(to: ["model": "opus"]), "and it comes out whole")
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("buddy-approve-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    guard let hook = ProcessInfo.processInfo.environment["BUDDY_HOOK"] else { return print("skipped permission requests through the hook") }
    let setup = HookSetup(claudeDir: root.appendingPathComponent(".claude"), bundledHook: URL(fileURLWithPath: hook))
    try! setup.connect()
    expect(setup.answers && !setup.approvals, "connecting leaves permission requests off")
    try! setup.setApprovals(true); try! setup.connect(); try! setup.setAnswers(false)
    expect(setup.approvals && !setup.answers, "a repair and the other switch keep your choice")

    // MARK: the real hook
    let inbox = root.appendingPathComponent("Library/Application Support/Buddy/inbox")
    try! fm.createDirectory(at: inbox, withIntermediateDirectories: true)
    /// In a terminal (`script` makes one) unless told otherwise.
    func start(_ tool: String, terminal: Bool = true, env: [String: String] = [:]) -> (Process, URL) {
        let name = UUID().uuidString, input = root.appendingPathComponent(name + ".in"), out = root.appendingPathComponent(name + ".out")
        try! Data(#"{"session_id":"S","hook_event_name":"PermissionRequest","tool_name":"\#(tool)","tool_input":{"command":"make"}}"#.utf8).write(to: input)
        // The shell is the process here, so it writes down how the hook ended (128 + n means signal n).
        let line = "\"\(hook)\" Approve < \"\(input.path)\" > \"\(out.path)\"; echo $? > \"\(out.path).status\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: terminal ? "/usr/bin/script" : "/bin/sh")
        p.arguments = terminal ? ["-q", "/dev/null", "/bin/sh", "-c", line] : ["-c", line]
        p.environment = ["HOME": root.path].merging(env) { $1 }
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        try! p.run()
        return (p, out)
    }
    func arrived() async -> HookEvent? {
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(50))
            for f in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                defer { try? fm.removeItem(at: f) }
                return HookEvent(data: try! Data(contentsOf: f), date: Date())
            }
        }
        return nil
    }
    func expectExitZero(_ out: URL, _ what: String, line: Int = #line) {
        let status = (try? String(contentsOfFile: out.path + ".status", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        expect(status == "0", "\(what): the hook exited with \(status ?? "nothing")", line: line)
    }
    let (first, out) = start("Bash")
    let live = await arrived()
    expect(live?.approval?.lines == ["make"] && live?.approval?.hook?.isRunning == true && live?.host.tty.hasPrefix("tty") == true, "in a terminal the hook waits, got \(String(describing: live?.host))")
    if let id = live?.approval?.id {
        let took = await Ask.deliver(Approval.reply(allow: false), id: id, inbox: inbox)
        first.waitUntilExit()
        expectExitZero(out, "a permission request")
        expect(took && (try? Data(contentsOf: out)) == Approval.reply(allow: false), "the answer reaches Claude Code unchanged")
    } else {
        first.terminate(); first.waitUntilExit()
        expectExitZero(out, "a permission request")
    }
    for (what, run) in [("a question", start("AskUserQuestion")), ("a plan", start("ExitPlanMode")), ("no terminal", start("Bash", terminal: false)),
                        ("a chat in the Claude app", start("Bash", env: ["CLAUDE_CODE_HOST_SESSION_ID": "local_1"]))] {
        run.0.waitUntilExit()
        expectExitZero(run.1, what)
        expect((try! Data(contentsOf: run.1)).isEmpty && (try! fm.contentsOfDirectory(atPath: inbox.path)).isEmpty, "\(what): the hook leaves at once")
    }
}
