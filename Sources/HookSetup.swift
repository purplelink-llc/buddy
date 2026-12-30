import Foundation

/// Connects Buddy to Claude Code from inside the app: copies the bundled buddy-hook to
/// ~/.claude/hooks and adds one entry per event to ~/.claude/settings.json. Other hooks are
/// left alone, a timestamped backup is written before any change, and nothing is written
/// when nothing would change. A change made to settings.json while Buddy is saving is read again and kept,
/// as far as write() can tell. scripts/hooks.py does the same for development builds, but refuses instead.
struct HookSetup {
    static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                         "PermissionRequest", "Notification", "Stop", "StopFailure", "SessionEnd"]

    let claudeDir: URL
    /// The hook binary inside the app bundle.
    let bundledHook: URL?
    /// For tests: runs in each round of a save, right before settings.json is checked again. Nil in the app.
    var beforeReplace: ((_ round: Int) -> Void)?

    init(claudeDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true),
         bundledHook: URL? = Bundle.main.url(forAuxiliaryExecutable: "buddy-hook")) {
        self.claudeDir = claudeDir
        self.bundledHook = bundledHook
    }

    var settingsURL: URL { claudeDir.appendingPathComponent("settings.json") }
    var hookURL: URL { claudeDir.appendingPathComponent("hooks/buddy-hook") }

    var isConnected: Bool {
        guard let settings = try? readSettings() else { return false }
        return Self.hasBuddy(settings)
    }

    func connect() throws {
        guard let bundledHook else { throw SetupError.missingHook }
        // A repair keeps your choice; a first connection includes answering (Settings turns it off).
        // Permission requests are only ever turned on by you.
        func connected(_ settings: [String: Any]) throws -> [String: Any] {
            try Self.merged(settings, answers: Self.hasBuddy(settings) ? Self.hasAnswers(settings) : true, approvals: Self.hasApprovals(settings))
        }
        // A trial run first, so settings Buddy has to refuse leave the hook file alone too.
        _ = try connected(readSettings())
        try installHook(from: bundledHook)
        try write(connected)
    }

    /// Whether Claude's questions can be answered from Buddy: one more entry, which waits for your answer.
    var answers: Bool { ((try? readSettings()).map(Self.hasAnswers)) ?? false }

    func setAnswers(_ on: Bool) throws {
        try write { settings in
            guard Self.hasBuddy(settings) else { return settings }
            return try Self.merged(settings, answers: on, approvals: Self.hasApprovals(settings))
        }
    }

    /// Whether permission requests from terminal chats can be answered from Buddy: another entry that waits.
    var approvals: Bool { ((try? readSettings()).map(Self.hasApprovals)) ?? false }

    func setApprovals(_ on: Bool) throws {
        try write { settings in
            guard Self.hasBuddy(settings) else { return settings }
            return try Self.merged(settings, answers: Self.hasAnswers(settings), approvals: on)
        }
    }

    func disconnect() throws {
        try write(Self.unmerged)
        try? FileManager.default.removeItem(at: hookURL)
    }

    /// What is wrong, if anything, between Buddy, ~/.claude/settings.json and the installed hook.
    enum Health: Equatable {
        case healthy
        /// Neither the settings entry nor the hook file: Buddy was never connected (or was disconnected).
        case notInstalled
        /// The hook file is there but settings.json no longer points at it.
        case entryMissing
        /// settings.json points at the hook but the file is gone.
        case binaryMissing
        /// The installed hook differs from the copy bundled in this version of Buddy.
        case binaryStale

        /// A state that was fine once and needs repair (as opposed to a first run).
        var needsRepair: Bool { self != .healthy && self != .notInstalled }
    }

    /// Pure and cheap: reads settings.json and compares two small files. Takes the folders it
    /// looks at, so tests can point it at a scratch home.
    static func health(claudeDir: URL, bundledHook: URL?) -> Health {
        let setup = HookSetup(claudeDir: claudeDir, bundledHook: bundledHook)
        let fm = FileManager.default
        let entry = setup.isConnected
        let binary = fm.fileExists(atPath: setup.hookURL.path)
        switch (entry, binary) {
        case (false, false): return .notInstalled
        case (false, true): return .entryMissing
        case (true, false): return .binaryMissing
        case (true, true):
            if let bundledHook, fm.fileExists(atPath: bundledHook.path),
               !fm.contentsEqual(atPath: bundledHook.path, andPath: setup.hookURL.path) { return .binaryStale }
            return .healthy
        }
    }

    /// What to do about the hook health at launch.
    enum LaunchAction: Equatable { case nothing, silentRefresh, showBanner }

    /// Pure. A stale hook binary right after an app update (or on the first launch with no
    /// recorded version) is refreshed silently, as before hook health existed. A stale hook
    /// with the version unchanged was changed by something else, so it gets the banner.
    /// A missing settings entry or missing binary always gets the banner: Buddy never
    /// silently re-adds an entry the user removed.
    static func launchAction(lastSeenVersion: String?, currentVersion: String, health: Health) -> LaunchAction {
        switch health {
        case .healthy, .notInstalled: return .nothing
        case .entryMissing, .binaryMissing: return .showBanner
        case .binaryStale: return lastSeenVersion != currentVersion ? .silentRefresh : .showBanner
        }
    }

    var health: Health { Self.health(claudeDir: claudeDir, bundledHook: bundledHook) }

    /// Changes whenever settings.json, the installed hook or the bundled hook changes, so a
    /// periodic check can skip the real work while nothing moved.
    var changeSignature: String {
        [settingsURL, hookURL, bundledHook].compactMap { $0 }.map { url -> String in
            // Resolved: an edit to the file a link points to leaves the link itself as it was.
            let a = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
            let t = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            return "\(url.lastPathComponent):\(t):\((a?[.size] as? Int) ?? -1)"
        }.joined(separator: "|")
    }

    /// changedMeanwhile: settings.json kept changing while Buddy was saving, so Buddy left it alone.
    /// notConnected: a switch was turned on with none of Buddy's hooks there to add it to.
    /// hookNotCopied: the hook file could not be put in ~/.claude/hooks, which happens before settings.json is touched.
    enum SetupError: Error { case missingHook, unreadableSettings, changedMeanwhile, notConnected, hookNotCopied(Error) }

    /// Why a change failed and what to do, as shown beside the control. Every path that throws does so before
    /// settings.json is replaced, so "Buddy did not change" it always holds; the hook file may have been copied.
    static func failureWords(_ error: Error) -> String {
        let file = "~/.claude/settings.json"
        func sentence(_ error: Error) -> String {
            let text = error.localizedDescription
            return text.hasSuffix(".") ? text : text + "."
        }
        switch error {
        case SetupError.hookNotCopied(let cause):
            return "\(sentence(cause)) Buddy could not copy its hook into ~/.claude/hooks, and did not change \(file). Check that you can read and write that folder, then try again."
        case SetupError.missingHook:
            return "This copy of Buddy is missing its hook program. Buddy did not change \(file). Download Buddy again and replace this app."
        case SetupError.unreadableSettings:
            return "\(file) is not laid out as Buddy expects: the file and \"hooks\" must be objects, and each event under \"hooks\" a list. Buddy did not change it. Fix it, then try again."
        case SetupError.changedMeanwhile:
            return "\(file) kept changing while Buddy was saving, so Buddy did not change it. Try again in a moment."
        case SetupError.notConnected:
            return "Buddy's hook is not in \(file), so this could not be turned on. Press Connect on the Status tab."
        case let error as CocoaError where error.code == .propertyListReadCorrupt:
            return "\(file) is not valid JSON. Buddy did not change it. Fix it, then try again."
        default:
            return "\(sentence(error)) Buddy did not change \(file). Check that you can read and write it and its folder (if it is a link, that its file exists), then try again."
        }
    }

    /// False when something is at settings.json that cannot be read or parsed.
    var settingsReadable: Bool { (try? readSettings()) != nil }

    /// Throws what stands in the way of adding Buddy's entries, without writing anything.
    func check() throws { _ = try Self.merged(readSettings()) }

    // MARK: - Settings JSON (pure, tested)

    static func command(for event: String) -> String { "\"$HOME/.claude/hooks/buddy-hook\" \(event)" }

    /// Any command naming buddy-hook, so entries from older releases (buddy-hook.sh) and development builds count.
    static func isBuddyHook(_ hook: Any) -> Bool {
        ((hook as? [String: Any])?["command"] as? String)?.contains("buddy-hook") == true
    }

    /// Whether a group holds a hook of Buddy's, alone or beside others. Elements are checked one by one, so
    /// something unexpected next to Buddy's hook does not hide it.
    static func isBuddy(_ group: Any) -> Bool {
        ((group as? [String: Any])?["hooks"] as? [Any])?.contains(where: isBuddyHook) == true
    }

    static func hasBuddy(_ settings: [String: Any]) -> Bool {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return hooks.values.contains { ($0 as? [Any])?.contains(where: isBuddy) == true }
    }

    static func hasAnswers(_ settings: [String: Any]) -> Bool { hasPermissionEntry(settings, matcher: "AskUserQuestion") }

    private static func hasPermissionEntry(_ settings: [String: Any], matcher: String) -> Bool {
        let groups = (settings["hooks"] as? [String: Any])?["PermissionRequest"] as? [Any] ?? []
        return groups.contains { isBuddy($0) && ($0 as? [String: Any])?["matcher"] as? String == matcher }
    }

    /// Every tool but the two that are not about permission.
    static let approvalMatcher = "^(?!(AskUserQuestion|ExitPlanMode)$).*"

    static func hasApprovals(_ settings: [String: Any]) -> Bool { hasPermissionEntry(settings, matcher: approvalMatcher) }

    /// The group without Buddy's hooks: unchanged when it had none, nil when they were all it held.
    private static func withoutBuddy(_ group: Any) -> Any? {
        guard isBuddy(group), var object = group as? [String: Any], let list = object["hooks"] as? [Any] else { return group }
        let kept = list.filter { !isBuddyHook($0) }
        guard !kept.isEmpty else { return nil }
        object["hooks"] = kept
        return object
    }

    /// Takes out Buddy's hooks and nothing else. A group, an event or `hooks` itself goes only when that is
    /// what emptied it; anything of an unexpected shape stays as it was.
    static func unmerged(_ settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        var found = false
        for (event, value) in hooks {
            guard let groups = value as? [Any], groups.contains(where: isBuddy) else { continue }
            let kept = groups.compactMap(withoutBuddy)
            hooks[event] = kept.isEmpty ? nil : kept
            found = true
        }
        guard found else { return settings }
        var settings = settings
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return settings
    }

    /// How long a question waits for Buddy, in seconds. The chat can answer it all along, and after.
    static let answerTimeout = 6 * 3600

    /// Throws rather than replace a `hooks` or event value it would have to add to but cannot read.
    static func merged(_ settings: [String: Any], answers: Bool = false, approvals: Bool = false) throws -> [String: Any] {
        var settings = unmerged(settings)
        guard var hooks = (settings["hooks"] ?? [String: Any]()) as? [String: Any] else { throw SetupError.unreadableSettings }
        func add(_ entry: [String: Any], to event: String) throws {
            guard let groups = (hooks[event] ?? [Any]()) as? [Any] else { throw SetupError.unreadableSettings }
            hooks[event] = groups + [entry]
        }
        for event in events {
            try add(["hooks": [["type": "command", "command": command(for: event), "timeout": 5]]], to: event)
        }
        for (on, matcher, name) in [(answers, "AskUserQuestion", "Answer"), (approvals, approvalMatcher, "Approve")] where on {
            try add(["matcher": matcher,
                     "hooks": [["type": "command", "command": command(for: name), "timeout": answerTimeout]]], to: "PermissionRequest")
        }
        settings["hooks"] = hooks
        return settings
    }

    // MARK: - Files

    private func readSettings() throws -> [String: Any] { try Self.parsed(settingsData()) }

    /// settings.json's bytes, nil only when nothing at all is at the path. Anything there that cannot be read throws,
    /// a link that leads nowhere included (dotfiles that are not mounted, say): it must not pass for no settings.
    private func settingsData() throws -> Data? {
        var info = stat()
        if lstat(settingsURL.path, &info) != 0, errno == ENOENT { return nil }
        return try Data(contentsOf: settingsURL)
    }

    private static func parsed(_ data: Data?) throws -> [String: Any] {
        guard let data else { return [:] }  // no settings yet
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SetupError.unreadableSettings
        }
        return object
    }

    /// How many times a save starts over before it gives up on a settings.json that keeps changing.
    static let saveRounds = 3

    /// Saves what `transform` makes of settings.json as it is now. Everything decided from the file belongs inside
    /// `transform`, because it runs again on the newer file if settings.json changes before the save.
    private func write(_ transform: ([String: Any]) throws -> [String: Any]) throws {
        for round in 1...Self.saveRounds where try save(transform, round: round) { return }
        throw SetupError.changedMeanwhile
    }

    /// One try. False, with nothing left behind, when settings.json changed while it was being prepared.
    private func save(_ transform: ([String: Any]) throws -> [String: Any], round: Int) throws -> Bool {
        let fm = FileManager.default
        let old = try settingsData()
        let current = try Self.parsed(old)
        let settings = try transform(current)
        guard !NSDictionary(dictionary: current).isEqual(to: settings) else { return true }
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        // A link stays a link: the new file is made beside what it points to and renamed over that.
        let target = try old == nil ? settingsURL.path : resolvedSettingsPath()
        var original: stat?
        // What this try has made, removed again unless the new file takes its place.
        var made: [String] = []
        defer { for path in made { unlink(path) } }
        if let old {
            var info = stat()
            guard stat(target, &info) == 0 else { throw Self.posixError() }
            original = info

            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            var backup = claudeDir.appendingPathComponent("settings.json.bak-buddy-\(stamp)")
            var n = 2
            while fm.fileExists(atPath: backup.path) {  // two changes in the same second
                backup = claudeDir.appendingPathComponent("settings.json.bak-buddy-\(stamp)-\(n)")
                n += 1
            }
            try Self.create(backup, old, like: original)
            made.append(backup.path)
        }
        let data = try JSONSerialization.data(withJSONObject: settings,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let temp = URL(fileURLWithPath: target).deletingLastPathComponent().appendingPathComponent(".settings.json.buddy-\(UUID().uuidString)")
        try Self.create(temp, data + Data("\n".utf8), like: original)
        made.append(temp.path)
        beforeReplace?(round)
        // The last look, with nothing but the rename after it. An edit that lands between the two is still lost:
        // this narrows the gap to that instant and cannot close it (Claude Code takes no lock to share).
        guard try settingsData() == old, try old == nil || resolvedSettingsPath() == target else { return false }
        guard rename(temp.path, target) == 0 else { throw Self.posixError() }
        made = []
        return true
    }

    /// Where settings.json really is, with every link followed.
    private func resolvedSettingsPath() throws -> String {
        guard let real = realpath(settingsURL.path, nil) else { throw Self.posixError() }
        defer { free(real) }
        return String(cString: real)
    }

    /// A new file that is never open to more than `original` is: owner only until it takes that mode, before
    /// anything is in it. With no original, the usual mode for a new file. Nothing is left behind on failure.
    private static func create(_ url: URL, _ data: Data, like original: stat?) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, original == nil ? 0o666 : 0o600)
        guard fd >= 0 else { throw posixError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            if let original {
                // A folder can give a new file another group; if the old one cannot be set, the group gets nothing.
                let sameGroup = fchown(fd, uid_t.max, original.st_gid) == 0
                guard fchmod(fd, original.st_mode & (sameGroup ? 0o7777 : 0o7707)) == 0 else { throw posixError() }
            }
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
        } catch {
            unlink(url.path)
            throw error
        }
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    func installHook(from source: URL) throws {
        do { try copyHook(from: source) } catch { throw SetupError.hookNotCopied(error) }
    }

    private func copyHook(from source: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: hookURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staged = hookURL.appendingPathExtension("new")
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: source, to: staged)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        if fm.fileExists(atPath: hookURL.path) {
            _ = try fm.replaceItemAt(hookURL, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: hookURL)
        }
    }
}

/// What Buddy knows about its connection to Claude Code, and why the last change failed. UIState publishes it.
struct HookConnection {
    enum Control: Equatable { case connect, disconnect, answers, approvals }
    /// Kept until a change succeeds or one of the watched files moves.
    struct Failure: Equatable {
        let control: Control
        let message: String
        /// The files as the failed attempt left them.
        let signature: String
    }

    var setup: HookSetup
    private(set) var connected = true
    private(set) var answers = false
    private(set) var approvals = false
    private(set) var health: HookSetup.Health = .healthy
    private(set) var failure: Failure?
    /// The watched files at the last refresh.
    private(set) var signature = ""

    init(setup: HookSetup = HookSetup()) { self.setup = setup }

    mutating func refresh() {
        signature = setup.changeSignature
        if failure?.signature != signature { failure = nil }
        connected = setup.isConnected
        // A file that cannot be read says nothing about the switches: they keep what was last read.
        if setup.settingsReadable {
            answers = setup.answers
            approvals = setup.approvals
        }
        health = setup.health
    }

    mutating func connect() { attempt(.connect) { try $0.connect() } }
    mutating func disconnect() { attempt(.disconnect) { try $0.disconnect() } }

    /// Puts the bundled hook in place again, leaving settings.json as it is.
    mutating func updateHook() {
        guard let bundled = setup.bundledHook else { return }
        attempt(.connect) { try $0.installHook(from: bundled) }
    }

    mutating func setAnswers(_ on: Bool) {
        attempt(.answers) {
            try $0.setAnswers(on)
            // A save with nothing to change is not a success while the switch still reads the other way.
            if on, !$0.answers { try $0.check(); throw HookSetup.SetupError.notConnected }
        }
    }

    mutating func setApprovals(_ on: Bool) {
        attempt(.approvals) {
            try $0.setApprovals(on)
            if on, !$0.approvals { try $0.check(); throw HookSetup.SetupError.notConnected }
        }
    }

    private mutating func attempt(_ control: Control, _ change: (HookSetup) throws -> Void) {
        do {
            try change(setup)
            failure = nil
        } catch {
            Log.note("\(control) failed: \(error)")
            failure = Failure(control: control, message: HookSetup.failureWords(error), signature: setup.changeSignature)
        }
        refresh()
    }
}
