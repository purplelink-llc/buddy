import Foundation

/// A question Claude asked (AskUserQuestion) that a waiting buddy-hook can answer. The same question is on screen in
/// the chat all along; the first answer wins, and when that is the chat's,
/// Buddy lets the hook go with an empty reply.
struct Ask: Equatable {
    struct Option: Equatable { var label: String, detail: String }
    struct Question: Equatable { var text: String, options: [Option], multiple: Bool }

    /// Names the reply file the hook waits for.
    let id: String
    /// The waiting hook. Once it is gone the question can only be answered in the chat.
    let hook: ClaudeProcess?
    let questions: [Question]
    /// What Claude sent, handed back whole with the answers added.
    private let input: [String: Any]
    private(set) var answers: [String] = []
    var sent = false

    init?(id: String, hook: ClaudeProcess?, input: [String: Any]) {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let raw = input["questions"] as? [[String: Any]] else { return nil }
        let questions = raw.compactMap { q -> Question? in
            guard let text = q["question"] as? String, !text.isEmpty else { return nil }
            let options = (q["options"] as? [[String: Any]] ?? []).compactMap { o in
                (o["label"] as? String).map { Option(label: $0, detail: o["description"] as? String ?? "") }
            }
            return Question(text: text, options: options, multiple: q["multiSelect"] as? Bool ?? false)
        }
        // One it cannot read, or two with the same words (answers go by the words): leave them all to the chat.
        guard !questions.isEmpty, questions.count == raw.count, Set(questions.map(\.text)).count == raw.count else { return nil }
        self.id = id
        self.hook = hook
        self.input = input
        self.questions = questions
    }

    static func == (a: Ask, b: Ask) -> Bool { a.id == b.id && a.answers == b.answers && a.sent == b.sent }

    /// The question to answer now, nil once all are.
    var current: Question? { answers.count < questions.count ? questions[answers.count] : nil }

    mutating func answer(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if current != nil, !text.isEmpty { answers.append(text) }
    }
    mutating func back() { if !sent { _ = answers.popLast() } }

    /// What the hook prints for Claude Code.
    var reply: Data? {
        guard current == nil else { return nil }
        var input = input
        input["answers"] = Dictionary(uniqueKeysWithValues: zip(questions.map(\.text), answers))
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": [
            "hookEventName": "PermissionRequest", "decision": ["behavior": "allow", "updatedInput": input] as [String: Any],
        ] as [String: Any]])
    }

    /// Hands the reply to the waiting hook. False when nobody took it within two seconds.
    static func deliver(_ reply: Data, id: String, inbox: URL = Inbox.defaultURL) async -> Bool {
        let file = inbox.appendingPathComponent("answer.\(id)")
        let staged = inbox.appendingPathComponent("staged.\(id)")
        do {
            try reply.write(to: staged)
            try FileManager.default.moveItem(at: staged, to: file)
        } catch { return false }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            if !FileManager.default.fileExists(atPath: file.path) { return true }
        }
        // Removing it fails when the hook took it this very moment.
        return (try? FileManager.default.removeItem(at: file)) == nil
    }
}
