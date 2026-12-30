import Foundation

private let twoQuestions = #"{"questions":[{"question":"Which color?","header":"Color","multiSelect":false,"options":[{"label":"Red","description":"Warm"},{"label":"Green","description":"Calm"}]},{"question":"Which sizes?","header":"Size","multiSelect":true,"options":[{"label":"S"},{"label":"M"}]}]}"#

/// Answering Claude's questions from the list, up to the real hook binary.
@MainActor
func askTests() async {
    let input = try! JSONSerialization.jsonObject(with: Data(twoQuestions.utf8)) as! [String: Any]
    var ask = Ask(id: "aB3xYz", hook: nil, input: input)!
    expect(ask.questions.count == 2 && ask.current?.options[1].label == "Green" && ask.questions[1].multiple, "question read")
    ask.answer("  ")
    expect(ask.answers.isEmpty && ask.reply == nil, "an empty answer is no answer")
    ask.answer("Green"); ask.back(); ask.answer("Red")
    expect(ask.answers == ["Red"] && ask.current?.text == "Which sizes?" && ask.reply == nil, "back, then on to the next")
    ask.answer("S, M")
    let reply = try! JSONSerialization.jsonObject(with: ask.reply!) as! [String: Any]
    let output = reply["hookSpecificOutput"] as! [String: Any], decision = output["decision"] as! [String: Any]
    let updated = decision["updatedInput"] as! [String: Any]
    expect(output["hookEventName"] as? String == "PermissionRequest" && decision["behavior"] as? String == "allow"
           && updated["answers"] as? [String: String] == ["Which color?": "Red", "Which sizes?": "S, M"]
           && (updated["questions"] as? [Any])?.count == 2, "the reply Claude Code expects")
    expect(Ask(id: "../../x", hook: nil, input: input) == nil && Ask(id: "", hook: nil, input: input) == nil, "odd ids are refused")
    expect(Ask(id: "a", hook: nil, input: ["questions": [["header": "x"]]]) == nil && Ask(id: "a", hook: nil, input: [:]) == nil, "unreadable questions go to the chat")
    let q: [String: Any] = ["question": "Same?", "options": []]
    expect(Ask(id: "a", hook: nil, input: ["questions": [q, q]]) == nil, "two questions with the same words go to the chat")

    // MARK: in the list
    var hookRuns = true, taken = true, sent: [String] = []
    let store = Store(defaults: UserDefaults(suiteName: scratchSuite("buddy-tests-ask-\(UUID().uuidString)"))!, sound: { _ in }, processRuns: { _ in hookRuns })
    var released: [String] = []
    store.onAnswerElsewhere = { released.append($0) }
    store.onAnswer = { _, id in sent.append(id); return taken }
    func send(_ json: String, id: String = "") { store.apply([event(json, host: "com.apple.Terminal\t\tttys004\t\t\(id)\t4242:9", at: Date())]) }
    func asks(_ id: String) { send(#"{"hook_event_name":"PermissionRequest","session_id":"A","tool_name":"AskUserQuestion","tool_input":\#(twoQuestions)}"#, id: id) }
    send(#"{"hook_event_name":"UserPromptSubmit","session_id":"A","prompt":"go"}"#)
    asks("")
    expect(store.sessions["A"]!.attentionText == "Has a question for you" && store.question(store.sessions["A"]!) == nil, "without the waiting hook it is only a notice")
    asks("one111")
    expect(store.question(store.sessions["A"]!)?.question.text == "Which color?", "the question shows")
    asks("")
    expect(store.question(store.sessions["A"]!) != nil, "the other hook's notice does not remove it")
    store.hideDetails = true
    expect(store.question(store.sessions["A"]!) == nil, "hidden with the details")
    store.hideDetails = false
    store.answer("A", "Red")
    expect(sent.isEmpty && store.question(store.sessions["A"]!)?.question.text == "Which sizes?", "nothing is sent before the last answer")
    store.answer("A", "M")
    store.answer("A", "S")
    try? await Task.sleep(for: .milliseconds(100))
    expect(sent == ["one111"] && store.sessions["A"]!.mood == .working && store.sessions["A"]!.ask == nil, "sent once, then working")
    asks("two222")
    send(#"{"hook_event_name":"PostToolUse","session_id":"A"}"#)
    expect(store.sessions["A"]!.ask == nil && released == ["two222"], "answered in the chat: the question goes and its hook is let go, got \(released)")
    asks("three3")
    hookRuns = false
    store.checkQuietSessions()
    expect(store.sessions["A"]!.ask == nil, "escaped in the chat: the question goes")
    hookRuns = true; taken = false
    asks("four44")
    store.answer("A", "Red"); store.answer("A", "M")
    try? await Task.sleep(for: .milliseconds(100))
    expect(store.sessions["A"]!.mood == .attention && store.sessions["A"]!.attentionText.contains("didn't arrive"), "a late answer says so")

    // MARK: the settings entry
    let merged = try! HookSetup.merged(["model": "opus"], answers: true)
    let groups = (merged["hooks"] as! [String: Any])["PermissionRequest"] as! [[String: Any]]
    expect(groups.count == 2 && groups[1]["matcher"] as? String == "AskUserQuestion" && HookSetup.hasAnswers(merged), "answering adds one entry")
    expect(!HookSetup.hasAnswers(try! HookSetup.merged(merged)) && NSDictionary(dictionary: HookSetup.unmerged(merged)).isEqual(to: ["model": "opus"]), "and comes out whole")
    expect(RowLayout.listHeight([330, 46], tallest: 330) == 332 + 0 && RowLayout.listHeight([900], tallest: 900) == 460, "a question shows whole, up to a point")

    // MARK: the real hook
    guard let hook = ProcessInfo.processInfo.environment["BUDDY_HOOK"] else { return print("skipped answering through the hook") }
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("buddy-ask-\(UUID().uuidString)")
    let inbox = home.appendingPathComponent("Library/Application Support/Buddy/inbox")
    try! FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    func start() -> (Process, Pipe) {
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: hook); p.arguments = ["Answer"]; p.environment = ["HOME": home.path]
        p.standardInput = i; p.standardOutput = o
        try! p.run()
        i.fileHandleForWriting.write(Data(#"{"session_id":"S","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":\#(twoQuestions)}"#.utf8))
        try! i.fileHandleForWriting.close()
        return (p, o)
    }
    func waiting() async -> Ask? {
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(50))
            for f in (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                defer { try? FileManager.default.removeItem(at: f) }
                return HookEvent(data: try! Data(contentsOf: f), date: Date())?.ask
            }
        }
        return nil
    }
    /// A hook whose question never arrived, most likely because it crashed: say how it ended.
    func missing(_ p: Process) {
        let running = p.isRunning
        if running { p.terminate() }
        expectHookExit(p, "a question's hook", sent: running ? SIGTERM : nil)
        expect(false, "the hook passes the question on")
    }
    let (first, out) = start()
    guard var live = await waiting() else { return missing(first) }
    expect(live.hook?.pid == first.processIdentifier && live.hook?.isRunning == true, "the hook names itself and waits")
    live.answer("Green"); live.answer("a \"quoted\" – naïve answer")
    let bytes = live.reply!  // once: the order of JSON keys can differ between two calls
    let arrived = await Ask.deliver(bytes, id: live.id, inbox: inbox)
    expectHookExit(first, "answering")
    let printed = out.fileHandleForReading.readDataToEndOfFile()
    expect(arrived && printed == bytes, "the answer reaches Claude Code unchanged")
    let (freed, empty) = start()
    guard let settled = await waiting() else { return missing(freed) }
    let let_go = await Ask.deliver(Data(), id: settled.id, inbox: inbox)
    expectHookExit(freed, "an empty reply")
    expect(let_go && empty.fileHandleForReading.readDataToEndOfFile().isEmpty, "an empty reply ends the hook without a word")
    let (second, silent) = start()
    guard let gone = await waiting() else { return missing(second) }
    second.terminate()
    expectHookExit(second, "a stopped hook", sent: SIGTERM)
    expect(gone.hook?.isRunning == false, "a stopped hook is noticed")
    let late = await Ask.deliver(live.reply!, id: gone.id, inbox: inbox)
    expect(!late && (try! FileManager.default.contentsOfDirectory(atPath: inbox.path)).isEmpty, "a late answer is taken back")
    _ = silent
    let (third, nothing) = start()
    _ = await waiting()
    try! FileManager.default.removeItem(at: inbox)
    for _ in 0..<40 where third.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
    expect(!third.isRunning && nothing.fileHandleForReading.readDataToEndOfFile().isEmpty, "Buddy quitting leaves the question to the chat")
    if third.isRunning { third.terminate() }
}
