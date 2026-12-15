import AppKit
import Carbon

@MainActor final class EditorTarget: Target {
    let editor = NSTextView(frame:NSRect(x:0,y:0,width:460,height:180))
    func read() throws -> Selection<Int> {
        guard let text = editor.accessibilitySelectedText() else { throw Problem("Select text first.") }
        return Selection(pid:getpid(),element:1,range:editor.accessibilitySelectedTextRange(),text:text,document:editor.string)
    }
    func write(_ original: Selection<Int>, _ output: String) -> Bool {
        editor.setAccessibilitySelectedText(output)
        return editor.string == original.replacing(output)?.document
    }
}

@main @MainActor final class Native: NSObject, NSApplicationDelegate {
    let target = EditorTarget()
    let keys = Hotkeys()
    let config = Model(name:"Loopback",base:"http://127.0.0.1:18367/v1",model:"tidy-test")
    let action = Action(name:"Test",prompt:"Test translation")
    lazy var writer = Pipeline(target,Chat())
    var window: NSWindow!
    var count = 0
    var start = Date()
    var trigger = Date()
    var longest = 0.0
    var clipboard = 0
    let source = "这个 CTA\nhow this works?"
    func prepare() {
        target.editor.string = "😀 " + source + " End"
        target.editor.setSelectedRange(NSRange(location:3,length:source.utf16.count))
    }
    func run() {
        trigger = Date()
        writer.start(action,config,key:{""})
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect:target.editor.frame,styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title = "Tidy Native Check · ⌃⌥9"
        window.contentView = target.editor
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        window.makeFirstResponder(target.editor)
        prepare()
        clipboard = NSPasteboard.general.changeCount
        writer.update = { [self] state in
            switch state {
            case .processing: break
            case .message(let error): print("FAILED",error); exit(2)
            case .preview, .unconfirmed: print("FAILED preview",target.editor.string); exit(3)
            case .replaced(let next,let old):
                precondition(target.editor.string == "😀 How does this CTA work?\nLooks good. End")
                target.editor.setSelectedRange(next.range!)
                precondition(writer.safe(next) && target.write(next,old))
                precondition(target.editor.string == "😀 " + source + " End")
                longest = max(longest,-trigger.timeIntervalSinceNow)
                count += 1
                if count == 20 {
                    print("PASS 20 native NSTextView AX writes + verified undo, HTTP included. Total ms:", -start.timeIntervalSinceNow*1000, "max ms:",longest*1000,"clipboard unchanged:",clipboard == NSPasteboard.general.changeCount)
                    exit(0)
                }
                DispatchQueue.main.async { self.prepare(); self.run() }
            }
        }
        keys.onPress = { [self] _ in
            if count == 0 { print("PASS Carbon shortcut delivered"); start = Date(); run() }
        }
        precondition(keys.register(1,"⌃⌥9"))
        print("Registered ⌃⌥9")
        if CommandLine.arguments.contains("--check-conflict") {
            guard !keys.register(2,"⌘⇧E") else { print("FAIL default shortcut is free"); exit(4) }
            print("PASS default shortcut already registered")
        }
        if CommandLine.arguments.contains("--auto") { start = Date(); run() }
    }
    static func main() {
        let delegate = Native()
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
