import SwiftUI

/// Claude's question under its chat's row: click an option, press its number, or write something else.
struct QuestionCard: View {
    let ask: Ask
    let question: Ask.Question
    @ObservedObject var ui: UIState
    let send: (String) -> Void
    let back: () -> Void
    @State private var picked: Set<Int> = []
    @State private var other = ""
    /// The list can open under a click meant for something else, so clicks count only after a moment.
    @State private var ready = false
    @FocusState private var typing: Bool
    /// You clicked into the text field. Until then it is off: a window that gets the keyboard focuses its first text
    /// field, and the number keys would land in it.
    @State private var writing = false

    static let spacing: CGFloat = 4, fieldHeight: CGFloat = 26, textSize: CGFloat = 12, detailSize: CGFloat = 10.5

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            Text(question.text).font(.system(size: Self.textSize, weight: .medium)).foregroundStyle(.white)
                .lineLimit(UIState.questionLines).help(question.text)
                .frame(height: ui.questionTextHeight(question), alignment: .topLeading)
            ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in choice(i, option) }
            HStack(spacing: 6) {
                TextField("", text: $other, prompt: Text("Something else…").foregroundStyle(Color.white.opacity(0.55)))
                    .textFieldStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.white)
                    .focused($typing).disabled(!writing)
                    .onSubmit { finish() }
                    .onExitCommand { ui.takesKeys = false }
                    .accessibilityLabel("Write your own answer")
                    .padding(.horizontal, 8).frame(height: Self.fieldHeight)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(typing ? 0.16 : 0.08)))
                    // The notch takes the keyboard only when you click into the field.
                    .overlay {
                        if !writing {
                            Color.clear.contentShape(Rectangle()).onTapGesture { write() }
                                .accessibilityElement().accessibilityLabel("Write your own answer").accessibilityAddTraits(.isButton)
                                .accessibilityAction { write() }
                        }
                    }
                if question.multiple || !other.isEmpty {
                    Button { finish() } label: {
                        Text(last ? "Send" : "Next").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 12).frame(height: Self.fieldHeight)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(answer.isEmpty ? 0.4 : 1)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(answer.isEmpty)
                    .keyboardShortcut(ui.takesKeys && !typing ? .defaultAction : nil)
                }
                if ask.questions.count > 1 {
                    if !ask.answers.isEmpty {
                        Button(action: back) {
                            Text("Back").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.8))
                                .padding(.horizontal, 6).frame(height: Self.fieldHeight).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Text("\(ask.answers.count + 1) of \(ask.questions.count)").font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(PillView.quiet).fixedSize()
                }
            }
            .frame(height: Self.fieldHeight)
        }
        .contentShape(Rectangle())
        .onTapGesture {}  // a near miss must not open the chat
        .task { try? await Task.sleep(for: .seconds(0.6)); ready = true }
        .onChange(of: ui.takesKeys) { _, on in if !on { typing = false; writing = false } }
        // Escape gives the keyboard back; the question stays.
        .background { if ui.takesKeys, !typing { Button("") { ui.takesKeys = false }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) } }
    }

    private func write() {
        ui.takesKeys = true
        writing = true
        Task { @MainActor in typing = true }  // once the field is on
    }

    private var last: Bool { ask.answers.count + 1 == ask.questions.count }

    /// What Send sends: the ticked options, joined the way Claude Code joins them, and your own words.
    private var answer: String {
        let own = other.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = picked.sorted().map { question.options[$0].label }
        var parts = labels
        if !own.isEmpty { parts.append(own) }
        return parts.joined(separator: ", ")
    }

    private func finish() { if ready, !answer.isEmpty { send(answer) } }

    private func pick(_ i: Int) {
        guard ready else { return }
        if question.multiple { picked.formSymmetricDifference([i]) } else { send(question.options[i].label) }
    }

    private func choice(_ i: Int, _ option: Ask.Option) -> some View {
        let on = picked.contains(i)
        return Button { pick(i) } label: {
            HStack(alignment: .top, spacing: 8) {
                Group {
                    if question.multiple { Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 12)) }
                    else { Text("\(i + 1)").font(.system(size: 11, weight: .semibold).monospacedDigit()) }
                }
                .foregroundStyle(on ? Color.orange : Color.white.opacity(0.65)).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    if !option.detail.isEmpty {
                        Text(option.detail).font(.system(size: Self.detailSize)).foregroundStyle(Color.white.opacity(0.72))
                            .lineLimit(UIState.detailLines).multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.top, 5)
            .frame(height: ui.optionHeight(option), alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(ChoiceStyle(on: on))
        .keyboardShortcut(ui.takesKeys && !typing && i < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: []) : nil)
        .help(option.detail)
        .accessibilityLabel([option.label, option.detail].filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct ChoiceStyle: ButtonStyle {
    let on: Bool
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(on ? Color.orange.opacity(0.28) : Color.white.opacity(configuration.isPressed ? 0.3 : over ? 0.2 : 0.09)))
            .onHover { over = $0 }
    }
}
