import Foundation

/// Poses, plan steps, helpers, answers in the list, quiet and private modes, the shortcut's target, closed windows.
@MainActor
func triageTests() {
    var clock = Date()
    var played: [String] = []
    var running = true
    let defaults = UserDefaults(suiteName: scratchSuite("buddy-tests-triage-\(UUID().uuidString)"))!
    func make() -> Store { Store(defaults: defaults, sound: { played.append($0) }, now: { clock }, processRuns: { _ in running }) }
    func send(_ store: Store, _ json: String, process: String = "") {
        store.apply([event(json, host: "com.apple.Terminal\t\tttys004\t\(process)", at: clock)])
    }

    // MARK: what the dog acts out
    expect(Work(tool: "Edit") == .typing && Work(tool: "Read") == .reading && Work(tool: "Grep") == .searching
           && Work(tool: "Bash") == .running && Work(tool: "Agent") == .helpers && Work(tool: "mcp__x__y") == .thinking, "tools to poses")
    expect(Work.wait(sinceLastChange: 100) == 0.75 && Work.wait(sinceLastChange: 1) == 2, "poses change at most every 3 s")

    let store = make()
    send(store, #"{"hook_event_name":"UserPromptSubmit","session_id":"A","cwd":"/p/Acme","prompt":"go"}"#)
    expect(store.currentWork == .thinking, "thinking after a prompt")
    send(store, #"{"hook_event_name":"PreToolUse","session_id":"A","tool_name":"Edit","tool_input":{}}"#)
    expect(store.currentWork == .typing, "typing while editing")

    // MARK: steps and helpers
    send(store, #"{"hook_event_name":"PreToolUse","session_id":"A","tool_name":"TodoWrite","tool_input":{"todos":[{"status":"completed"},{"status":"in_progress"},{"status":"pending"}]}}"#)
    expect(store.text(for: store.sessions["A"]!).steps == "1 of 3 steps", "steps from TodoWrite")
    send(store, #"{"hook_event_name":"PreToolUse","session_id":"A","agent_id":"h1","tool_name":"TodoWrite","tool_input":{"todos":[{"status":"pending"},{"status":"pending"}]}}"#)
    expect(store.text(for: store.sessions["A"]!).steps == "1 of 3 steps · 1 helper", "a helper is counted, and its own plan is not the chat's")
    expect(store.currentWork == .helpers, "a helper at work shows the helper pose")
    clock += 121
    expect(store.text(for: store.sessions["A"]!).steps == "1 of 3 steps", "a helper gone quiet is no longer counted")
    var steps = Steps()
    for _ in 0..<3 { steps.note("TaskCreate", ["subject": "x"]) }
    steps.note("TaskUpdate", ["taskId": "1", "status": "completed"])
    steps.note("TaskUpdate", ["taskId": "3", "status": "deleted"])
    expect(steps.text == "1 of 2 steps", "steps from TaskCreate and TaskUpdate, got \(steps.text ?? "none")")
    steps.note("mcp__ccd_turn__update_plan", ["items": [["status": "pending"], ["status": "pending"]]])
    steps.note("mcp__ccd_turn__update_plan", ["done": [1], "start": 2])
    expect(steps.text == "1 of 2 steps", "steps from the Claude app's plan")
    steps.note("TodoWrite", ["todos": [["status": "completed"]]])
    expect(steps.text == nil, "a one-step plan says nothing")

    // MARK: a helper's work never answers for you
    send(store, #"{"hook_event_name":"PermissionRequest","session_id":"A","tool_name":"Bash","tool_input":{"description":"Push"}}"#)
    send(store, #"{"hook_event_name":"PreToolUse","session_id":"A","agent_id":"h1","tool_name":"Read","tool_input":{}}"#)
    send(store, #"{"hook_event_name":"PostToolUse","session_id":"A","agent_id":"h1"}"#)
    expect(store.sessions["A"]!.mood == .attention, "a helper working on leaves the chat waiting for you")
    send(store, #"{"hook_event_name":"PostToolUse","session_id":"A"}"#)
    expect(store.sessions["A"]!.mood == .working && store.sessions["A"]!.waitingSince == nil, "the chat's own tool running means you answered")
    send(store, #"{"hook_event_name":"PermissionRequest","session_id":"A","agent_id":"h1","tool_name":"Bash","tool_input":{}}"#)
    send(store, #"{"hook_event_name":"PostToolUse","session_id":"A","agent_id":"h1"}"#)
    expect(store.sessions["A"]!.mood == .working, "a helper's own request is answered by its own tool running")

    // MARK: the answer in the list
    let md = "## Done\n\nThe **fix** is in `Login.swift`, see [the PR](https://x.y/1).\n\n```swift\nlet a = 1\n```\n| a | b |\n|---|---|\n- one\n* two\n---\nsnake_case_name and 2 * 3 * 4 stay"
    expect(Preview.plain(md) == "Done\nThe fix is in Login.swift, see the PR.\n• one\n• two\nsnake_case_name and 2 * 3 * 4 stay", "Markdown to plain words, got \(Preview.plain(md))")
    expect(Preview.plain(String(repeating: "word ", count: 2000)).count <= Preview.limit, "long answers are cut")
    expect(Preview.plain("") == "" && Preview.plain("```\nonly code\n```") == "", "nothing to say says nothing")
    let before = store.celebration.count
    clock += 200
    send(store, #"{"hook_event_name":"Stop","session_id":"A","last_assistant_message":"All **212** tests pass."}"#)
    expect(store.text(for: store.sessions["A"]!).preview == "All 212 tests pass.", "the answer shows once it finished")
    expect(store.celebration == .init(count: before + 1, big: true), "a long turn gets the big celebration")
    send(store, #"{"hook_event_name":"UserPromptSubmit","session_id":"A","prompt":"next"}"#)
    expect(store.sessions["A"]!.preview.isEmpty && store.sessions["A"]!.steps.text == nil, "a new prompt starts clean")

    // MARK: rows of different heights
    expect(RowLayout.height(answerLines: 0, open: true) == 46 && RowLayout.height(answerLines: 1, open: false) == 64
           && RowLayout.height(answerLines: 30, open: false) == 78 && RowLayout.height(answerLines: 30, open: true) == 218, "row heights")
    expect(RowLayout.index(atDistanceIntoList: 60, scrolled: 0, heights: [78, 46]) == 0
           && RowLayout.index(atDistanceIntoList: 85, scrolled: 0, heights: [78, 46]) == 1
           && RowLayout.index(atDistanceIntoList: 130, scrolled: 0, heights: [78, 46]) == nil, "swipes find the right row")
    expect(RowLayout.listHeight([78, 46]) == 128 && RowLayout.listHeight([218, 218]) == 288, "list height adds up, then scrolls")

    // MARK: rows stay put under the pointer
    let two = make()
    for id in ["x", "y"] { send(two, #"{"hook_event_name":"UserPromptSubmit","session_id":"\#(id)","prompt":"p"}"#); clock += 1 }
    expect(two.ordered.map(\.id) == ["y", "x"], "newest first")
    two.holdOrder(true)
    send(two, #"{"hook_event_name":"PermissionRequest","session_id":"x","tool_name":"Bash","tool_input":{}}"#)
    clock += 1
    send(two, #"{"hook_event_name":"UserPromptSubmit","session_id":"z","prompt":"p"}"#)
    expect(two.ordered.map(\.id) == ["y", "x", "z"], "rows hold still while pointed at, new ones at the bottom, got \(two.ordered.map(\.id))")
    two.holdOrder(false)
    expect(two.ordered.first?.id == "x", "then sort again")

    // MARK: the shortcut goes to the longest wait
    clock += 5
    send(two, #"{"hook_event_name":"PermissionRequest","session_id":"y","tool_name":"Bash","tool_input":{}}"#)
    clock += 5
    send(two, #"{"hook_event_name":"Notification","session_id":"x","message":"still waiting"}"#)
    expect(two.nextUp?.id == "x", "the longest wait, though it was updated last")
    two.dismiss("x")
    expect(two.nextUp?.id == "y", "then the next")
    send(two, #"{"hook_event_name":"Stop","session_id":"y"}"#)
    expect(two.nextUp?.id == "y", "then what finished")
    two.dismiss("y")
    expect(two.nextUp == nil, "nothing waits, nothing opens")

    // MARK: quiet, muted, calls
    let quiet = make()
    func ask(_ id: String) {
        send(quiet, #"{"hook_event_name":"UserPromptSubmit","session_id":"\#(id)","prompt":"p"}"#)
        send(quiet, #"{"hook_event_name":"PermissionRequest","session_id":"\#(id)","tool_name":"Bash","tool_input":{}}"#)
    }
    played = []
    quiet.quietUntil = clock.addingTimeInterval(3600)
    ask("q")
    expect(played.isEmpty && quiet.peek == nil && quiet.attentionCount == 1 && quiet.nudge == 1, "quiet: no sound, no opening, still orange")
    expect(quiet.remind() && quiet.nudge == 1, "quiet: no reminders either")
    clock += 3601
    expect(quiet.quietUntil == nil && !quiet.isQuiet, "quiet ends by itself")
    expect(quiet.remind() && quiet.nudge == 2 && played.isEmpty, "a reminder makes no sound")
    ask("r")
    expect(played == ["Ping"] && quiet.peek == "r", "sound and opening are back")
    played = []
    quiet.microphoneInUse = { true }
    expect(!quiet.isQuiet, "the microphone matters only when asked to")
    quiet.quietOnCalls = true
    ask("s")
    expect(played.isEmpty && quiet.attentionCount == 3, "quiet on a call")
    quiet.quietOnCalls = false
    send(quiet, #"{"hook_event_name":"UserPromptSubmit","session_id":"t","prompt":"p"}"#)
    quiet.toggleMute("t")
    let nudges = quiet.nudge
    ask("t")
    expect(played.isEmpty && quiet.nudge == nudges && quiet.sessions["t"]!.mood == .attention, "a muted chat only changes color")
    for id in ["q", "r", "s"] { quiet.dismiss(id) }
    expect(!quiet.remind(), "reminders stop when only a muted chat waits")

    // MARK: hidden details leak nothing
    let secret = make()
    secret.hideDetails = true
    send(secret, #"{"hook_event_name":"UserPromptSubmit","session_id":"S","cwd":"/p/Payroll","prompt":"raise salaries"}"#)
    var seen: [Store.RowText] = [secret.text(for: secret.sessions["S"]!)]
    send(secret, #"{"hook_event_name":"PreToolUse","session_id":"S","tool_name":"Edit","tool_input":{"file_path":"/p/Payroll/salaries.csv"}}"#)
    seen.append(secret.text(for: secret.sessions["S"]!))
    send(secret, #"{"hook_event_name":"PermissionRequest","session_id":"S","tool_name":"Bash","tool_input":{"description":"Email the salaries"}}"#)
    seen.append(secret.text(for: secret.sessions["S"]!))
    send(secret, #"{"hook_event_name":"Stop","session_id":"S","last_assistant_message":"Payroll sent"}"#)
    seen.append(secret.text(for: secret.sessions["S"]!))
    expect(seen.allSatisfy { !"\($0)".lowercased().contains("alar") && !"\($0)".contains("Payroll") && $0.name == "Chat 1" }, "hidden details stay hidden, got \(seen)")
    secret.hideDetails = false
    expect(secret.text(for: secret.sessions["S"]!).name == "Payroll", "and come back")

    // MARK: a closed window
    let closed = make()
    send(closed, #"{"hook_event_name":"UserPromptSubmit","session_id":"C","prompt":"p"}"#, process: "4242:99")
    clock += 20
    closed.checkQuietSessions()
    expect(closed.sessions["C"]!.mood == .working, "a quiet chat whose Claude runs is still working")
    running = false
    closed.checkQuietSessions()
    expect(closed.sessions["C"]!.mood == .idle && closed.sessions["C"]!.activity == "Closed before it finished", "a closed window is noticed")
    expect(ClaudeProcess("") == nil && ClaudeProcess("1:5") == nil && ClaudeProcess("x:5") == nil, "odd process fields are ignored")
    expect(ClaudeProcess("\(getpid()):1")?.isRunning == false, "a reused process number does not count")

    // MARK: left out of Auto-continue
    let auto = make()
    auto.autoContinueOn = true
    send(auto, #"{"hook_event_name":"UserPromptSubmit","session_id":"L","prompt":"p"}"#)
    send(auto, #"{"hook_event_name":"StopFailure","session_id":"L","error":"rate_limit","last_assistant_message":"resets 3:30pm (America/Chicago)"}"#)
    expect(auto.autoContinueAt != nil, "due after the reset")
    auto.toggleLeftOut("L")
    var handed = 0
    auto.onContinue = { s, _ in handed += s.count }
    clock = auto.sessions["L"]!.limitResetsAt!.addingTimeInterval(600)
    auto.runAutoContinue()
    expect(auto.autoContinueAt == nil && handed == 0 && make().isLeftOut("L"), "left out, also after a relaunch")
    auto.toggleLeftOut("L")
    auto.runAutoContinue()
    expect(!auto.isLeftOut("L") && handed == 1, "and back in")
    auto.autoContinueOn = false
}
