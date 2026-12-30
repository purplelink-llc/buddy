import Darwin

// buddy-hook: hands one Claude Code hook event to Buddy. Claude waits for hooks, so this
// is a single native process (no shell, no mktemp/cat/mv). The inbox folder exists only
// while Buddy runs; otherwise this drains stdin and exits.
//
// Usage (from settings.json): buddy-hook <EventName>
// Writes <inbox>/tmp.XXXXXX.json: one header line "host \t desktop-session \t tty \t process",
// then the JSON Claude sent. PostToolUse is cut to its session and helper ids, since Buddy
// only needs to know the tool ran, and tool output can be megabytes. The header ends with
// the Claude process ("pid:start time"), so Buddy can tell a closed window from a quiet chat.

func env(_ key: String) -> String {
    guard let value = getenv(key) else { return "" }
    return String(cString: value).filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }
}

func readStdin() -> [UInt8] {
    var data: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(STDIN_FILENO, &buffer, buffer.count)
        if n <= 0 { break }
        data.append(contentsOf: buffer[0..<n])
    }
    return data
}

/// The terminal a process runs in (e.g. "ttys003"), or "" for app-hosted sessions.
func controllingTTY(of pid: pid_t) -> String {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return "" }
    let dev = info.kp_eproc.e_tdev
    guard dev != -1, let name = devname(dev, mode_t(S_IFCHR)) else { return "" }
    let tty = String(cString: name)
    return tty.hasPrefix("tty") ? tty : ""
}

/// The Claude process above this hook (past any shell that started it), as "pid:start time".
func claudeProcess(from start: pid_t = getppid()) -> String {
    var pid = start
    for _ in 0..<6 where pid > 1 {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return "" }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        if !["sh", "bash", "zsh", "dash", "fish"].contains(name) {
            return "\(pid):\(info.kp_proc.p_starttime.tv_sec)"
        }
        pid = info.kp_eproc.e_ppid
    }
    return ""
}

/// The first "key":"…" id near the start. Claude writes its ids before any tool data.
func id(_ name: String, in data: [UInt8]) -> String? {
    let key = Array("\"\(name)\":\"".utf8)
    let limit = min(data.count, 4096)
    guard limit > key.count else { return nil }
    for start in 0...(limit - key.count) where data[start..<start + key.count].elementsEqual(key) {
        var end = start + key.count
        var found: [UInt8] = []
        while end < limit, data[end] != UInt8(ascii: "\"") { found.append(data[end]); end += 1 }
        let allowed = found.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
        return allowed && !found.isEmpty && found.count <= 128 ? String(decoding: found, as: UTF8.self) : nil
    }
    return nil
}

/// The tool call's id, which Claude writes after the output. Inside the output a quote is escaped, so the last match is the real one.
func toolUseID(in data: [UInt8]) -> String? {
    let key = Array("\"tool_use_id\":\"".utf8)
    let first = max(0, data.count - 4096)
    guard data.count - first > key.count else { return nil }
    for start in stride(from: data.count - key.count, through: first, by: -1) where data[start..<start + key.count].elementsEqual(key) {
        return id("tool_use_id", in: Array(data[start...]))
    }
    return nil
}

func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    var offset = 0
    while offset < bytes.count {
        let n = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if n <= 0 { return false }
        offset += n
    }
    return true
}

var payload = readStdin()
let inbox = env("HOME") + "/Library/Application Support/Buddy/inbox"
var info = stat()
guard stat(inbox, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { exit(0) }

let event = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
if event == "PostToolUse", let session = id("session_id", in: payload) {
    let agent = id("agent_id", in: payload).map { ",\"agent_id\":\"\($0)\"" } ?? ""
    let use = toolUseID(in: payload).map { ",\"tool_use_id\":\"\($0)\"" } ?? ""
    payload = Array("{\"hook_event_name\":\"PostToolUse\",\"session_id\":\"\(session)\"\(agent)\(use)}".utf8)
}

// Claude Code starts hooks away from the terminal, so ask Claude's own process first.
let claude = claudeProcess()
let claudeTTY = pid_t(claude.prefix { $0 != ":" }).map(controllingTTY) ?? ""
let tty = claudeTTY.isEmpty ? controllingTTY(of: getpid()) : claudeTTY

// "Approve" is a second entry too, for permission requests in terminal chats. Questions have their own, and plans and
// chats in the Claude app are answered there.
if event == "Approve" {
    guard !tty.isEmpty, env("CLAUDE_CODE_HOST_SESSION_ID").isEmpty, let tool = id("tool_name", in: payload),
          tool != "AskUserQuestion", tool != "ExitPlanMode" else { exit(0) }
}

var template = Array((inbox + "/tmp.XXXXXX").utf8CString)
let fd = mkstemp(&template)
guard fd >= 0 else { exit(0) }
// "Answer" is a second entry for PermissionRequest, for Claude's questions only. It and "Approve" name the reply they wait for.
let answerID = event == "Answer" || event == "Approve" ? String(String(cString: template).suffix(6)) : ""
var fields = [env("__CFBundleIdentifier"), env("CLAUDE_CODE_HOST_SESSION_ID"), tty, claude]
// Append one at a time. Swift 6.2.4 with -O miscompiles `fields + (waits ? [a, b] : [])` here, and the hook segfaults.
if !answerID.isEmpty {
    fields.append(answerID)
    fields.append(claudeProcess(from: getpid()))
}
let header = fields.joined(separator: "\t") + "\n"
let ok = writeAll(fd, Array(header.utf8)) && writeAll(fd, payload)
close(fd)
let tmp = String(cString: template)
if ok { rename(tmp, tmp + ".json") } else { unlink(tmp) }
guard ok, !answerID.isEmpty else { exit(0) }

// Wait for Buddy's reply and pass it on. The question or prompt is on screen in the chat meanwhile. Escape there makes Claude
// Code stop this process; an answer to a question there does not, so Buddy then sends an empty reply. For a permission request
// (Claude Code 2.1.358), a plain No to the chat's own request stops it too; a Yes, a No with an instruction and a No to a
// helper leave it waiting. It also leaves, saying nothing, when Buddy quits (the folder goes) or Claude does.
let reply = inbox + "/answer." + answerID
let folder = open(inbox, O_EVTONLY)
let queue = kqueue()
guard folder >= 0, queue >= 0 else { exit(0) }
var change = kevent(ident: UInt(folder), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
                    fflags: UInt32(NOTE_WRITE | NOTE_DELETE | NOTE_RENAME), data: 0, udata: nil)
guard kevent(queue, &change, 1, nil, 0, nil) == 0 else { exit(0) }
while true {
    let file = open(reply, O_RDONLY)
    if file >= 0 {
        // Whoever removes the file owns the answer, so Buddy never calls one undelivered that was used.
        guard unlink(reply) == 0 else { exit(0) }
        dup2(file, STDIN_FILENO)
        _ = writeAll(STDOUT_FILENO, readStdin())
        exit(0)
    }
    guard stat(inbox, &info) == 0, !claudeProcess().isEmpty else { exit(0) }
    var happened = kevent()
    var wait = timespec(tv_sec: 5, tv_nsec: 0)
    kevent(queue, nil, 0, &happened, 1, &wait)
}
