import AppKit
import Carbon.HIToolbox
import CoreAudio
import SwiftUI

/// The keyboard shortcut that opens the chat waiting longest. macOS hands Buddy this one key combination and
/// nothing else, so it needs no permission.
@MainActor
final class Shortcut: ObservableObject {
    struct Keys: Codable, Equatable {
        var code: UInt32, modifiers: UInt32, label: String
        /// Rarely used by other apps, and clear of VoiceOver's Control-Option.
        static let standard = Keys(code: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | shiftKey | cmdKey), label: "⌃⇧⌘B")
    }

    static let shared = Shortcut()
    var onPress: (() -> Void)?
    /// nil when it is turned off.
    @Published private(set) var keys: Keys?
    /// Another app already has it.
    @Published private(set) var taken = false
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let defaults = UserDefaults.standard

    init() {
        if defaults.bool(forKey: "shortcutOff") { keys = nil }
        else { keys = defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Keys.self, from: $0) } ?? .standard }
    }

    func set(_ new: Keys?) {
        keys = new
        defaults.set(new == nil, forKey: "shortcutOff")
        if let new, let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: "shortcut") }
        register()
    }

    func register() {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        taken = false
        guard let keys else { return }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { Shortcut.shared.onPress?() } }
                return noErr
            }, 1, &kind, nil, &handler)
        }
        let status = RegisterEventHotKey(keys.code, keys.modifiers, EventHotKeyID(signature: OSType(0x42554459), id: 1),
                                         GetApplicationEventTarget(), 0, &ref)
        taken = status != noErr
        if taken { Log.note("the keyboard shortcut is taken by another app (\(status))") }
    }

    /// The combination in a key press, or nil when it lacks Command, Control or Option.
    static func keys(from event: NSEvent) -> Keys? {
        let flags = event.modifierFlags
        var modifiers = 0, label = ""
        if flags.contains(.control) { modifiers |= controlKey; label += "⌃" }
        if flags.contains(.option) { modifiers |= optionKey; label += "⌥" }
        if flags.contains(.shift) { modifiers |= shiftKey; label += "⇧" }
        if flags.contains(.command) { modifiers |= cmdKey; label += "⌘" }
        guard !flags.isDisjoint(with: [.control, .option, .command]) else { return nil }
        let names = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                     kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        guard let key = names[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased(),
              key.unicodeScalars.allSatisfy({ $0.value > 32 && !(0xF700...0xF8FF).contains($0.value) }) else { return nil }
        return Keys(code: UInt32(event.keyCode), modifiers: UInt32(modifiers), label: label + key)
    }
}

/// Settings row: shows the shortcut, and takes a new one when clicked.
struct ShortcutRow: View {
    @ObservedObject var shortcut = Shortcut.shared
    @State private var monitor: Any?

    var body: some View {
        LabeledContent("Open the chat waiting longest") {
            HStack(spacing: 6) {
                Button(monitor != nil ? "Press the keys…" : shortcut.keys?.label ?? "Set Shortcut…") {
                    monitor == nil ? listen() : stop()
                }
                .accessibilityLabel(monitor != nil ? "Press the new shortcut, or Escape to cancel" : "Shortcut, \(shortcut.keys?.label ?? "none"). Change")
                if shortcut.keys != nil, monitor == nil { Button("Turn Off") { shortcut.set(nil) } }
            }
        }
        .onDisappear { stop() }
        if shortcut.taken {
            Text("Another app already uses this shortcut. Choose a different one.").font(.caption).foregroundStyle(.orange)
        }
    }

    private func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            if let keys = Shortcut.keys(from: event) { shortcut.set(keys); stop() } else { NSSound.beep() }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Whether some app is using the microphone. It reads one flag and never listens, so macOS asks for nothing.
enum Microphone {
    static var inUse: Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
