import Foundation

/// A permission request from a terminal chat that a waiting buddy-hook can answer: once, or not at all. The same
/// prompt is in the terminal all along, and the first answer counts. The reply never carries an input, so Claude Code
/// runs exactly what it asked about, and nothing is allowed for later.
struct Approval: Equatable {
    /// Names the reply file the hook waits for.
    let id: String
    let hook: ClaudeProcess?
    /// The helper that asked, "" for the chat itself.
    let agent: String
    /// "Push the fix to GitHub", for the row.
    let headline: String
    /// What would run, whole, one line of the card each.
    let lines: [String]
    /// Same tool, same input: matches the request to the tool call it is about.
    let key: Int
    let asked: Date
    var sent = false

    /// What fits the card. Anything longer is answered in the chat: Buddy never offers Allow for text it cannot show whole.
    static let maxLines = 16, columns = 52
    var fits: Bool { lines.count <= Self.maxLines }

    init?(id: String, hook: ClaudeProcess?, agent: String, tool: String, input: [String: Any], headline: String, asked: Date) {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), !tool.isEmpty,
              tool != "AskUserQuestion", tool != "ExitPlanMode" else { return nil }
        self.id = id
        self.hook = hook
        self.agent = agent
        self.headline = headline
        self.asked = asked
        key = Self.key(agent, tool, input)
        lines = Self.wrap(Self.text(tool, input))
    }

    static func == (a: Approval, b: Approval) -> Bool { a.id == b.id && a.sent == b.sent }

    static func key(_ agent: String, _ tool: String, _ input: [String: Any]) -> Int {
        var hash = Hasher()
        hash.combine(agent); hash.combine(tool)
        hash.combine(try? JSONSerialization.data(withJSONObject: input, options: .sortedKeys))
        return hash.finalize()
    }

    /// Everything Claude sent. Only a command's own description stays out: it is Claude's summary, and the row has it.
    static func text(_ tool: String, _ input: [String: Any]) -> String {
        func plain(_ value: Any) -> String {
            if let s = value as? String { return s }
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
            return data.map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
        }
        var parts: [String] = []
        var rest = input
        if tool == "Bash", let command = rest.removeValue(forKey: "command") {
            parts.append(plain(command))
            rest["description"] = nil
        } else {
            parts.append(tool)
        }
        parts += rest.sorted { $0.key < $1.key }.map { "\($0.key): \(plain($0.value))" }
        return parts.joined(separator: "\n")
    }

    /// Characters that draw nothing, or reorder the text around them, are written out.
    static func visible(_ text: String) -> String {
        var out = ""
        let scalars = Array(text.unicodeScalars)
        for (i, u) in scalars.enumerated() {
            // U+FE0F is part of ordinary emoji: kept right after one (© ❤), or in a keycap such as 1 FE0F 20E3.
            let emoji = u == "\u{FE0F}" && i > 0 && scalars[i - 1].properties.isEmoji
                && (!scalars[i - 1].isASCII || i + 1 < scalars.count && scalars[i + 1] == "\u{20E3}")
            switch u.properties.generalCategory {
            case _ where u == "\n": out.unicodeScalars.append(u)
            case _ where u == "\t": out += "    "
            // Fillers, selectors and the blank braille cell are letters, marks or symbols, yet draw nothing.
            case _ where u.properties.isDefaultIgnorableCodePoint && !emoji || u == "\u{2800}":
                out += "\\u{\(String(u.value, radix: 16))}"
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator:
                out += "\\u{\(String(u.value, radix: 16))}"
            case .spaceSeparator where u != " ": out += "\\u{\(String(u.value, radix: 16))}"
            default: out.unicodeScalars.append(u)
            }
        }
        return out
    }

    /// Lines as the card draws them, so their number is known and none is cut. A continued line is indented.
    static func wrap(_ text: String) -> [String] {
        var lines: [String] = []
        for line in visible(text).split(separator: "\n", omittingEmptySubsequences: false) {
            func width(_ c: Character) -> Int { c.unicodeScalars.contains { $0.value >= 0x1100 } ? 2 : 1 }
            var row = "", used = 0
            for c in line {
                if used + width(c) > columns {
                    // Between words when one ends in the second half of the line, so "rm" is not split in two.
                    var carried = ""
                    if let space = row.lastIndex(of: " "), row.distance(from: row.startIndex, to: space) > row.count / 2 {
                        carried = String(row[row.index(after: space)...])
                        row = String(row[...space])
                    }
                    lines.append(row)
                    // Enough to know it does not fit; a pasted megabyte need not be laid out.
                    if lines.count > maxLines { return lines }
                    row = "  " + carried; used = 2 + carried.reduce(0) { $0 + width($1) }
                }
                row.append(c); used += width(c)
            }
            lines.append(row)
            if lines.count > maxLines { return lines }
        }
        return lines
    }

    static func reply(allow: Bool) -> Data {
        let decision: [String: Any] = allow ? ["behavior": "allow"]
            : ["behavior": "deny", "message": "The user denied this from Buddy. Do not try it another way. Ask what to do instead."]
        return try! JSONSerialization.data(withJSONObject: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision] as [String: Any]],
                                           options: .sortedKeys)
    }
}
