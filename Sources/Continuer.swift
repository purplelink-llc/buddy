import AppKit
import ApplicationServices

/// A key event as Buddy posts it. Only `ContinueSystem.live` turns it into a CGEvent, so the
/// tests see exactly what would have been posted.
struct KeyPress: Equatable {
    var key: CGKeyCode
    var down: Bool
    /// The event's complete modifier flags, set explicitly (never inherited).
    var flags: CGEventFlags = []
    var character: Character? = nil
    /// A modifier key on its own (a flagsChanged event): Command around Cmd-A, or releasing a
    /// stuck modifier.
    var modifierOnly = false
    var source: CGEventSourceStateID = .privateState

    /// The CGEvent for this key, with its flags set outright (never inherited from the source).
    func event() -> CGEvent? {
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: source), virtualKey: key, keyDown: down)
        if modifierOnly { event?.type = .flagsChanged }
        if let character {
            var units = Array(String(character).utf16)
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        }
        event?.flags = flags
        return event
    }
}

/// Everything the continue path reads from or does to the Mac: the Claude app's interface
/// through Accessibility, the frontmost app, the lock state, key posting and the clock.
/// `.live` is the real thing; the tests swap in a fake Mac.
@MainActor
struct ContinueSystem {
    var canType: () -> Bool
    var frontmostBundleID: () -> String?
    /// The app to put back in front afterwards.
    var frontmostApplication: () -> NSRunningApplication?
    /// Brings that app back in front.
    var activateApp: (NSRunningApplication) -> Void
    var screenLocked: () -> Bool
    var secondsSinceTypingOrClicking: () -> Double
    /// The modifiers a key state holds down right now.
    var modifierFlags: (CGEventSourceStateID) -> CGEventFlags
    /// Opens the chat through the claude:// link and says how that ended (the jump path's own outcome).
    var openChat: (_ sessionID: String) async -> Jump.Outcome
    var raiseWindow: () -> Void
    var sendToTab: (_ bundleID: String, _ tty: String) -> Void
    /// The message box of the chat with this title (see `ClaudeUI.prompt(inChatTitled:)`).
    var prompt: (_ chatTitle: String) -> AXUIElement?
    /// The Claude app's AXFocusedUIElement.
    var focusedElement: () -> AXUIElement?
    var value: (AXUIElement) -> String
    var focus: (AXUIElement) -> Void
    var sendButton: (_ near: AXUIElement) -> AXUIElement?
    var button: (_ labelled: String) -> AXUIElement?
    var press: (AXUIElement) -> Void
    var post: (KeyPress) -> Void
    var now: () -> Date
    var sleep: (Duration) async -> Void

    static let live = ContinueSystem(
        canType: { AXIsProcessTrusted() },
        frontmostBundleID: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        frontmostApplication: { NSWorkspace.shared.frontmostApplication },
        activateApp: { $0.activate() },
        screenLocked: {
            guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
            return (info["CGSSessionScreenIsLocked"] as? Bool) == true || (info["kCGSSessionOnConsoleKey"] as? Bool) == false
        },
        secondsSinceTypingOrClicking: {
            [CGEventType.keyDown, .leftMouseDown, .rightMouseDown]
                .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
                .min() ?? 0
        },
        modifierFlags: { CGEventSource.flagsState($0) },
        openChat: { sessionID in
            await withCheckedContinuation { continuation in
                Jump.desktopChat(sessionID: sessionID).perform { continuation.resume(returning: $0) }
            }
        },
        raiseWindow: { ClaudeUI.raiseWindow() },
        sendToTab: { Continuer.sendToTab(bundleID: $0, tty: $1) },
        prompt: { ClaudeUI.prompt(inChatTitled: $0) },
        focusedElement: { ClaudeUI.focusedElement() },
        value: { ClaudeUI.value(of: $0) },
        focus: { ClaudeUI.focus($0) },
        sendButton: { ClaudeUI.sendButton(near: $0) },
        button: { ClaudeUI.button(labelled: $0) },
        press: { ClaudeUI.press($0) },
        post: { $0.event()?.post(tap: .cghidEventTap) },
        now: { Date() },
        sleep: { try? await Task.sleep(for: $0) }
    )
}

/// The warning shown in the open list when a feature that types into Claude cannot, because
/// the Accessibility permission is missing (an ad hoc rebuild loses it). Pure: the trust
/// answer is passed in, so tests never call the real permission API.
struct AccessibilityNotice: Equatable {
    let title: String
    let detail: String
    let button: String
    /// Where "Open Privacy Settings" goes.
    static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    /// `autoOn`: Auto is on. `continueNow`: Continue now is on offer (chats still paused after
    /// the reset). Nil when neither needs to type, or when typing is allowed.
    static func needed(autoOn: Bool, continueNow: Bool, trusted: Bool) -> AccessibilityNotice? {
        guard (autoOn || continueNow), !trusted else { return nil }
        let feature = autoOn && continueNow ? "Auto-continue and Continue now" : autoOn ? "Auto-continue" : "Continue now"
        return AccessibilityNotice(title: "Buddy can't type: Accessibility is off",
                                   detail: "\(feature) needs it to type continue",
                                   button: "Open Privacy Settings")
    }
}

/// Buddy's backup for Claude Code's own auto-continue: types "continue" into chats that
/// are still paused after a usage limit resets.
///
/// - Terminal and iTerm2 tabs get the text sent straight to the tab (no keyboard takeover).
/// - Claude app chats are opened with their deep link and typed into, which needs the
///   Accessibility permission. Buddy never types while the screen is locked (it would land
///   in the password field) or while you are typing, and puts you back where you were.
@MainActor
final class Continuer {
    static let message = "continue"
    /// Seconds without typing or clicking before the automatic run borrows the keyboard.
    static let quietSeconds: Double = 3

    private var running = false
    private let store: Store
    /// When the Mac was last unlocked: the Claude app needs a moment to redraw its chat
    /// before the Prompt box can be found (it failed straight after unlocking on 2026-10-22).
    static var unlockedAt: Date?
    static let settleAfterUnlock: TimeInterval = 5
    static var system = ContinueSystem.live
    /// The last Continue outcome as a category word and a time, in memory only (never a title or path).
    static var lastOutcome: (word: String, at: Date)?
    static func record(_ outcome: String) {
        lastOutcome = (StatusSummary.continueWord(for: outcome), system.now())
    }

    init(store: Store) {
        self.store = store
    }

    static var canType: Bool { system.canType() }

    /// Shows macOS's Accessibility prompt (once) if Buddy is not allowed to type yet.
    static func askToType() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// `manual`: you pressed Continue now, so start at once. Otherwise (the timer after a
    /// reset) wait until you have stopped typing and clicking for a moment.
    /// Chats a dropped connection stopped: press the chat's Try again button when it has
    /// one, otherwise type "continue". Waits like the automatic run (never mid-typing).
    func retry(_ sessions: [Session]) {
        run(sessions, manual: false, tryAgainFirst: true)
    }

    func run(_ sessions: [Session], manual: Bool, tryAgainFirst: Bool = false) {
        guard !running else {
            // Busy with another run: these tries never happened, so Auto retries them later.
            if !manual { sessions.forEach { store.continueSkipped($0.id) } }
            return
        }
        running = true
        Task {
            defer { running = false }
            await continueAll(sessions, manual: manual, tryAgainFirst: tryAgainFirst)
        }
    }

    /// The Mac was just unlocked: once the Claude app has had a few seconds to redraw, retry
    /// the chats Auto could not reach while it was locked.
    func screenDidUnlock() async {
        Self.unlockedAt = Self.system.now()
        await Self.system.sleep(.seconds(Self.settleAfterUnlock + 1))
        store.screenUnlocked()
    }

    func continueAll(_ sessions: [Session], manual: Bool, tryAgainFirst: Bool = false) async {
        Log.note("continuing \(sessions.count) paused chats (\(manual ? "Continue now" : "automatic"))")
        let previous = Self.system.frontmostApplication()
        var borrowedFocus = false
        var sent = 0
        var skipReason: String?  // why the last chat of a Continue now run was skipped
        for (index, session) in sessions.enumerated() {
            // Claude Code's own auto-continue may have resumed it in the meantime.
            guard let current = store.sessions[session.id], current.mood == .paused else { continue }
            store.continueStatus = "Continuing \(index + 1) of \(sessions.count)…"
            switch Jump.target(host: current.host, cwd: current.cwd) {
            case .terminalTab(let bundleID, let tty):
                Self.system.sendToTab(bundleID, tty)
                Self.record("sent")
                sent += 1
            case .desktopChat(let sessionID):
                guard Self.canType else {
                    Log.note("no Accessibility permission, not typing into the Claude app")
                    store.continueStatus = "Allow Buddy in Accessibility to continue chats"
                    Self.record("skipped")
                    return
                }
                guard await waitUntilSafeToType(manual: manual) else {
                    // Locked (or you kept typing): no keystrokes now. Unlocking retries it.
                    Log.note("continue \(current.name): skipped: \(Self.screenLocked ? "screen locked" : "you were typing")")
                    if !manual { store.continueSkipped(session.id) }
                    Self.record("skipped")
                    skipReason = Self.skipMessage(for: Self.screenLocked ? "skipped: screen locked" : "skipped: you were typing")
                    continue
                }
                guard store.sessions[session.id]?.mood == .paused else { continue }
                store.continueStatus = "Continuing \(index + 1) of \(sessions.count)…"
                let opened = await Self.system.openChat(sessionID)
                borrowedFocus = true
                if opened != .opened {
                    // The link failed: whatever chat is in front is not this one, so type nothing.
                    store.showJumpNotice(opened.message)
                    Log.note("continue \(current.name): skipped: couldn't open that chat (\(opened))")
                    if !manual { store.continueSkipped(session.id) }
                    Self.record("skipped")
                    skipReason = Self.skipMessage(for: "skipped: couldn't open that chat")
                    continue
                }
                let outcome = await continueOpenChat(sessionID: sessionID, storeID: session.id, title: current.title,
                                                     tryAgainFirst: tryAgainFirst)
                Self.record(outcome)
                if outcome.hasPrefix("sent") { sent += 1 }
                if outcome.hasPrefix("skipped"), !manual { store.continueSkipped(session.id) }
                if outcome.hasPrefix("skipped") { skipReason = Self.skipMessage(for: outcome) }
                Log.note("continue \(current.name): \(outcome)")
            default:
                continue
            }
        }
        if borrowedFocus, let previous, previous.bundleIdentifier != Jump.claudeApp {
            Self.system.activateApp(previous)
        }
        Log.note("continued \(sent) of \(sessions.count) paused chats")
        // A Continue now run that sent nothing says why (an automatic run stays quiet).
        let summary = manual && sent == 0 ? (skipReason ?? "Continued 0 of \(sessions.count)")
                                          : "Continued \(sent) of \(sessions.count)"
        store.continueStatus = summary
        await Self.system.sleep(.seconds(8))
        if store.continueStatus == summary { store.continueStatus = nil }
    }

    /// Longest skip message that fits the status line's two lines in the narrowest notch.
    static let skipMessageMaxLength = 60

    /// A plain short reason for a skipped Continue outcome, or nil when it was not skipped.
    static func skipMessage(for outcome: String) -> String? {
        guard outcome.hasPrefix("skipped") else { return nil }
        let reason: String
        switch outcome {
        case "skipped: the Claude app is not in front": reason = "the Claude app was not in front"
        case "skipped: couldn't open that chat": reason = "couldn't open that chat"
        case "skipped: screen locked": reason = "the screen was locked"
        case "skipped: you were typing": reason = "you were typing"
        case "skipped: no Prompt box appeared": reason = "the chat's message box did not appear"
        case "skipped: the chat's message box has unsent text": reason = "the chat's message box has unsent text"
        case "skipped: sending was not confirmed": reason = "sending was not confirmed"
        default: reason = "couldn't type into the chat's message box"
        }
        return "Couldn't continue: \(reason)"
    }

    /// Types into the chat the deep link just opened, with the Claude app in front. Keys go
    /// to whatever the app has focused, so Buddy types only after the app reports this chat's
    /// own message box as focused (on 2026-10-25 keys sent while it was in the background went
    /// to another chat's box in a split view, or to the attach control, opening the Open
    /// panel). A send counts only when the chat itself reports the new message.
    func continueOpenChat(sessionID: String, storeID: String, title: String,
                          tryAgainFirst: Bool = false) async -> String {
        let system = Self.system
        await system.sleep(.milliseconds(1200))  // let the app switch chats
        if tryAgainFirst {
            for _ in 0..<12 {  // the error card may take a moment to appear
                if let button = system.button("Try again") {
                    system.press(button)
                    return "sent (pressed Try again)"
                }
                await system.sleep(.milliseconds(250))
            }
        }
        var prompt: AXUIElement?
        for attempt in 0..<60 {  // an old chat may take a few seconds to be ready
            guard system.frontmostBundleID() == Jump.claudeApp else {
                return "skipped: the Claude app is not in front"
            }
            if attempt == 24 {
                // Still nothing after about six seconds: open the chat again and bring its
                // window forward (after waking or unlocking, the first open can get lost).
                let reopened = await system.openChat(sessionID)
                if reopened != .opened {
                    // The link failed this time: whatever chat is in front is not this one,
                    // so stop looking for a box and type nothing.
                    store.showJumpNotice(reopened.message)
                    return "skipped: couldn't open that chat"
                }
                system.raiseWindow()
                await system.sleep(.milliseconds(1200))
            }
            // This chat's box (the one in the pane showing its title), the same element twice
            // in a row, so a box from the chat that was open before the switch is never used.
            if let found = system.prompt(title) {
                await system.sleep(.milliseconds(300))
                if let again = system.prompt(title), CFEqual(found, again) { prompt = again; break }
                continue
            }
            await system.sleep(.milliseconds(250))
        }
        guard let prompt else { return "skipped: no Prompt box appeared" }
        guard !Self.screenLocked else { return "skipped: screen locked" }
        guard await Self.putCursor(in: prompt) else { return "skipped: could not put the cursor in the chat's message box" }
        Self.releaseStuckModifiers()
        if let refusal = await Self.makeRoom(in: prompt) { return refusal }
        // One letter first: if it doesn't show up in the box, stop before any other key could
        // act as a shortcut somewhere else.
        await Self.typeText(String(Self.message.prefix(1)))
        await system.sleep(.milliseconds(250))
        guard Self.isFocused(prompt), system.value(prompt).hasPrefix(String(Self.message.prefix(1))) else {
            return "skipped: keys did not reach the chat's message box"
        }
        await Self.typeText(String(Self.message.dropFirst()))
        await system.sleep(.milliseconds(400))  // let the box register the text
        // Exactly "continue": if you typed into the box meanwhile, Return would send your text.
        guard Self.isFocused(prompt), Self.holdsOnlyMessage(prompt) else {
            return "skipped: the text did not land in the chat's message box"
        }
        Self.pressReturn()
        if await sendConfirmed(storeID) { return "sent" }
        if Self.holdsOnlyMessage(prompt), let send = system.sendButton(prompt) {
            system.press(send)
            if await sendConfirmed(storeID) { return "sent with the Send button" }
        }
        // The text left the box but the chat never reported it (its hook may be off): count it
        // as a try, so Auto doesn't keep typing "continue" into a chat that already got one.
        if !system.value(prompt).contains(Self.message) { return "sent (not confirmed)" }
        return "skipped: sending was not confirmed"
    }

    private static func holdsOnlyMessage(_ prompt: AXUIElement) -> Bool {
        system.value(prompt).trimmingCharacters(in: .whitespacesAndNewlines) == message
    }

    /// The chat reports a new message through its hook (Buddy then no longer has it as
    /// paused). Waits up to eight seconds.
    private func sendConfirmed(_ storeID: String) async -> Bool {
        for _ in 0..<32 {
            await Self.system.sleep(.milliseconds(250))
            if store.sessions[storeID]?.mood != .paused { return true }
        }
        return false
    }

    /// True when the Claude app reports `el` as its focused element.
    private static func isFocused(_ el: AXUIElement) -> Bool {
        guard let focused = system.focusedElement() else { return false }
        return CFEqual(focused, el)
    }

    /// Focuses the box and waits until the app itself reports it as focused.
    private static func putCursor(in prompt: AXUIElement) async -> Bool {
        for _ in 0..<12 {
            system.focus(prompt)
            await system.sleep(.milliseconds(150))
            if isFocused(prompt) { return true }
        }
        return false
    }

    /// True once it is safe to type: the screen is unlocked (and has been for a few seconds)
    /// and, for the automatic run, you have paused typing and clicking (mouse movement does
    /// not count). A locked screen returns false at once instead of holding the run open for
    /// hours; unlocking the Mac retries it. Waits at most ten minutes for a typing pause.
    func waitUntilSafeToType(manual: Bool) async -> Bool {
        let system = Self.system
        let deadline = system.now().addingTimeInterval(10 * 60)
        while system.now() < deadline {
            if Self.screenLocked {
                store.continueStatus = "Waiting for you to unlock the Mac…"
                return false
            }
            if let unlocked = Self.unlockedAt, system.now().timeIntervalSince(unlocked) < Self.settleAfterUnlock {
                await system.sleep(.seconds(1))
                continue
            }
            if manual || system.secondsSinceTypingOrClicking() >= Self.quietSeconds { return true }
            store.continueStatus = "Waiting for you to stop typing…"
            await system.sleep(.seconds(1))
        }
        return false
    }

    static var screenLocked: Bool { system.screenLocked() }

    /// ANSI key codes for the letters Buddy types, so apps that read the key (not just the
    /// character) see the right one.
    private static let keyCodes: [Character: CGKeyCode] = [
        "c": 8, "o": 31, "n": 45, "t": 17, "i": 34, "u": 32, "e": 14,
    ]

    /// Every key Buddy posts goes through here. Each carries exactly the modifiers given (none,
    /// for typing), from a private event source. A key event made from the shared system source
    /// inherits whatever modifiers that state holds, and on 2026-10-25 it held a stuck Command:
    /// "continue" became Cmd-C, Cmd-O, Cmd-N... and Cmd-U opened the Open panel.
    /// The last check before a key leaves Buddy: no key goes down while the Mac is locked (it
    /// would land in the password field) or while another app is in front. Key-ups always go
    /// through, so a key that went down is never left held.
    private static func post(_ press: KeyPress) {
        if press.down {
            guard !screenLocked else { Log.note("not posting a key: screen locked"); return }
            guard system.frontmostBundleID() == Jump.claudeApp else {
                Log.note("not posting a key: the Claude app is not in front")
                return
            }
        }
        system.post(press)
    }

    /// Releases modifiers the system's synthetic key state holds down while the physical
    /// keyboard doesn't (left there by some app's posted shortcut), so they can't leak into
    /// anything typed later. Physical keys you are holding are left alone.
    static func releaseStuckModifiers() {
        let synthetic = system.modifierFlags(.hidSystemState)
        let physical = system.modifierFlags(.combinedSessionState)
        for (flag, key) in [(CGEventFlags.maskCommand, CGKeyCode(55)), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)]
            where synthetic.contains(flag) && !physical.contains(flag) {
            post(KeyPress(key: key, down: false, modifierOnly: true, source: .hidSystemState))
            Log.note("released a stuck modifier key (\(key)) before typing")
        }
    }

    private static func typeText(_ text: String) async {
        for character in text {
            for down in [true, false] { post(KeyPress(key: keyCodes[character] ?? 0, down: down, character: character)) }
            await system.sleep(.milliseconds(25))
        }
    }

    /// Before typing: an empty box is fine; a leftover "continue" from an earlier try is
    /// cleared; anything else is your unsent text, which Buddy neither sends nor deletes, so
    /// it leaves the chat alone (a skipped try, retried later). Returns that refusal, or nil.
    /// Only called once the box is confirmed focused, so the clear can't reach anything else.
    private static func makeRoom(in prompt: AXUIElement) async -> String? {
        let draft = system.value(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return nil }
        guard draft.lowercased() == message else { return "skipped: the chat's message box has unsent text" }
        guard isFocused(prompt) else { return "skipped: could not put the cursor in the chat's message box" }
        // Cmd-A with Command pressed and released around it (so it can't stay stuck), then Delete.
        post(KeyPress(key: 55, down: true, flags: .maskCommand, modifierOnly: true))
        for down in [true, false] { post(KeyPress(key: 0, down: down, flags: .maskCommand)) }
        post(KeyPress(key: 55, down: false, modifierOnly: true))
        for down in [true, false] { post(KeyPress(key: 51, down: down)) }
        await system.sleep(.milliseconds(300))
        return system.value(prompt).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil : "skipped: could not clear an earlier \"continue\""
    }

    private static func pressReturn() {
        for down in [true, false] { post(KeyPress(key: 36, down: down)) }
    }

    /// Sends "continue" + Return to the Terminal or iTerm2 tab on `tty` (validated by Jump).
    static func sendToTab(bundleID: String, tty: String) {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first != nil else { return }
        let device = "/dev/\(tty)"
        let source: String
        if bundleID == Jump.terminal {
            source = """
            tell application id "com.apple.Terminal"
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of t is "\(device)" then
                            do script "\(message)" in t
                            return true
                        end if
                    end repeat
                end repeat
            end tell
            return false
            """
        } else {
            source = """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "\(device)" then
                                tell s to write text "\(message)"
                                return true
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            return false
            """
        }
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { Log.note("could not send continue to the terminal tab: \(error)") }
    }
}


/// Reads the Claude app's interface through the Accessibility API: its message box (an
/// AXTextArea labelled "Prompt"), its Send button, and the Try again button of a chat whose
/// connection dropped. The only value read is the Prompt box's, to see whether "continue"
/// was sent.
@MainActor
enum ClaudeUI {
    static func prompt() -> AXUIElement? {
        if let app = app(), let focused = element(app, kAXFocusedUIElementAttribute), isPrompt(focused) {
            return focused
        }
        return search { isPrompt($0) }
    }

    /// The message box of the chat titled `title`: found from the chat's own title button,
    /// climbing to the nearest pane that holds a box, so a chat open beside it (split view)
    /// is never used. With no title, only a window with exactly one box qualifies.
    static func prompt(inChatTitled title: String) -> AXUIElement? {
        let suffix = ", rename session"
        guard !title.isEmpty else {
            let boxes = all(isPrompt)
            return boxes.count == 1 ? boxes.first : nil
        }
        guard let titleButton = search({ el in
            string(el, kAXRoleAttribute) == kAXButtonRole as String && string(el, kAXDescriptionAttribute) == title + suffix
        }) else { return nil }
        var node: AXUIElement? = titleButton
        for _ in 0..<20 {
            guard let current = node else { break }
            if let box = first(in: current, isPrompt) { return box }
            node = element(current, kAXParentAttribute)
        }
        return nil
    }

    /// The Claude app's focused element (its AXFocusedUIElement).
    static func focusedElement() -> AXUIElement? {
        guard let app = app() else { return nil }
        return element(app, kAXFocusedUIElementAttribute)
    }

    /// The "Send" button in the same pane as the box (exactly "Send": not "Send feedback").
    static func sendButton(near prompt: AXUIElement) -> AXUIElement? {
        var node: AXUIElement? = prompt
        for _ in 0..<8 {
            guard let current = node else { break }
            if let send = first(in: current, { el in
                string(el, kAXRoleAttribute) == kAXButtonRole as String
                    && (string(el, kAXDescriptionAttribute) == "Send" || string(el, kAXTitleAttribute) == "Send")
            }) { return send }
            node = element(current, kAXParentAttribute)
        }
        return nil
    }

    /// Breadth-first under `root`, bounded.
    private static func first(in root: AXUIElement, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        var queue = [root]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let el = queue.removeFirst()
            visited += 1
            if match(el) { return el }
            queue += attribute(el, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return nil
    }

    /// Every match in the app's windows, bounded.
    private static func all(_ match: (AXUIElement) -> Bool) -> [AXUIElement] {
        guard let app = app() else { return [] }
        var queue = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        var found: [AXUIElement] = []
        var visited = 0
        while !queue.isEmpty, visited < 8000 {
            let el = queue.removeFirst()
            visited += 1
            if match(el) { found.append(el) }
            queue += attribute(el, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return found
    }

    /// Brings the Claude app's main window forward.
    static func raiseWindow() {
        guard let app = app(), let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement],
              let window = windows.first else { return }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        NSRunningApplication.runningApplications(withBundleIdentifier: Jump.claudeApp).first?.activate()
    }

    /// The first button whose title or description contains `text` (case-insensitive).
    static func button(labelled text: String) -> AXUIElement? {
        search { el in
            guard string(el, kAXRoleAttribute) == kAXButtonRole as String else { return false }
            let label = string(el, kAXDescriptionAttribute) + " " + string(el, kAXTitleAttribute)
            return label.range(of: text, options: .caseInsensitive) != nil
        }
    }

    static func value(of el: AXUIElement) -> String { string(el, kAXValueAttribute) }

    static func focus(_ el: AXUIElement) {
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    static func press(_ el: AXUIElement) {
        AXUIElementPerformAction(el, kAXPressAction as CFString)
    }

    private static func isPrompt(_ el: AXUIElement) -> Bool {
        string(el, kAXRoleAttribute) == kAXTextAreaRole as String && string(el, kAXDescriptionAttribute) == "Prompt"
    }

    private static func app() -> AXUIElement? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: Jump.claudeApp).first?
            .processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // The Claude app is Electron: its chat (Prompt box, buttons) is in the tree only once an
        // assistive client asks for it, and a relaunch or update forgets that. Ask every time;
        // it is one cheap call, and the tree fills in within a second.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return app
    }

    /// Breadth-first through the front window, bounded (the app's tree is a few hundred nodes).
    /// Just after unlocking there can be no focused window yet; with a single window, that one
    /// is the chat.
    private static func search(_ match: (AXUIElement) -> Bool) -> AXUIElement? {
        guard let app = app() else { return nil }
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        guard let window = element(app, kAXFocusedWindowAttribute) ?? (windows.count == 1 ? windows.first : nil) else { return nil }
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 5000 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            if match(el) { return el }
            guard depth < 50, let children = attribute(el, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            queue += children.map { ($0, depth + 1) }
        }
        return nil
    }

    private static func attribute(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(el, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ el: AXUIElement, _ name: String) -> String {
        attribute(el, name) as? String ?? ""
    }
}
