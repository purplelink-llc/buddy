import Darwin
import Foundation

/// The kind of work a chat is doing, which is what the dog acts out.
enum Work: Equatable {
    case thinking, reading, typing, searching, running, helpers

    init(tool: String) {
        switch tool {
        case "Read", "WebFetch", "NotebookRead": self = .reading
        case "Edit", "MultiEdit", "Write", "NotebookEdit": self = .typing
        case "Grep", "Glob", "WebSearch", "ToolSearch", "LS": self = .searching
        case "Bash", "BashOutput", "Monitor": self = .running
        case "Task", "Agent": self = .helpers
        default: self = .thinking
        }
    }

    /// A pose has to last this long before the dog takes it up, and poses change at most this often, so a burst of
    /// quick tool calls does not make him twitch.
    static let settle: TimeInterval = 0.75
    static let gap: TimeInterval = 3

    /// How long to wait before showing a new pose.
    static func wait(sinceLastChange: TimeInterval) -> TimeInterval { max(settle, gap - sinceLastChange) }
}

/// The steps of a chat's plan, as Claude itself reports them: a count, never a percentage (steps are not equal work).
struct Steps: Equatable {
    private var created = 0
    private var finished: Set<String> = []
    private var removed: Set<String> = []

    var total: Int { max(0, created - removed.count) }
    var done: Int { min(total, finished.subtracting(removed).count) }
    var text: String? { total > 1 ? "\(done) of \(total) steps" : nil }

    /// Reads the tools Claude keeps its plan with. Anything else leaves the count alone.
    mutating func note(_ tool: String, _ input: [String: Any]) {
        switch tool.components(separatedBy: "__").last ?? tool {
        case "TodoWrite": replace(with: input["todos"])
        case "update_plan":
            if input["items"] != nil { replace(with: input["items"]) }
            for n in input["done"] as? [Int] ?? [] { finished.insert(String(n)) }
        case "TaskCreate": created += 1
        case "TaskUpdate":
            guard let id = (input["taskId"] as? String) ?? (input["taskId"] as? Int).map(String.init) else { return }
            switch input["status"] as? String {
            case "completed": finished.insert(id)
            case "deleted": removed.insert(id)
            case .some: finished.remove(id)
            case nil: break
            }
        default: break
        }
    }

    private mutating func replace(with value: Any?) {
        guard let items = value as? [[String: Any]] else { return }
        self = Steps()
        created = items.count
        for (i, item) in items.enumerated() where item["status"] as? String == "completed" { finished.insert(String(i + 1)) }
    }
}

/// Claude's last message as plain words for the list: no Markdown marks, no code blocks, no tables.
enum Preview {
    static let limit = 1200

    static func plain(_ markdown: String) -> String {
        var out: [String] = []
        var inCode = false
        for raw in markdown.prefix(limit * 4).split(separator: "\n", omittingEmptySubsequences: true) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inCode.toggle(); continue }
            if inCode || line.isEmpty || line.hasPrefix("|") { continue }
            if line.range(of: #"^([-*_]\s*){3,}$"#, options: .regularExpression) != nil { continue }
            line = line.replacingOccurrences(of: #"^(#{1,6}|>)\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^[-*+]\s+"#, with: "• ", options: .regularExpression)
            line = line.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"(?<![\w*])\*([^*\s][^*]*)\*(?![\w*])"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: "`", with: "")
            if !line.isEmpty { out.append(line) }
        }
        let text = out.joined(separator: "\n")
        return text.count > limit ? text.prefix(limit - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "…" : text
    }
}

/// The Claude process a chat runs in, "pid:start time" as buddy-hook writes it, so a closed window is noticed.
struct ClaudeProcess: Equatable {
    let pid: Int32
    let started: Int

    init?(_ field: String) {
        let parts = field.split(separator: ":")
        guard parts.count == 2, let pid = Int32(parts[0]), pid > 1, let started = Int(parts[1]) else { return nil }
        self.pid = pid
        self.started = started
    }

    /// True while that same process runs. A number macOS has since given to another program does not count.
    var isRunning: Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return true }  // could not tell: assume it runs
        return size > 0 && info.kp_proc.p_pid == pid && info.kp_proc.p_starttime.tv_sec == started
    }
}
