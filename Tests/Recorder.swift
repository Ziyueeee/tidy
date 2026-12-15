import AppKit
import Carbon

@main @MainActor struct RecorderTests {
    static func main() {
        _ = NSApplication.shared
        let store = Store()
        let keys = Hotkeys()
        let recorder = store.recorder
        let first = store.config.actions[0].id
        let second = store.config.actions[1].id
        recorder.available = { value in
            defer { keys.remove(99) }
            return keys.register(99,value)
        }
        func send(_ code:Int, _ flags:NSEvent.ModifierFlags = [], type:NSEvent.EventType = .keyDown) {
            let event = NSEvent.keyEvent(with:type,location:.zero,modifierFlags:flags,timestamp:0,windowNumber:0,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:UInt16(code))!
            _ = recorder.handle(event)
        }
        recorder.begin(second,store:store)
        send(kVK_Command,[.command,.shift],type:.flagsChanged)
        precondition(recorder.held == "⌘⇧")
        send(kVK_ANSI_E,[.command,.shift])
        precondition(recorder.editing == second && recorder.warning.contains("Polish English"))
        send(kVK_Escape)
        precondition(recorder.editing == nil && store.config.actions[1].shortcut.isEmpty)
        recorder.begin(first,store:store)
        send(kVK_ANSI_J)
        precondition(!recorder.warning.isEmpty && store.config.actions[0].shortcut == "⌘⇧E")
        send(kVK_ANSI_C,[.command])
        precondition(!recorder.warning.isEmpty && recorder.editing == first)
        precondition(keys.register(3,"⌃⌘⌥9"))
        send(kVK_ANSI_9,[.command,.option,.control])
        precondition(recorder.warning.contains("unavailable") && store.config.actions[0].shortcut == "⌘⇧E")
        keys.remove(3)
        send(kVK_ANSI_9,[.command,.option,.control])
        precondition(recorder.editing == nil && store.config.actions[0].shortcut == "⌃⌘⌥9")
        precondition(Store().config.actions[0].shortcut == "⌃⌘⌥9")
        recorder.begin(first,store:store)
        send(kVK_Delete)
        precondition(store.config.actions[0].shortcut.isEmpty && recorder.editing == nil)
        recorder.begin(first,store:store)
        send(kVK_Tab)
        precondition(recorder.editing == nil)
        for combo in ["⌘⇧E","⌘⌥Z","⌃⌥9","⌃⇧Q","⌃⌘X","F12","⌃⌘⌥⇧Space","⌘⇧→"] {
            precondition(Hotkeys.binding(combo) != nil)
        }
        print("PASS recording, modifier feedback, duplicate, Escape, plain key, common shortcut, Carbon conflict, register, reload, Delete, Tab, saved formats")
    }
}
