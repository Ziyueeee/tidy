import SwiftUI
import Carbon

@MainActor final class ShortcutRecorder: ObservableObject {
    @Published private(set) var editing: UUID?
    @Published private(set) var held = ""
    @Published private(set) var warning = ""
    var registrationChanged: () -> Void = {}
    var available: (String) -> Bool = { _ in false }
    private var monitor: Any?
    private weak var store: Store?

    func begin(_ id: UUID, store: Store) {
        guard editing == nil else { return }
        self.store = store
        editing = id
        registrationChanged()
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.flagsChanged,.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handle(event) == true }
            return consumed ? nil : event
        }
    }

    func stop() {
        guard editing != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editing = nil
        held = ""
        warning = ""
        store = nil
        registrationChanged()
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let id = editing, let store else { return false }
        switch event.type {
        case .flagsChanged:
            held = Hotkeys.symbols(event.modifierFlags)
            return false
        case .keyDown:
            if event.isARepeat { return true }
        default:
            stop()
            return false
        }
        let code = Int(event.keyCode)
        if code == kVK_Escape || code == kVK_Tab {
            stop()
            return code == kVK_Escape
        }
        do {
            let value = (code == kVK_Delete || code == kVK_ForwardDelete) ? "" :
                try Hotkeys.shortcut(code:code,flags:event.modifierFlags)
            guard let index = store.config.actions.firstIndex(where: { $0.id == id }) else {
                stop()
                return true
            }
            if !value.isEmpty {
                if let other = store.config.actions.first(where: { $0.id != id && $0.shortcut == value }) {
                    throw Problem("Already used by " + other.name + ".")
                }
                guard available(value) else { throw Problem("Shortcut unavailable. Try another.") }
            }
            if store.config.actions[index].shortcut != value {
                store.config.actions[index].shortcut = value
            }
            stop()
        } catch { warning = error.localizedDescription }
        return true
    }
}

struct ShortcutField: View {
    @ObservedObject var recorder: ShortcutRecorder
    let store: Store
    let action: Action
    var recording: Bool { recorder.editing == action.id }

    var body: some View {
        VStack(alignment:.trailing,spacing:4) {
            HStack(spacing:6) {
                Button {
                    recorder.begin(action.id,store:store)
                } label: {
                    HStack(spacing:10) {
                        Text(recording ? (recorder.held.isEmpty ? "Press shortcut…" : recorder.held + " …") :
                                (action.shortcut.isEmpty ? "Record shortcut" : action.shortcut))
                            .lineLimit(1)
                        if !recording { Image(systemName:"pencil").foregroundStyle(.secondary) }
                    }
                    .frame(minWidth:108,minHeight:20)
                    .padding(.horizontal,8).padding(.vertical,3)
                    .background(.background,in:RoundedRectangle(cornerRadius:6))
                    .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(recording ? Color.accentColor : Color.primary.opacity(0.16),lineWidth:recording ? 2 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit shortcut")
                .accessibilityValue(recording ? "Recording" : action.shortcut)
                .help("Record shortcut · Esc to cancel · Delete to clear")
                if !recording && !action.shortcut.isEmpty {
                    Button {
                        if let i = store.config.actions.firstIndex(where:{ $0.id == action.id }) {
                            store.config.actions[i].shortcut = ""
                        }
                    } label: {
                        Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary).frame(width:18,height:22)
                    }.buttonStyle(.plain).accessibilityLabel("Clear shortcut").help("Clear shortcut")
                }
            }
            if recording {
                Text(recorder.warning.isEmpty ? "Esc to cancel · Delete to clear" : recorder.warning)
                    .font(.caption).foregroundStyle(recorder.warning.isEmpty ? Color.secondary : Color.orange)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }
        .onDisappear { if recording { recorder.stop() } }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { _ in
            if recording { recorder.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.willCloseNotification)) { _ in
            if recording { recorder.stop() }
        }
    }
}
