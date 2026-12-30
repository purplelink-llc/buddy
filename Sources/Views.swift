import SwiftUI

extension Mood {
    var color: Color {
        switch self {
        case .idle: return .gray
        case .paused: return .purple
        case .done: return .green
        case .working: return Color(red: 0.35, green: 0.62, blue: 1)
        case .attention: return .orange
        }
    }
}

// The dog's parts. Each fills the same square; points are in hundredths of its side.
private extension CGRect {
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: minX + width * x / 100, y: minY + height * y / 100) }
}

/// The left ear. The right one is its mirror image.
struct Ear: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: r.at(12, 40))
        p.addLine(to: r.at(19, 6))
        p.addQuadCurve(to: r.at(26, 5), control: r.at(21.5, 1))
        p.addLine(to: r.at(42, 24))
        p.closeSubpath()
        return p
    }
}

struct EarInside: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: r.at(19, 32))
        p.addLine(to: r.at(23, 14))
        p.addQuadCurve(to: r.at(26, 13.5), control: r.at(24, 11.5))
        p.addLine(to: r.at(34, 25))
        p.closeSubpath()
        return p
    }
}

/// The head with its soft tufts: one side, then the same points mirrored back up the other.
struct Coat: Shape {
    /// (control x, control y, end x, end y) from the top centre round to the chin.
    private static let side: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (47, 18, 43, 17), (43, 20, 42, 21), (36, 19, 30, 21), (22, 24, 17, 31), (12, 32, 8, 35), (10, 38, 11, 41),
        (6, 46, 3, 53), (6, 54, 8, 56), (4, 62, 4, 69), (8, 69, 10, 70), (10, 77, 14, 83), (17, 81, 20, 82),
        (24, 89, 32, 93), (34, 90, 37, 91), (43, 97, 50, 98),
    ]

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: r.at(50, 22))
        for c in Self.side { p.addQuadCurve(to: r.at(c.2, c.3), control: r.at(c.0, c.1)) }
        for i in Self.side.indices.reversed() {
            let end = i == 0 ? (50, 22) : (Self.side[i - 1].2, Self.side[i - 1].3)
            p.addQuadCurve(to: r.at(100 - end.0, end.1), control: r.at(100 - Self.side[i].0, Self.side[i].1))
        }
        p.closeSubpath()
        return p
    }
}

/// The light muzzle, with a tuft on each cheek.
struct Muzzle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: r.at(50, 56))
        p.addCurve(to: r.at(25, 73), control1: r.at(38, 56), control2: r.at(27, 64))
        p.addLine(to: r.at(20, 75))
        p.addLine(to: r.at(26, 79))
        p.addLine(to: r.at(24, 85))
        p.addLine(to: r.at(32, 85))
        p.addCurve(to: r.at(50, 92), control1: r.at(38, 91), control2: r.at(44, 92))
        p.addCurve(to: r.at(68, 85), control1: r.at(56, 92), control2: r.at(62, 91))
        p.addLine(to: r.at(76, 85))
        p.addLine(to: r.at(74, 79))
        p.addLine(to: r.at(80, 75))
        p.addLine(to: r.at(75, 73))
        p.addCurve(to: r.at(50, 56), control1: r.at(73, 64), control2: r.at(62, 56))
        p.closeSubpath()
        return p
    }
}

struct Smile: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: r.at(35, 78))
        p.addQuadCurve(to: r.at(50, 78), control: r.at(43, 85))
        p.addQuadCurve(to: r.at(65, 78), control: r.at(57, 85))
        p.move(to: r.at(50, 74))
        p.addLine(to: r.at(50, 78))
        return p
    }
}

struct Tongue: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: r.at(42.5, 81.5))
        p.addQuadCurve(to: r.at(57.5, 81.5), control: r.at(50, 78))
        p.addLine(to: r.at(57, 88))
        p.addQuadCurve(to: r.at(43, 88), control: r.at(50, 97))
        p.closeSubpath()
        return p
    }
}

/// A "^" shaped eye.
struct HappyEye: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.6))
        return p
    }
}

/// Flat top (it hangs from the screen edge), rounded bottom corners.
struct NotchShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in r: CGRect) -> Path {
        Path(roundedRect: r, cornerRadii: .init(topLeading: 0, bottomLeading: radius,
                                                bottomTrailing: radius, topTrailing: 0),
             style: .continuous)
    }
}

struct PillView: View {
    @ObservedObject var store: Store
    @ObservedObject var ui: UIState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The row under the pointer: lit, with a clear button where its time was.
    @State private var hoveredRow: String?
    /// Small print on black. The system's tertiary gray is under 3 to 1 there; this is over 7.
    static let quiet = Color.white.opacity(0.62)

    var body: some View {
        VStack(spacing: 0) {
            if ui.shown {
                pill.transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
            Spacer(minLength: 0)
        }
        // The window is sized to the pill; draw from its top centre.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.82), value: ui.shown)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.82), value: ui.expanded)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: ui.openAnswer)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: store.ordered.map(\.id))
        .environment(\.colorScheme, .dark)
    }

    private var pill: some View {
        let size = ui.size
        return VStack(spacing: 0) {
            header.frame(height: ui.geometry.barHeight)
            if ui.expanded {
                VStack(spacing: 0) { rows; footer }
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(y: -10).combined(with: .opacity).animation(.easeOut(duration: 0.2).delay(0.04)),
                        removal: .opacity.animation(.easeIn(duration: 0.1))))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(.black)
        .clipShape(NotchShape(radius: ui.expanded ? 18 : 10))
        .overlay(EdgeLight(nudge: store.nudge, radius: ui.expanded ? 18 : 10))
        .contentShape(Rectangle())
        .contextMenu { menu }
    }

    static let dogInset: CGFloat = 8
    /// Set by the demo renderer, which cannot wait for him to doze off.
    nonisolated(unsafe) static var asleepForImages = false

    private var header: some View {
        // Each ear is the space beside the notch (46 or 84 pt); nothing reaches under the camera.
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Guy(mood: store.overallMood, work: store.currentWork, size: ui.geometry.barHeight * 0.66,
                    nudge: store.nudge, celebration: store.celebration, watched: ui.hovering,
                    asleep: Self.asleepForImages)
                    .padding(.leading, Self.dogInset)
                if let shown = store.shownUsage {
                    usageBadge(shown.window, week: shown.isWeek, exact: store.usage?.exact == true)
                }
                Spacer(minLength: 0)
            }
            .frame(width: ui.earWidth)
            Spacer(minLength: 0)
            // Both at their own width, so the badge never squeezes the countdown into "1h 5…".
            HStack(spacing: 2) {
                if let reset = ui.resetCountdown {
                    resetTimer(reset.date, limit: reset.limit).fixedSize().layoutPriority(1).padding(.leading, 7)
                }
                Spacer(minLength: 0)
                badge.fixedSize()
            }
            .padding(.trailing, 7)
            .frame(width: ui.earWidth)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // Option-click flips the notch between the session and the week; a plain click opens the top chat.
            if NSEvent.modifierFlags.contains(.option), store.exactUsageOn {
                store.notchWindow = store.notchWindow == .week ? .session : .week
            } else {
                store.openTop()
            }
        }
        .help(store.ordered.isEmpty ? "" : "Click to open the chat that needs you most")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(headerLabel)
        .accessibilityAddTraits(store.ordered.isEmpty ? [] : .isButton)
        .accessibilityAction { store.openTop() }
    }

    /// What the colors and numbers beside the notch say, in words.
    private var headerLabel: String {
        func chats(_ n: Int, _ what: String) -> String { "\(n) chat\(n == 1 ? "" : "s") \(what)" }
        var parts = ["Buddy"]
        if store.attentionCount > 0 { parts.append(chats(store.attentionCount, store.attentionCount == 1 ? "needs you" : "need you")) }
        if store.workingCount > 0 { parts.append(chats(store.workingCount, "working")) }
        if !store.pausedSessions.isEmpty { parts.append(chats(store.pausedSessions.count, "paused by a usage limit")) }
        if store.unseenDoneCount > 0 { parts.append(chats(store.unseenDoneCount, "finished")) }
        if let shown = store.shownUsage {
            parts.append("\(store.usage?.exact == true ? "" : "about ")\(Int(shown.window.percent.rounded())) percent of the \(shown.isWeek ? "week" : "session") used")
        }
        return parts.joined(separator: ", ")
    }

    /// The usage lines carry a time mark and an arrow, which need a key more than the rows need a hint.
    private var showsPace: Bool {
        guard let u = store.usage, u.exact else { return false }
        return [(u.session, false), (u.week, true)].contains { w, week in w.map { pace($0, week: week) != nil } ?? false }
    }

    /// Under the list: what a row does (or how to read the usage lines), and Settings in plain sight (it was only in the right-click menu).
    private var footer: some View {
        HStack(spacing: 6) {
            Text(showsPace ? "Line: time passed. Arrow: where this rate ends."
                 : store.ordered.isEmpty ? "" : "Click a chat to open it. Right-click for more.")
                .font(.system(size: 10)).foregroundStyle(Self.quiet).lineLimit(1).minimumScaleFactor(0.9)
            Spacer(minLength: 4)
            if let until = store.quietUntil {
                Button { store.quietUntil = nil } label: {
                    Label("Quiet until \(until.formatted(date: .omitted, time: .shortened))", systemImage: "bell.slash.fill")
                        .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.orange).lineLimit(1).fixedSize()
                        .frame(height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Click to let Buddy make sounds and open by itself again")
            }
            Button { ui.openSettings?() } label: {
                Label("Settings", systemImage: "gearshape").font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .padding(.horizontal, 6).frame(height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 18).padding(.trailing, 10)
        .frame(height: UIState.footerHeight)
    }

    @ViewBuilder private var badge: some View {
        if store.attentionCount > 0 {
            Text("\(store.attentionCount)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.black)
                .frame(minWidth: 16, minHeight: 16)
                .background(Circle().fill(.orange))
        } else if !store.pausedSessions.isEmpty {
            // The countdown itself sits beside the notch when there is room for it there.
            if ui.resetCountdown?.limit == true {
                Image(systemName: "hourglass").font(.system(size: 11, weight: .bold)).foregroundStyle(.purple)
            } else {
                countdown
            }
        } else if !store.disconnectedSessions.isEmpty {
            Image(systemName: "wifi.slash").font(.system(size: 11, weight: .bold)).foregroundStyle(.purple)
                .help("Chats stopped by a dropped connection; Buddy retries them when you're back online")
        } else if store.unseenDoneCount > 0 {
            HStack(spacing: 3) {
                // Something finished, but not everything: the blue dot stays.
                if store.workingCount > 0 { Circle().fill(Mood.working.color).frame(width: 7, height: 7) }
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                if store.unseenDoneCount > 1 {
                    Text("\(store.unseenDoneCount)").font(.system(size: 11, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(.green)
        } else if store.workingCount > 0 {
            HStack(spacing: 4) {
                Circle().fill(Mood.working.color).frame(width: 7, height: 7)
                if store.workingCount > 1 {
                    Text("\(store.workingCount)").font(.system(size: 11, weight: .semibold, design: .rounded))
                }
            }
        }
    }

    /// Usage beside the Guy, always on: the session ("≈65%") or, when chosen, the week ("W 41%"), over a thin bar,
    /// or over an orange "→130%" when the window would run out before it resets (exact readings only).
    private func usageBadge(_ w: UsageReading.Window, week: Bool, exact: Bool) -> some View {
        let pace = exact ? self.pace(w, week: week) : nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                if week { Text("W").foregroundStyle(.secondary) }
                Text("\(exact ? "" : "≈")\(Int(w.percent.rounded()))%").foregroundStyle(Self.usageTint(w.percent))
            }
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            if let pace, pace.runsOutAt != nil {
                // Two views, not one joined text: that was cut to "→12…" here, and its triangle lost its color.
                HStack(spacing: 1) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 7))
                    Text("→\(Int(pace.projected.rounded()))%").font(.system(size: 9, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(.orange)
                .fixedSize()
            } else {
                Capsule().fill(Color.white.opacity(0.2)).frame(width: 30, height: 3)
                    .overlay(alignment: .leading) {
                        Capsule().fill(w.percent >= 70 ? Self.usageTint(w.percent) : Mood.working.color)
                            .frame(width: max(3, 30 * min(w.percent, 100) / 100), height: 3)
                    }
                    .padding(.top, 1)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        // The left ear is 84 pt: the dog, his prop and this, clear of the camera.
        .frame(maxWidth: ui.earWidth - Self.dogInset - ui.geometry.barHeight * 0.66 * 1.5 - 7, alignment: .leading)
        .padding(.leading, 5)
        .help(badgeHelp(w, week: week, exact: exact, pace: pace))
    }

    /// The pace for a window: the week by your usual hours once they are learned, else by the time left.
    private func pace(_ w: UsageReading.Window, week: Bool, habits useHabits: Bool = true) -> UsagePace? {
        let now = Date()
        if week, useHabits, let habits = store.habits,
           let p = UsagePace.weekPace(percent: w.percent, resetsAt: w.resetsAt, now: now, habits: habits) { return p }
        return UsagePace.pace(percent: w.percent, resetsAt: w.resetsAt,
                              length: week ? UsageReading.weekLength : UsageReading.sessionLength, now: now)
    }

    private func badgeHelp(_ w: UsageReading.Window, week: Bool, exact: Bool, pace: UsagePace?) -> String {
        var text = week ? "Week: \(Int(w.percent.rounded()))% used."
                        : (exact ? "Session: \(Int(w.percent.rounded()))% used." : "Estimated session usage, about \(Int(w.percent.rounded()))%.")
        if let pace, let reset = w.resetsAt { text += " " + pace.sentence(resetsAt: reset, weekly: week) }
        if week, let budget = UsagePace.dailyBudget(percent: w.percent, resetsAt: w.resetsAt, now: Date()) { text += " " + budget }
        if let read = store.usage?.asOf { text += " Rate limited, showing " + StatusSummary.keptAge(read, now: Date()) + "." }
        if store.exactUsageOn { text += " Option-click to switch between the session and the week." }
        if !week, store.notchWindow == .week { text += " Weekly usage unavailable, showing the session." }
        return text
    }

    /// Counts down beside the notch: purple to a limit that has chats paused, else to the
    /// session window's reset. Ticks by itself ("2h 14m", then "14:25").
    private func resetTimer(_ reset: Date, limit: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Store.shortCountdown(max(0, reset.timeIntervalSince(context.date))))
        }
        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
        .foregroundStyle(limit ? Color.purple : Color.white.opacity(0.85))
        .lineLimit(1)
        .help(limit ? "Time until the usage limit resets" : "Time until your session window resets")
    }

    static func usageTint(_ percent: Double) -> Color {
        percent >= 90 ? .red : percent >= 70 ? .orange : Color.white.opacity(0.85)
    }

    /// Time left until the usage limit resets, ticking by itself (no timers of ours).
    @ViewBuilder private var countdown: some View {
        Group {
            if let reset = store.limitResetsAt, reset > Date() {
                // Short enough for the space beside the notch: "1h 14m", then "14:25".
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Store.shortCountdown(reset.timeIntervalSince(context.date)))
                }
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            } else {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .bold))
            }
        }
        .foregroundStyle(.purple)
    }

    /// Shown while a usage limit has chats paused: countdown, auto-continue, continue now.
    private var limitBanner: some View {
        let paused = store.pausedSessions.count
        let chats = paused == 1 ? "1 chat paused" : "\(paused) chats paused"
        let reset = store.limitResetsAt
        return HStack(spacing: 9) {
            Image(systemName: "hourglass").foregroundStyle(.purple).font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                if let reset, reset > Date() {
                    (Text("Usage limit resets in ") + Text(timerInterval: Date()...reset, countsDown: true))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                } else {
                    Text("Usage limit has reset").font(.system(size: 12, weight: .semibold))
                }
                let status = store.continueStatus ?? bannerDetail(chats: chats)
                Text(status)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .help(status)
            }
            Spacer(minLength: 4)
            if store.limitHasReset {
                Button("Continue now") {
                    if !Continuer.canType { Continuer.askToType() }
                    store.continuePaused()
                }
                    .buttonStyle(.borderedProminent).tint(.purple).controlSize(.small)
            }
            Button {
                store.autoContinueOn.toggle()
                if store.autoContinueOn { Continuer.askToType() }
            } label: {
                Label("Auto-continue", systemImage: store.autoContinueOn ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help("Type \"continue\" into chats still paused about a minute after the limit resets")
        }
        .padding(.horizontal, 10)
        .frame(height: UIState.bannerHeight - 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.14)))
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    private func bannerDetail(chats: String) -> String {
        if store.limitHasReset {
            // Still paused after the reset: Claude did not pick these up by itself.
            return Continuer.canType ? "\(chats) · Continue now types \"continue\" in each"
                                     : "\(chats) · allow Buddy in Accessibility to continue them"
        }
        guard store.autoContinueOn else { return "\(chats) · Claude should resume them after the reset" }
        guard Continuer.canType else { return "\(chats) · allow Buddy in Accessibility to type" }
        if let at = store.autoContinueAt {
            return "\(chats) · continues at \(at.formatted(date: .omitted, time: .shortened))"
        }
        return "\(chats) · Buddy types \"continue\" after the reset"
    }

    /// First run, or the hook broke later: Buddy sees nothing until Claude Code reports to it.
    private var setupBanner: some View {
        let words = Self.setupWords(ui.hookHealth)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "link").foregroundStyle(.orange).font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(words.title).font(.system(size: 12, weight: .semibold))
                    Text(ui.bannerFailure == nil ? words.detail : "The last try failed.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button("Not now") { ui.deferSetup() }.buttonStyle(.bordered).controlSize(.small)
                Button(words.button) { ui.connect() }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
            }
            .frame(height: UIState.bannerHeight - 6)
            if let message = ui.bannerFailure {
                Text(message)
                    .font(.system(size: 11)).foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: ui.setupNoteHeight, alignment: .top)
            }
        }
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    /// Auto or Continue now needs Accessibility and Buddy does not have it.
    private func accessibilityBanner(_ notice: AccessibilityNotice) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(notice.detail).font(.system(size: 11)).foregroundStyle(Color.orange).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(notice.button) {
                if let url = URL(string: AccessibilityNotice.settingsURL) { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
        }
        .padding(.horizontal, 10)
        .frame(height: UIState.bannerHeight - 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    /// Shown for a few seconds when a jump could not open the chat itself.
    private func jumpNoticeRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color.orange)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: UIState.noticeHeight - 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
    }

    static func setupWords(_ health: HookSetup.Health) -> (title: String, detail: String, button: String) {
        switch health {
        case .entryMissing:
            return ("Buddy's hook is missing from Claude Code", "Add it back to ~/.claude/settings.json (backup kept)", "Reconnect")
        case .binaryMissing:
            return ("Buddy's hook program is missing", "Reinstall it in ~/.claude/hooks", "Reinstall")
        case .binaryStale:
            return ("Update Buddy's hook", "The installed hook is older than this version of Buddy", "Update")
        default:
            return ("Connect Buddy to Claude Code", "Adds a small hook to ~/.claude/settings.json (backup kept)", "Connect")
        }
    }

    /// Plan usage at the top of the list, one full-width line per window. "≈" marks Buddy's local estimate.
    @ViewBuilder private var usageRow: some View {
        if let u = store.usage, u.session != nil || u.week != nil {
            VStack(spacing: 0) {
                if let s = u.session { meter("Session", s, approx: !u.exact, weekly: false) }
                if let w = u.week { meter("Week", w, approx: false, weekly: true) }
                if let o = u.opusWeek { meter("Opus", o, approx: false, weekly: true, habits: false) }
                if u.exact, let reset = u.week?.resetsAt {
                    WeekStrip(data: store.habitData, profile: store.habits?.profile,
                              windowStart: reset.addingTimeInterval(-UsageReading.weekLength),
                              caption: UsagePace.dailyBudget(percent: u.week?.percent ?? 0, resetsAt: reset, now: Date(), short: true),
                              help: UsagePace.dailyBudget(percent: u.week?.percent ?? 0, resetsAt: reset, now: Date()))
                        .frame(height: UIState.stripHeight)
                }
                if let read = u.asOf {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("Rate limited, showing " + StatusSummary.keptAge(read, now: context.date))
                            .font(.system(size: 10)).foregroundStyle(Self.quiet)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: UIState.usageRowHeight)
                }
                if let line = UIState.accountLine(store) { accountRow(line) }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, UIState.usagePadding)
            .frame(height: ui.usageSpace)
        }
    }

    /// The Claude app's account on the left, the usual limit times on the right (Accounts.swift).
    private func accountRow(_ line: (account: String?, limits: String?, warn: Bool, help: String)) -> some View {
        HStack(spacing: 6) {
            if let account = line.account {
                (Text(Image(systemName: line.warn ? "exclamationmark.triangle.fill" : "person.crop.circle")).font(.system(size: 9))
                 + Text(" " + account))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(line.warn ? Color.orange : Color.secondary)
            }
            Spacer(minLength: 4)
            if let limits = line.limits {
                Text(limits).font(.system(size: 10).monospacedDigit()).foregroundStyle(Self.quiet)
            }
        }
        .lineLimit(1)
        .frame(height: UIState.usageRowHeight)
        .help(line.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.help)
    }

    /// Label, bar, percent, pace and reset in fixed columns. The bar's tick marks how much of the window's time has
    /// passed: fill beyond the tick is use ahead of an even pace.
    private func meter(_ label: String, _ w: UsageReading.Window, approx: Bool, weekly: Bool, habits: Bool = true) -> some View {
        let tint: Color = w.percent >= 90 ? .red : w.percent >= 70 ? .orange : Mood.working.color
        let length = weekly ? UsageReading.weekLength : UsageReading.sessionLength
        let reset = w.resetsAt.flatMap { $0 > Date() ? $0 : nil }
        let timeShare = reset.map { min(1, max(0, (length - $0.timeIntervalSinceNow) / length)) }
        let pace = approx ? nil : self.pace(w, week: weekly, habits: habits)
        let unsure = (pace?.band ?? 0) > 15
        return HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            UsageBar(percent: w.percent, tint: tint, timeShare: timeShare)
                .frame(height: 9)
            Text("\(approx ? "≈" : "")\(Int(w.percent.rounded()))%")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .frame(width: 38, alignment: .trailing)
            Text(pace.map { "→\(Int($0.projected.rounded()))%" } ?? "")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(pace?.runsOutAt != nil ? Color.orange : Color.secondary)
                .opacity(unsure ? 0.75 : 1)
                .frame(width: 40, alignment: .leading)
            // When the window would run out before it resets, this column says when (orange), else when it resets.
            if let out = pace?.runsOutAt {
                // Not color alone: a warning sign before the run-out time.
                (Text(Image(systemName: "exclamationmark.triangle.fill")).font(.system(size: 8))
                 + Text(" runs out " + (weekly ? out.formatted(.dateTime.weekday(.abbreviated).hour()) : out.formatted(date: .omitted, time: .shortened))))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.orange)
                    .minimumScaleFactor(0.85)
                    .frame(width: 112, alignment: .trailing)
            } else {
                Text(reset.map { "resets " + (weekly ? $0.formatted(.dateTime.weekday(.abbreviated).hour()) : $0.formatted(date: .omitted, time: .shortened)) } ?? "")
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(Self.quiet).minimumScaleFactor(0.85)
                    .frame(width: 112, alignment: .trailing)
            }
        }
        .lineLimit(1)
        .frame(height: UIState.usageRowHeight)
        .help(meterHelp(label, w, approx: approx, weekly: weekly, pace: pace, reset: reset))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meterHelp(label, w, approx: approx, weekly: weekly, pace: pace, reset: reset))
    }

    private func meterHelp(_ label: String, _ w: UsageReading.Window, approx: Bool, weekly: Bool, pace: UsagePace?,
                           reset: Date?) -> String {
        var text = "\(label): \(approx ? "about " : "")\(Int(w.percent.rounded()))% used"
        if let reset { text += ", resets " + (weekly ? reset.formatted(.dateTime.weekday(.wide).hour().minute())
                                                      : reset.formatted(date: .omitted, time: .shortened)) }
        text += "."
        if let pace, let reset { text += " " + pace.sentence(resetsAt: reset, weekly: weekly) }
        if weekly, let budget = UsagePace.dailyBudget(percent: w.percent, resetsAt: reset, now: Date()) { text += " " + budget }
        if approx { text += " Estimated from your chats on this Mac (Settings > Usage for exact numbers)." }
        text += " The tick marks how much of the window's time has passed."
        return text
    }

    @ViewBuilder private var rows: some View {
        usageRow
        if ui.showSetup { setupBanner }
        if let notice = ui.accessibilityNotice { accessibilityBanner(notice) }
        if let text = store.jumpNotice { jumpNoticeRow(text) }
        if !store.pausedSessions.isEmpty { limitBanner }
        if store.ordered.isEmpty {
            VStack(spacing: 2) {
                Text("No chats right now").font(.system(size: 12, weight: .semibold))
                Text(ui.connected ? "Start one in Claude Code and it shows up here." : "Connect Buddy to see your Claude Code chats here.")
                    .font(.system(size: 11)).foregroundStyle(Self.quiet)
            }
            .frame(maxWidth: .infinity, minHeight: RowLayout.height)
            .padding(.bottom, 8)
        } else {
            list
        }
    }

    /// Set by the demo renderer: ImageRenderer cannot draw a ScrollView's contents.
    nonisolated(unsafe) static var plainListForImages = false

    /// Up to six rows tall, then it scrolls. Jumps back to the top when a session needs you.
    @ViewBuilder private var list: some View {
        if Self.plainListForImages {
            sessionRows.padding(.horizontal, 8).padding(.bottom, 8)
        } else {
            scrollingList
        }
    }

    private var scrollingList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                sessionRows
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ListScrollKey.self, value: -g.frame(in: .named("list")).minY)
                    })
            }
            .coordinateSpace(name: "list")
            .scrollIndicators(.automatic)
            .onPreferenceChange(ListScrollKey.self) { ui.listScrolled = $0 }
            .onChange(of: store.peek) { _, id in
                guard let id, !ui.hovering else { return }  // never move a row you are pointing at
                withAnimation { proxy.scrollTo(id, anchor: .top) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    private var sessionRows: some View {
        VStack(spacing: RowLayout.spacing) {
            ForEach(store.ordered) { s in
                let offset = ui.swipeID == s.id ? ui.swipeOffset : 0
                row(s)
                    .offset(x: offset)
                    .opacity(1 - min(Double(abs(offset)) / 260, 0.8))
                    // Click goes there and clears it; a sideways drag (mouse) clears it.
                    // Trackpad two-finger swipes arrive as scroll events, see PillHostingView.
                    .onTapGesture { store.open(s.id) }
                    .gesture(DragGesture(minimumDistance: 8)
                        .onChanged { ui.swipe(s.id, to: $0.translation.width) }
                        .onEnded { _ in ui.endSwipe() })
                    .onHover { inside in
                        if inside { hoveredRow = s.id } else if hoveredRow == s.id { hoveredRow = nil }
                    }
                    .contextMenu {
                        Button("Open Chat") { store.open(s.id) }
                        Button("Clear from List") { store.dismiss(s.id) }
                        Button(s.muted ? "Unmute This Chat" : "Mute This Chat") { store.toggleMute(s.id) }
                        if s.mood == .paused, s.pauseReason == .limit {
                            Button(store.isLeftOut(s.id) ? "Include in Auto-continue" : "Leave Out of Auto-continue") { store.toggleLeftOut(s.id) }
                        }
                    }
                    // With something to answer the row is a group, so VoiceOver goes on to the choices in it.
                    .accessibilityElement(children: answerable(s) ? .contain : .ignore)
                    .accessibilityLabel(rowLabel(s))
                    .accessibilityAddTraits(answerable(s) ? [] : .isButton)
                    .accessibilityAction { store.open(s.id) }
                    .accessibilityAction(named: "Open Chat") { store.open(s.id) }
                    .accessibilityAction(named: "Clear from List") { store.dismiss(s.id) }
                    .id(s.id)
            }
        }
    }

    private func answerable(_ s: Session) -> Bool { store.question(s) != nil || store.approval(s) != nil }

    private func rowLabel(_ s: Session) -> String {
        let t = store.text(for: s)
        return [t.name, t.prompt, t.status, t.steps ?? "", s.muted ? "muted" : "", t.preview].filter { !$0.isEmpty }.joined(separator: ". ")
    }

    private func row(_ s: Session) -> some View {
        let text = store.text(for: s)
        let open = ui.openAnswer == s.id
        let alert = s.mood == .attention
        let fresh = s.mood == .done && !s.acknowledged
        return HStack(alignment: .top, spacing: 9) {
            Circle().fill(s.mood.color).frame(width: 8, height: 8).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(text.name).font(.system(size: 12, weight: .semibold))
                    Text(text.prompt).font(.system(size: 11)).foregroundStyle(.secondary)
                    if s.muted { Image(systemName: "bell.slash.fill").font(.system(size: 8.5)).foregroundStyle(Self.quiet) }
                    Spacer(minLength: 4)
                    if hoveredRow == s.id {
                        Button { store.dismiss(s.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.white.opacity(0.8))
                                .frame(width: 20, height: 14).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Clear from the list").accessibilityLabel("Clear from the list")
                    } else if s.mood >= .working, let started = s.turnStarted {
                        Text(started, style: .timer).font(.system(size: 10).monospacedDigit()).foregroundStyle(Self.quiet)
                    } else {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(StatusSummary.lastEventText(s.updated, now: context.date)).font(.system(size: 10)).foregroundStyle(Self.quiet)
                        }
                    }
                }
                .lineLimit(1)
                HStack(spacing: 6) {
                    Text(text.status)
                        .font(.system(size: 11.5))
                        .foregroundStyle(alert ? Color.orange : fresh ? Color.green : Color.white.opacity(0.75))
                    if s.mood == .paused, store.autoContinueOn, store.isLeftOut(s.id) {
                        Text("Left out of Auto-continue").font(.system(size: 10)).foregroundStyle(Self.quiet).fixedSize()
                    }
                    Spacer(minLength: 0)
                    if let steps = text.steps {
                        Text(steps).font(.system(size: 10).monospacedDigit()).foregroundStyle(Self.quiet).fixedSize()
                    }
                    if alert, !ui.answers, ui.connected, s.ask == nil, !store.hideDetails, s.attentionText == "Has a question for you" {
                        Button("Answer from here…") { ui.openSettings?() }
                            .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.8))
                            .fixedSize().help("Turn on “Answer questions from Buddy” in Settings")
                    }
                    if alert, !ui.approvals, ui.connected, s.approvals.isEmpty, !store.hideDetails, !s.host.tty.isEmpty,
                       s.host.desktopSessionID.isEmpty, s.attentionText.hasPrefix("Needs your OK") {
                        Button("Review from here…") { ui.openSettings?() }
                            .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.8))
                            .fixedSize().help("Turn on “Review permission requests from terminal chats” in Settings")
                    }
                    if let approval = store.approval(s), ui.reviewing != approval.id {
                        Button { ui.reviewing = approval.id } label: {
                            Text("Review…").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).fixedSize().help("Read the whole request, then allow it once or deny it")
                    }
                    if ui.answerLines(text.preview) > RowLayout.foldedLines {
                        Button(open ? "Show less" : "Show more") { ui.openAnswer = open ? nil : s.id }
                            .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.8))
                            .fixedSize()
                    }
                }
                .lineLimit(1)
                if let (ask, question) = store.question(s) {
                    QuestionCard(ask: ask, question: question, ui: ui, send: { store.answer(s.id, $0) }, back: { store.answerBack(s.id) })
                        .id("\(ask.id)-\(ask.answers.count)")
                        .padding(.top, 4)
                }
                if let approval = store.approval(s), ui.reviewing == approval.id {
                    ApprovalCard(approval: approval, folder: (s.cwd as NSString).abbreviatingWithTildeInPath,
                                 decide: { store.decide(s.id, approval.id, allow: $0) }, openChat: { store.open(s.id) })
                        .id(approval.id)
                        .padding(.top, 4)
                        .onDisappear { if ui.reviewing == approval.id { ui.reviewing = nil } }  // a closed list starts over
                }
                if !text.preview.isEmpty {
                    Text(text.preview).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.85))
                        .lineLimit(open ? RowLayout.openLines : RowLayout.foldedLines).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .frame(height: ui.rowHeight(s), alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10).fill(alert ? Color.orange.opacity(hoveredRow == s.id ? 0.24 : 0.14)
                                                                 : Color.white.opacity(hoveredRow == s.id ? 0.1 : 0)))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var menu: some View {
        Button("Settings…") { ui.openSettings?() }
        Button("Clear Finished Chats") { store.clearFinished() }
        if store.quietUntil == nil {
            Button("Quiet for an Hour") { store.quietUntil = Date().addingTimeInterval(3600) }
        } else {
            Button("Stop Being Quiet") { store.quietUntil = nil }
        }
        Toggle("Hide Chat Details", isOn: $store.hideDetails)
        if store.exactUsageOn {
            Toggle("Show Weekly Usage in the Notch", isOn: Binding(
                get: { store.notchWindow == .week }, set: { store.notchWindow = $0 ? .week : .session }))
        }
        Divider()
        Button("Quit Buddy") { NSApp.terminate(nil) }
    }
}

/// The week in seven 24-hour slots from its start: this Mac's use each day (bars) against your usual day (outline,
/// once the habits are learned), on one scale; today's usual is the use up to now. Letters are each slot's weekday.
private struct WeekStrip: View {
    let data: HabitData?
    let profile: HabitProfile?
    let windowStart: Date
    let caption: String?
    let help: String?

    var body: some View {
        let now = Date()
        let actual = data?.slots(windowStart: windowStart) ?? Array(repeating: 0, count: 7)
        let usual: [Double] = (0..<7).map { i in
            guard let profile else { return 0 }
            let a = windowStart.addingTimeInterval(Double(i) * 86400), b = a.addingTimeInterval(86400)
            return profile.expected(from: a, to: now >= a && now < b ? now : b)   // today: the usual use up to now
        }
        let top = max(1, (actual + usual).max() ?? 1)
        let today = Int(floor(now.timeIntervalSince(windowStart) / 86400))
        // Columns line up with the meters above: the label, then the bars where the meter bars start.
        return HStack(alignment: .center, spacing: 8) {
            Text("Days").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            if top <= 1 {
                // Nothing measured yet: seven empty boxes would say nothing.
                Text("Fills in as you use Claude Code").font(.system(size: 10)).foregroundStyle(PillView.quiet).fixedSize()
            } else {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<7, id: \.self) { i in
                    VStack(spacing: 2) {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.06))
                            if usual[i] > 0 {
                                RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.35), lineWidth: 1)
                                    .frame(height: max(2, 18 * usual[i] / top))
                            }
                            RoundedRectangle(cornerRadius: 2).fill(Mood.working.color.opacity(i > today ? 0.25 : 0.9))
                                .frame(height: actual[i] > 0 ? max(2, 18 * actual[i] / top) : 0)
                        }
                        .frame(height: 18)
                        .overlay(i == today ? RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.6), lineWidth: 1) : nil)
                        Text(windowStart.addingTimeInterval(Double(i) * 86400).formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 8.5, weight: .medium)).foregroundStyle(PillView.quiet)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(width: 168)
            }
            Spacer(minLength: 8)
            if let caption {
                Text(caption).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
        }
        .help((help.map { $0 + " " } ?? "") + "Bars: this Mac's use each day of the week; outlines: your usual day.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week by day on this Mac. " + (help ?? ""))
    }
}

/// A thin usage bar with a tick at the share of the window's time that has passed.
private struct UsageBar: View {
    let percent: Double
    let tint: Color
    let timeShare: Double?

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14)).frame(height: 5)
                Capsule().fill(tint).frame(width: max(5, w * min(max(percent, 0), 100) / 100), height: 5)
                if let t = timeShare {
                    Rectangle().fill(Color.white.opacity(0.75)).frame(width: 1.5, height: 9)
                        .offset(x: min(max(0, w * t - 0.75), w - 1.5))
                }
            }
            .frame(height: g.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel("\(Int(percent.rounded())) percent used")
    }
}

private struct ListScrollKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}