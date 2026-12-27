import SwiftUI

/// What a terminal chat wants to run, whole, with Deny and Allow once. Shown only after "Review…", and no button has a key.
struct ApprovalCard: View {
    let approval: Approval
    let folder: String
    let decide: (Bool) -> Void
    let openChat: () -> Void
    /// The card can open under a click meant for something else, so clicks count only after a moment.
    @State private var ready = false

    static let lineHeight: CGFloat = 14, buttonHeight: CGFloat = 26, noteHeight: CGFloat = 14, spacing: CGFloat = 6
    static func height(_ a: Approval) -> CGFloat {
        CGFloat(min(a.lines.count, Approval.maxLines)) * lineHeight + 12 + noteHeight + buttonHeight + 2 * spacing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(approval.lines.prefix(Approval.maxLines).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line.isEmpty ? " " : line).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.4).frame(height: Self.lineHeight, alignment: .leading)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.45)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(approval.lines.prefix(Approval.maxLines).joined(separator: "\n"))
            .accessibilityAddTraits(.isStaticText)
            Text(verbatim: note).font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.72))
                .lineLimit(1).truncationMode(.middle).frame(height: Self.noteHeight)
            HStack(spacing: 6) {
                button("Deny") { decide(false) }
                if approval.fits { button("Allow once") { decide(true) } }
                Spacer(minLength: 0)
                button("Open Chat", quiet: true, openChat)
            }
            .frame(height: Self.buttonHeight)
        }
        .contentShape(Rectangle())
        .onTapGesture {}  // a near miss must not open the chat
        .task { try? await Task.sleep(for: .seconds(0.6)); ready = true }
    }

    private var note: String {
        if !approval.fits { return "This is only the start. Open the chat to read it all and allow it." }
        return (approval.agent.isEmpty ? "In " : "Asked by a helper, in ") + (folder.isEmpty ? "an unknown folder" : Approval.visible(folder))
    }

    private func button(_ title: String, quiet: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button { if ready { action() } } label: {
            Text(title).font(.system(size: 11.5, weight: quiet ? .regular : .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: Self.buttonHeight).contentShape(Rectangle())
        }
        .buttonStyle(PlateStyle(quiet: quiet))
    }
}

private struct PlateStyle: ButtonStyle {
    let quiet: Bool
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(configuration.isPressed ? 0.34 : over ? 0.26 : quiet ? 0 : 0.16)))
            .onHover { over = $0 }
    }
}
