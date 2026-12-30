import AppKit
import SwiftUI

// Renders README and website images from Buddy's real views with made-up sessions, so no
// screenshot ever shows a real desktop or real chats. Built and run by `./build.sh demo`
// (with HOME pointed at a throwaway folder); writes PNGs into the directory given.

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "design/demo")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
UserDefaults.standard.set(true, forKey: "setupDeferred")  // no first-run banner in the images
PillView.plainListForImages = true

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

func event(_ json: String, at date: Date = Date()) -> HookEvent {
    HookEvent(data: Data(("com.apple.Terminal\t\tttys001\n" + json).utf8), date: date)!
}

@MainActor
func render(_ name: String, height: CGFloat, expanded: Bool, _ events: [HookEvent], autoOn: Bool = false,
            usage: UsageReading? = nil, week: Bool = false, hide: Bool = false, open: String? = nil, review: String? = nil, asleep: Bool = false) {
    PillView.asleepForImages = asleep
    let defaults = UserDefaults(suiteName: scratchSuite("buddy-demo-\(UUID().uuidString)"))!
    defaults.set(autoOn, forKey: "autoTypeContinue")
    if week { defaults.set("week", forKey: "notchWindow") }
    let store = Store(defaults: defaults, sound: { _ in })
    store.apply(events)
    store.usage = usage
    store.hideDetails = hide
    let screen = NSRect(x: 0, y: 0, width: 760, height: height)
    let ui = UIState(store: store, geometry: NotchGeometry(screenFrame: screen, notchWidth: 186, barHeight: 32))
    ui.hovering = expanded
    ui.openAnswer = open
    ui.reviewing = review

    let scene = ZStack(alignment: .top) {
        LinearGradient(colors: [Color(red: 0.16, green: 0.12, blue: 0.24), Color(red: 0.05, green: 0.05, blue: 0.09)],
                       startPoint: .top, endPoint: .bottom)
        Rectangle().fill(.white.opacity(0.08)).frame(height: 32)
        PillView(store: store, ui: ui)
    }
    .frame(width: screen.width, height: screen.height)

    let renderer = ImageRenderer(content: scene)
    renderer.scale = 2
    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
        fatalError("could not render \(name)")
    }
    try! png.write(to: outDir.appendingPathComponent("\(name).png"))
    print("wrote \(name).png")
}

/// Every mood, large, for checking the character's drawing.
@MainActor
func renderCharacterSheet() {
    let poses: [(String, Guy)] = [
        ("thinking", Guy(mood: .working, size: 110)), ("reading", Guy(mood: .working, work: .reading, size: 110)),
        ("typing", Guy(mood: .working, work: .typing, size: 110)), ("searching", Guy(mood: .working, work: .searching, size: 110)),
        ("running", Guy(mood: .working, work: .running, size: 110)), ("helpers", Guy(mood: .working, work: .helpers, size: 110)),
        ("needs you", Guy(mood: .attention, size: 110)), ("finished", Guy(mood: .done, size: 110)),
        ("paused", Guy(mood: .paused, size: 110)), ("asleep", Guy(mood: .idle, size: 110, asleep: true)),
    ]
    func small(_ i: Int) -> Guy {
        let g = poses[i].1
        return Guy(mood: g.mood, work: g.work, size: 21, asleep: poses[i].0 == "asleep")
    }
    let sheet = VStack(spacing: 34) {
        ForEach([0, 5], id: \.self) { start in
            HStack(spacing: 30) {
                ForEach(start..<start + 5, id: \.self) { i in
                    VStack(spacing: 12) {
                        poses[i].1
                        Text(poses[i].0).font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
                        small(i).frame(width: 32)
                    }
                }
            }
        }
    }
    .padding(40)
    .background(.black)
    let renderer = ImageRenderer(content: sheet)
    renderer.scale = 2
    let png = NSBitmapImageRep(data: renderer.nsImage!.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    try! png.write(to: outDir.appendingPathComponent("character.png"))
    print("wrote character.png")
}

MainActor.assumeIsolated {
    renderCharacterSheet()
    let now = Date()
    let earlier = now.addingTimeInterval(-192)

    // The list: one session needs you, one is working, one just finished.
    let answer = "The release notes are ready in **CHANGELOG.md**.\\n\\n- Three new features, each in one line\\n- Two fixes people asked for\\n- A short note about the new minimum version\\n\\nI left the date blank. Tell me when you plan to ship and I'll fill it in."
    let threeChats = [
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"a","cwd":"/Users/me/Code/acme","prompt":"fix the flaky login test"}"#, at: earlier),
        event(#"{"hook_event_name":"PermissionRequest","session_id":"a","tool_name":"Bash","tool_input":{"description":"Push the fix to GitHub"}}"#),
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"b","cwd":"/Users/me/Code/widgets","prompt":"add a dark mode toggle"}"#, at: now.addingTimeInterval(-41)),
        event(#"{"hook_event_name":"PreToolUse","session_id":"b","tool_name":"TodoWrite","tool_input":{"todos":[{"status":"completed"},{"status":"completed"},{"status":"completed"},{"status":"in_progress"},{"status":"pending"}]}}"#),
        event(#"{"hook_event_name":"PreToolUse","session_id":"b","agent_id":"h1","tool_name":"Read","tool_input":{}}"#),
        event(#"{"hook_event_name":"PreToolUse","session_id":"b","tool_name":"Edit","tool_input":{"file_path":"/x/SettingsView.swift"}}"#),
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"c","cwd":"/Users/me/Code/notes","prompt":"write the release notes"}"#, at: earlier),
        event(#"{"hook_event_name":"Stop","session_id":"c","last_assistant_message":"\(answer)"}"#.replacingOccurrences(of: #"\(answer)"#, with: answer), at: now.addingTimeInterval(-1)),
    ]
    render("list", height: 310, expanded: true, threeChats)
    render("list-answer", height: 450, expanded: true, threeChats, open: "c")
    render("list-private", height: 270, expanded: true, threeChats, hide: true)
    render("collapsed-finished", height: 70, expanded: false, [
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"c","cwd":"/Users/me/Code/notes","prompt":"go"}"#, at: earlier),
        event(#"{"hook_event_name":"Stop","session_id":"c"}"#, at: now.addingTimeInterval(-9)),
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"b","cwd":"/Users/me/Code/widgets","prompt":"go"}"#),
    ],
           usage: UsageReading(session: .init(percent: 64, resetsAt: now.addingTimeInterval(8000)), week: nil, exact: false))
    render("collapsed-asleep", height: 70, expanded: false, [],
           usage: UsageReading(session: .init(percent: 64, resetsAt: now.addingTimeInterval(8000)), week: nil, exact: false), asleep: true)

    // A usage limit: countdown, paused chats, auto-continue on.
    let reset = now.addingTimeInterval(83 * 60 + 12)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "h:mma"
    let resetText = f.string(from: reset).lowercased()
    let zone = TimeZone.current.identifier
    var limitEvents: [HookEvent] = []
    for (id, name, prompt) in [("p1", "acme", "migrate the billing tables"), ("p2", "widgets", "refactor the settings screen")] {
        limitEvents.append(event(#"{"hook_event_name":"UserPromptSubmit","session_id":"\#(id)","cwd":"/Users/me/Code/\#(name)","prompt":"\#(prompt)"}"#, at: now.addingTimeInterval(-600)))
        limitEvents.append(event(#"{"hook_event_name":"StopFailure","session_id":"\#(id)","error":"rate_limit","last_assistant_message":"You've hit your session limit · resets \#(resetText) (\#(zone))"}"#, at: now.addingTimeInterval(-300)))
    }
    render("limit", height: 230, expanded: true, limitEvents, autoOn: true)

    // A permission request from a terminal chat, opened with "Review…".
    render("list-review", height: 236, expanded: true, [
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"r","cwd":"/Users/me/Code/acme","prompt":"fix the flaky login test"}"#, at: earlier),
        HookEvent(data: Data(("com.apple.Terminal\t\tttys001\t\tdemo02\t\n" + #"{"hook_event_name":"PermissionRequest","session_id":"r","tool_name":"Bash","tool_input":{"command":"git commit -am \"Wait for the login form\"\ngit push origin main","description":"Push the fix to GitHub"}}"#).utf8), date: now)!,
    ], review: "demo02")

    // Collapsed: working, and counting down to a reset.
    render("collapsed-working", height: 70, expanded: false, [
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"w","cwd":"/Users/me/Code/acme","prompt":"go"}"#),
    ])
    render("collapsed-limit", height: 70, expanded: false, limitEvents)

    // Exact usage with pace (docs/designs/weekly-usage-pace.md): the session 4 h into its window at 62% (→78%),
    // the week 4 days in at 74% (→130%, runs out first).
    var paced = UsageReading(session: .init(percent: 62, resetsAt: now.addingTimeInterval(3600)),
                             week: .init(percent: 74, resetsAt: now.addingTimeInterval(3 * 86400)), exact: true)
    paced.opusWeek = .init(percent: 35, resetsAt: now.addingTimeInterval(3 * 86400))
    let working = [event(#"{"hook_event_name":"UserPromptSubmit","session_id":"w","cwd":"/Users/me/Code/acme","prompt":"go"}"#)]
    render("list-pace", height: 226, expanded: true, working, usage: paced)
    render("collapsed-week", height: 70, expanded: false, working, usage: paced, week: true)
    render("collapsed-week-calm", height: 70, expanded: false, working, usage: UsageReading(
        session: paced.session, week: .init(percent: 31, resetsAt: now.addingTimeInterval(3 * 86400)), exact: true), week: true)

    // Collapsed with the always-on usage readout beside the Guy, while two chats work.
    let usage = UsageReading(session: .init(percent: 64, resetsAt: now.addingTimeInterval(2 * 3600 + 20 * 60)), week: nil, exact: false)
    render("collapsed-usage", height: 70, expanded: false, [
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"w1","cwd":"/Users/me/Code/acme","prompt":"go"}"#),
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"w2","cwd":"/Users/me/Code/widgets","prompt":"go"}"#),
    ], usage: usage)
    // The widest case: the longest session countdown next to the widest badge.
    render("collapsed-usage-wide", height: 70, expanded: false, (1...12).map { i in
        event(#"{"hook_event_name":"UserPromptSubmit","session_id":"y\#(i)","cwd":"/Users/me/Code/acme","prompt":"go"}"#)
    }, usage: UsageReading(session: .init(percent: 88, resetsAt: now.addingTimeInterval(4 * 3600 + 59 * 60 + 50)), week: nil, exact: true))
    render("empty", height: 150, expanded: true, [])
    render("collapsed-usage-limit", height: 70, expanded: false, limitEvents,
           usage: UsageReading(session: .init(percent: 100, resetsAt: reset), week: nil, exact: true))

    // The Settings tabs (`demo settings`): real windows, for checking the layout.
    if CommandLine.arguments.contains("settings") {
        NSApplication.shared.setActivationPolicy(.accessory)
        for (tab, name) in [(SettingsView.Tab.general, "general"), (.usage, "usage"), (.status, "status")] {
            let store = Store(defaults: UserDefaults(suiteName: scratchSuite("buddy-demo-\(UUID().uuidString)"))!, sound: { _ in })
            let ui = UIState(store: store, geometry: NotchGeometry(screenFrame: NSRect(x: 0, y: 0, width: 760, height: 500), notchWidth: 186, barHeight: 32))
            let host = NSHostingView(rootView: SettingsView(store: store, ui: ui, tab: tab))
            let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 460, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "Buddy Settings"
            window.contentView = host
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            let shot = Process()  // the window alone, tab bar and title included
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", outDir.appendingPathComponent("settings-\(name).png").path]
            try! shot.run()
            shot.waitUntilExit()
            print("wrote settings-\(name).png")
            window.close()
        }
    }
}
