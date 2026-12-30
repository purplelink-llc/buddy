import AppKit
import SwiftUI
import UserNotifications

/// Buddy's small Settings window (Settings under the open list, or right-click the pill).
struct SettingsView: View {
    @ObservedObject var store: Store
    @ObservedObject var ui: UIState
    /// Claude Code's signed-in account, read when exact usage is on.
    @State private var account: ClaudeAccount?
    @State private var checkedAccount = false
    @State private var confirmSignOut = false
    @State private var notificationsDenied = false
    @State private var confirmForget = false
    @State private var tab: Tab
    enum Tab { case general, usage, status }

    /// Opens on the tab with something to fix, else on General.
    init(store: Store, ui: UIState, tab: Tab? = nil) {
        self.store = store
        self.ui = ui
        _tab = State(initialValue: tab ?? (ui.hookHealth == .healthy ? .general : .status))
    }

    static let releasesURL = URL(string: "https://github.com/purplelink-llc/buddy/releases/latest")!

    var body: some View {
        // Re-read permission and connection state while the window is open, so a change made
        // in System Settings shows up without reopening it.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            // A segmented picker, not a TabView: macOS moves a TabView's tabs into the title bar and cut the last one to "Status…".
            VStack(spacing: 0) {
                Picker("Settings", selection: $tab) {
                    Text("General").tag(Tab.general)
                    Text("Usage").tag(Tab.usage)
                    Text("Status").tag(Tab.status)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                switch tab {
                case .general: Form {
                    Section {
                        Toggle("Open at login", isOn: Binding(get: { LoginItem.enabled }, set: { LoginItem.enabled = $0 }))
                        Toggle("Sound when a chat needs you", isOn: $store.soundForAttention)
                        Toggle("Sound when a chat finishes", isOn: $store.soundForDone)
                        Toggle("Quiet while the microphone is in use", isOn: $store.quietOnCalls)
                        Toggle("Hide chat details", isOn: $store.hideDetails)
                    } footer: {
                        Text("Quiet means no sounds, and the list doesn't open by itself. The dog still turns orange. Buddy checks whether the microphone is on and never listens. Hiding details replaces names, commands and answers with plain words, for when you share your screen.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section {
                        Toggle("Answer questions from Buddy", isOn: Binding(get: { ui.answers }, set: { ui.setAnswers($0) }))
                            .disabled(!ui.connected)
                        failureNote(.answers)
                    } footer: {
                        Text("When Claude asks a question, its choices appear in the list. You can still answer in the chat; the first answer counts. This changes one entry in ~/.claude/settings.json, with a backup beside it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section {
                        Toggle("Review permission requests from terminal chats", isOn: Binding(get: { ui.approvals }, set: { ui.setApprovals($0) }))
                            .disabled(!ui.connected)
                        failureNote(.approvals)
                    } footer: {
                        Text("Review… shows the whole command, then Deny or Allow once. Buddy never allows anything for later, and a request too long to show whole can only be allowed in the terminal. Chats in the Claude app are answered there. This changes one entry in ~/.claude/settings.json, with a backup beside it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Keyboard") { ShortcutRow() }
                    Section {
                        Toggle("Auto-continue chats paused by a usage limit", isOn: Binding(
                            get: { store.autoContinueOn },
                            set: { on in
                                store.autoContinueOn = on
                                if on, !Continuer.canType { Continuer.askToType() }
                            }))
                        Toggle("Keep the Mac awake until they continue", isOn: $store.keepAwakeOn)
                            .disabled(!store.autoContinueOn)
                    } header: {
                        Text("Usage limits")
                    } footer: {
                        Text("About a minute after the limit resets, Buddy types \"continue\" into each paused chat, up to three times. To leave one chat out, right-click it in the list. Buddy can't type into a locked Mac or unlock one. Keeping the Mac awake stops the display sleeping, and the Mac locking with it, while chats wait.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section {
                        Toggle("Retry chats when you're back online", isOn: $store.retryConnectionsOn)
                    } header: {
                        Text("Dropped connections")
                    } footer: {
                        Text("When the network drops mid-answer, Buddy presses Try again in that chat, at most three times.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("About") {
                        LabeledContent("Version", value: Self.version)
                        Toggle("Check for updates automatically", isOn: Binding(
                            get: { ui.automaticUpdates },
                            set: { on in ui.automaticUpdates = on; ui.setAutomaticUpdates?(on) }))
                        HStack {
                            Button("Check for Updates…") {
                                if let check = ui.checkForUpdates { check() } else { NSWorkspace.shared.open(Self.releasesURL) }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                case .usage: Form {
                    Section {
                        Toggle("Exact usage from Anthropic", isOn: $store.exactUsageOn)
                        if store.exactUsageOn, checkedAccount, let account {
                            LabeledContent("Account") {
                                HStack {
                                    Text(account.orgName.map { "\(account.email) · \($0)" } ?? account.email)
                                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    Menu("Change") {
                                        Button("Switch Account…") { signIn(switching: true) }
                                        Button("Sign Out…", role: .destructive) { confirmSignOut = true }
                                    }
                                    .fixedSize()
                                }
                            }
                        }
                        if let note = store.usage?.note {
                            HStack(alignment: .firstTextBaseline) {
                                if let read = store.usage?.asOf {
                                    TimelineView(.periodic(from: .now, by: 30)) { context in
                                        Text(note + " Showing " + StatusSummary.keptAge(read, now: context.date) + ".")
                                    }
                                    .font(.caption).foregroundStyle(.orange)
                                } else {
                                    Text(note).font(.caption).foregroundStyle(.orange)
                                }
                                Spacer(minLength: 8)
                                if store.usage?.needsSignIn == true {
                                    Button("Sign In…") { signIn(switching: false) }
                                        .help("Opens Terminal to run claude auth login, which finishes in your browser")
                                }
                            }
                        }
                    } header: {
                        Text("Session and week")
                    } footer: {
                        Text("Off: an estimate from your chats on this Mac, marked ≈. On: the exact session and weekly numbers from Anthropic, read with Claude Code's sign-in. Apart from the update check, Buddy uses the network for nothing else.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section {
                        LabeledContent("Your usual hours") {
                            if let data = store.habitData, data.learnedDays >= 21 {
                                Text("Learned from \(Int(data.learnedDays)) days on this Mac")
                            } else {
                                Text("Learning: \(Int(store.habitData?.learnedDays ?? 0)) of 21 days")
                            }
                        }
                        if let acc = store.habitData?.midWeekAccuracy {
                            Text("Mid-week forecasts were off by \(Int(acc.points.rounded())) points on average (\(acc.weeks) week\(acc.weeks == 1 ? "" : "s")).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Toggle("Warn me when the week will run out early", isOn: Binding(
                            get: { store.warnWeekEarly },
                            set: { on in
                                store.warnWeekEarly = on
                                if on { WeekWarning.requestPermission() }
                            }))
                            .disabled(!store.exactUsageOn)
                        Toggle("Warn me before my usual limit time", isOn: Binding(
                            get: { store.warnUsualLimit },
                            set: { on in
                                store.warnUsualLimit = on
                                if on { WeekWarning.requestPermission() }
                            }))
                        if store.usualLimitTimes.isEmpty {
                            Text("No usual limit time yet. Buddy needs to see the limit hit near the same time on three days in four weeks.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Your session limit usually hits around " + store.usualLimitTimes.map { LimitTimes.label($0) }.joined(separator: " and ") + ".")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if (store.warnWeekEarly || store.warnUsualLimit), notificationsDenied {
                            Text("Notifications are off for Buddy in System Settings > Notifications.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        Button("Forget My Usual Hours…") { confirmForget = true }
                            .disabled(store.habitData == nil)
                    } header: {
                        Text("Forecast and warnings")
                    } footer: {
                        Text("Buddy learns when you usually use Claude Code to forecast your week. What it learns stays in a small file on this Mac. The weekly warning comes at most once a week, when you are likely to run out more than a day early. The limit warning comes up to an hour before your usual limit time, once the session is 40% used.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .task(id: "\(store.warnWeekEarly)\(store.warnUsualLimit)") {
                        guard Bundle.main.bundleIdentifier != nil else { return }  // the demo tool is no app bundle
                        let settings = await UNUserNotificationCenter.current().notificationSettings()
                        notificationsDenied = settings.authorizationStatus == .denied
                    }
                }
                .formStyle(.grouped)
                case .status: Form {
                    statusSection
                }
                .formStyle(.grouped)
                }
            }
            .padding(.top, 10)
        }
        // A grouped Form scrolls, so it has no natural size of its own: give it a range and let
        // the window (resizable, size remembered) pick within it.
        .frame(minWidth: 400, idealWidth: 460, maxWidth: .infinity, minHeight: 280, idealHeight: 560, maxHeight: .infinity)
        .task(id: store.exactUsageOn) { await refreshAccount() }
        .onAppear { store.refreshChatFilesHealthInBackground() }
        .confirmationDialog("Sign Claude Code out on this Mac?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) {
                Task { @MainActor in
                    _ = await ClaudeAccount.signOut()
                    await refreshAccount()
                    store.onRefreshUsage?()
                }
            }
        } message: {
            Text("Buddy uses Claude Code's sign-in, so this also signs out claude in Terminal. The Claude app keeps its own sign-in.")
        }
        .confirmationDialog("Forget your usual hours?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { store.onForgetHabits?() }
        } message: {
            Text("Buddy deletes what it learned on this Mac. The weekly forecast needs about three weeks to learn it again.")
        }
        .onAppear { ui.refreshConnection() }
    }

    /// Plain-words health of the pieces Buddy depends on; wording lives in StatusSummary.
    private var statusSection: some View {
        let summary = StatusSummary.build(
            hookHealth: ui.hookHealth, appVersion: Self.shortVersion,
            lastEvent: store.lastEventAt, now: Date(),
            accessibilityGranted: Continuer.canType,
            exactUsageOn: store.exactUsageOn, usage: store.usage)
        return Section {
            if store.chatTitlesUnavailable {
                Text("Chat titles unavailable: the Claude app changed its files").foregroundStyle(Color.orange)
            }
            ForEach(summary.rows, id: \.label) { row in
                LabeledContent(row.label) {
                    HStack {
                        Text(row.value)
                            .foregroundStyle(row.tone == .attention ? Color.orange : row.tone == .good ? Color.green : Color.secondary)
                            .multilineTextAlignment(.trailing)
                        if row.label == "Hook" {
                            if ui.hookHealth.needsRepair {
                                Button(ui.hookHealth == .binaryStale ? "Update" : "Repair") { ui.connect() }
                            }
                            Button(ui.connected ? "Disconnect" : "Connect") {
                                ui.connected ? ui.disconnect() : ui.connect()
                            }
                        }
                        if row.label == "Accessibility", summary.offersAccessibilitySettings {
                            Button("Open Privacy Settings") { Self.openAccessibilitySettings() }
                        }
                    }
                }
                if row.label == "Hook" { failureNote(.connect, .disconnect) }
            }
            HStack {
                Button("Reveal Log") { Self.revealLog() }
                Button("Copy Diagnostics") { Self.copyDiagnostics(ui: ui, store: store) }
            }
        } footer: {
            Text("The hook is a small program Claude Code runs to tell Buddy what each chat is doing. Accessibility lets Buddy type \"continue\" or press Try again in the Claude app. Everything else works without Accessibility.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Why the last change from one of these controls failed, under the control.
    @ViewBuilder private func failureNote(_ controls: HookConnection.Control...) -> some View {
        if let failure = ui.setupFailure, controls.contains(failure.control) {
            Text(failure.message)
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    static func copyDiagnostics(ui: UIState, store: Store) {
        let info = Bundle.main.infoDictionary
        #if arch(arm64)
        let arch = "Apple silicon (arm64)"
        #else
        let arch = "Intel (x86_64)"
        #endif
        let text = StatusSummary.diagnostics(
            hookHealth: ui.hookHealth, appVersion: shortVersion, appBuild: info?["CFBundleVersion"] as? String ?? "?",
            lastEvent: store.lastEventAt, now: Date(), accessibilityGranted: Continuer.canType,
            exactUsageOn: store.exactUsageOn, usage: store.usage,
            chatTitlesUnavailable: store.chatTitlesUnavailable,
            macOS: StatusSummary.macOSLine(ProcessInfo.processInfo.operatingSystemVersion), arch: arch,
            lastContinue: Continuer.lastOutcome)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func revealLog() {
        if FileManager.default.fileExists(atPath: Log.fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL])
        } else {
            NSWorkspace.shared.open(Log.fileURL.deletingLastPathComponent())
        }
    }

    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// Runs the sign-in, then checks again every few seconds for up to five minutes so the
    /// note clears as soon as Claude Code has saved the new sign-in.
    private func signIn(switching: Bool) {
        let before = account
        ExactUsage.openSignIn(switching: switching)
        Task { @MainActor in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(5))
                guard store.exactUsageOn else { return }
                await refreshAccount()
                store.onRefreshUsage?()
                // Done once a (different) account is signed in and usage reads.
                if account != nil, account != before || !switching, store.usage?.needsSignIn != true { return }
            }
        }
    }

    private func refreshAccount() async {
        guard store.exactUsageOn else { checkedAccount = false; return }
        account = await ClaudeAccount.current()
        checkedAccount = true
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
