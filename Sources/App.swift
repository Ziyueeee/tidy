import SwiftUI
import Carbon

@MainActor final class Store: ObservableObject {
    static let storageKey = "writingConfiguration"
    @Published var config: Configuration {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(config),forKey:Self.storageKey)
            if oldValue.primary != config.primary || oldValue.actions.map(\.id) != config.actions.map(\.id)
                || oldValue.actions.map(\.name) != config.actions.map(\.name)
                || oldValue.actions.map(\.shortcut) != config.actions.map(\.shortcut) { changed() }
        }
    }
    let memory = MemoryStore()
    let recorder = ShortcutRecorder()
    @Published var conflicts = [String]()
    @Published var lastResult = ""
    var checkSlack: () -> Void = {}
    static let sample = "Could you chek this sentnce?"
    @Published var trusted = AXIsProcessTrusted()
    var changed: () -> Void = {}
    init() {
        config = UserDefaults.standard.data(forKey:Self.storageKey).flatMap { try? JSONDecoder().decode(Configuration.self,from:$0) } ?? .initial()
    }
    func erase() throws {
        memory.screen = false
        try memory.disconnect()
        for m in config.models { try Vault.set(m.id,"") }
        config = .initial()
    }
}

typealias Writer = Pipeline<Desktop>
@MainActor final class App: NSObject, NSApplicationDelegate {
    let store = Store()
    let keys = Hotkeys()
    lazy var writer = Writer(Desktop(),MemoryWriter(memory:store.memory))
    var status: NSStatusItem!
    var settings: NSWindow?
    var panel: NSPanel?
    var dismissal: Timer?
    var validation: Timer?
    var undo: (Writer.Snapshot,String)?
    var actionIDs = [UInt32:UUID]()
    var revision = UUID()
    var nextID: UInt32 = 1
    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        let mark = NSImage(named: "TidyTemplate")
        mark?.isTemplate = true
        mark?.size = NSSize(width: 18, height: 18)
        mark?.accessibilityDescription = "Tidy"
        status.button?.image = mark
        if mark == nil { status.button?.title = "Tidy" }
        status.button?.toolTip = "Tidy"
        store.recorder.registrationChanged = { [weak self] in self?.refresh() }
        store.recorder.available = { [weak self] value in
            guard let self else { return false }
            let probe = UInt32.max
            defer { self.keys.remove(probe) }
            return self.keys.register(probe,value)
        }
        keys.onPress = { [weak self] id in
            guard let self else { return }
            if id == 0 { self.writer.cancel() }
            else if let action = self.actionIDs[id] { self.run(action) }
        }
        store.checkSlack = { [weak self] in self?.checkSlack() }
        writer.forSelection = { [memory = store.memory] snapshot in
            MemoryWriter(memory:memory,selection:snapshot)
        }
        writer.update = { [weak self] state in self?.show(state) }
        store.changed = { [weak self] in
            DispatchQueue.main.async { self?.refresh() }
        }
        refresh()
        if !UserDefaults.standard.bool(forKey:"opened") || CommandLine.arguments.contains("--settings") {
            openSettings()
            UserDefaults.standard.set(true,forKey:"opened")
        }
    }
    private func installEditMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        main.addItem(withTitle:"Tidy",action:nil,keyEquivalent:"").submenu = appMenu
        appMenu.addItem(withTitle:"Quit Tidy",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit = NSMenu(title:"Edit")
        main.addItem(withTitle:"Edit",action:nil,keyEquivalent:"").submenu = edit
        for (title,key,selector) in [("Undo","z","undo:"),("Redo","Z","redo:"),("Cut","x","cut:"),("Copy","c","copy:"),("Paste","v","paste:"),("Select All","a","selectAll:")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        NSApp.mainMenu = main
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }
    func refresh() {
        for id in actionIDs.keys { keys.remove(id) }
        actionIDs.removeAll()
        var issues = [String]()
        let menu = NSMenu()
        let c = store.config
        let ordered = c.actions.filter { $0.id == c.primary } + c.actions.filter { $0.id != c.primary }
        for a in ordered {
            let id = nextID
            nextID += 1
            let item = menu.addItem(withTitle:a.name + (a.shortcut.isEmpty ? "" : "     " + a.shortcut),action:#selector(selected(_:)),keyEquivalent:"")
            item.target = self
            item.representedObject = a.id
            if a.id == c.primary { item.image = NSImage(systemSymbolName:"star.fill",accessibilityDescription:"Default") }
            if store.recorder.editing == nil && !a.shortcut.isEmpty {
                if keys.register(id,a.shortcut) { actionIDs[id] = a.id }
                else { issues.append("\(a.shortcut) unavailable for \(a.name). Choose another shortcut.") }
            }
        }
        if store.conflicts != issues { store.conflicts = issues }
        menu.addItem(.separator())
        if undo != nil { menu.addItem(withTitle:"Undo Last Replacement",action:#selector(restore),keyEquivalent:"").target = self }
        menu.addItem(withTitle:issues.isEmpty ? "Settings…" : "Settings…  ⚠ Shortcut conflict",action:#selector(openSettings),keyEquivalent:",").target = self
        menu.addItem(withTitle:"Quit Tidy",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        status.menu = menu
    }
    @objc func selected(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        DispatchQueue.main.async { self.run(id) }
    }
    func checkSlack() {
        guard let id = store.config.primary, let slack = NSRunningApplication.runningApplications(withBundleIdentifier: Desktop.slackID).first else {
            store.lastResult = "Open Slack and choose a default action first."
            return
        }
        writer.cancel()
        hide()
        let stamp = revision
        store.lastResult = "Checking Slack selection…"
        slack.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7) {
            guard stamp == self.revision else { return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == slack.processIdentifier else {
                self.show(.message("Slack must be in front. Select the sample and retry."))
                return
            }
            self.run(id, onlyInput: Store.sample)
        }
    }
    func run(_ id: UUID, onlyInput: String? = nil) {
        guard let a = store.config.actions.first(where:{$0.id == id}),
              let m = store.config.models.first(where:{$0.id == a.modelID}) else {
            writer.cancel()
            show(.message("Choose a model in Settings → Actions."))
            return
        }
        writer.start(a,m,onlyInput:onlyInput) {
            let key = try Vault.get(m.id)
            if try m.endpoint().host == "api.openai.com" && key.isEmpty { throw Problem("Add an API key in Settings → Models.") }
            return key
        }
    }
    @objc func openSettings() {
        if settings == nil {
            let w = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:620),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            w.title = "Tidy"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView:Preferences(store:store, reset:{
                self.writer.cancel()
                self.hide()
                self.undo = nil
                self.refresh()
            }))
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps:true)
        settings?.makeKeyAndOrderFront(nil)
    }
    func hide() {
        revision = UUID()
        keys.remove(0)
        validation?.invalidate()
        dismissal?.invalidate()
        panel?.orderOut(nil)
        panel = nil
    }
    @objc func restore() {
        guard let (expected,original) = undo else { return }
        writer.cancel()
        undo = nil
        refresh()
        if writer.safe(expected), writer.target.write(expected,original) {
            verifyRestore(expected,original)
        } else if writer.target.restoreAtCaret(expected,original) {
            verifyRestore(expected,original)
        } else {
            show(.preview(expected,original))
        }
    }
    func verifyRestore(_ before: Writer.Snapshot,_ original: String) {
        guard let restored = before.replacing(original) else { return }
        let stamp = revision
        DispatchQueue.main.asyncAfter(deadline:.now()+0.55) {
            guard self.revision == stamp else { return }
            if self.writer.target.confirms(restored) { self.show(.message("Restored")) }
            else { self.show(.unconfirmed(original)) }
        }
    }
    private func copyResult(_ text: String, stamp: UUID) {
        guard revision == stamp else { return }
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(text,forType:.string)
        show(.message(ok ? "Copied" : "Copy failed"))
    }
    func show(_ state: Writer.State) {
        hide()
        let stamp = revision
        let content: AnyView
        var delay = 0.0
        switch state {
        case .processing:
            store.lastResult = "Processing…"
            _ = keys.bind(0,UInt32(kVK_Escape),0)
            content = AnyView(HStack {
                ProgressView().controlSize(.small)
                Text("Processing…")
                Button("Cancel") { self.writer.cancel() }
            })
        case .message(let text):
            store.lastResult = text
            delay = text.count > 25 ? 6 : 2
            content = AnyView(Text(text).frame(maxWidth:360).fixedSize(horizontal:false,vertical:true))
        case .replaced(let next,let old):
            store.lastResult = "Replaced · verified in the editor"
            undo = (next,old)
            refresh()
            delay = 4
            content = AnyView(HStack {
                Label("Replaced",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                Button("Undo") { if stamp == self.revision { self.restore() } }
            })
        case .unconfirmed(let output):
            store.lastResult = "Edit not confirmed. Check the draft."
            delay = 6
            content = AnyView(HStack(spacing:12) {
                Label("Check the draft",systemImage:"info.circle")
                Button("Copy Result") { self.copyResult(output,stamp:stamp) }
            })
        case .preview(let s,let output):
            store.lastResult = writer.reason.isEmpty ? "Preview · waiting for confirmation" : writer.reason
            _ = keys.bind(0,UInt32(kVK_Escape),0)
            let check = Availability()
            func verify() {
                let allowed = self.writer.safe(s) && self.writer.target.writable(s.element)
                if allowed != check.enabled { check.enabled = allowed }
            }
            verify()
            validation = Timer.scheduledTimer(withTimeInterval:0.6,repeats:true) { _ in
                MainActor.assumeIsolated { if self.revision == stamp { verify() } }
            }
            content = AnyView(Comparison(check:check,reason:writer.reason,source:s.text,result:output,close:{
                guard self.revision == stamp else { return }
                self.store.lastResult = "Preview closed"
                self.hide()
            },cancel:{ self.writer.cancel() },copy:{
                self.copyResult(output,stamp:stamp)
            },apply:{
                guard self.revision == stamp else { return }
                self.hide()
                self.writer.apply(s,output)
            }))
        }
        // Use one silhouette for the fill, border and window shadow. A separate
        // behind-window material can leave a rectangular backdrop at the corners.
        let outline = RoundedRectangle(cornerRadius:16,style:.continuous)
        let view = NSHostingView(rootView:content.padding(16)
            .background(Color(nsColor:.windowBackgroundColor),in:outline)
            .overlay(outline.strokeBorder(.primary.opacity(0.10),lineWidth:0.5).allowsHitTesting(false))
            .clipShape(outline))
        let p = NSPanel(contentRect:NSRect(origin:.zero,size:view.fittingSize),styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        p.isFloatingPanel = true
        p.level = .floating
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.contentView = view
        if let screen = NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameTopLeftPoint(NSPoint(x:f.maxX-p.frame.width-18,y:f.maxY-18))
        }
        panel = p
        p.orderFrontRegardless()
        p.invalidateShadow()
        if delay > 0 {
            dismissal = Timer.scheduledTimer(withTimeInterval:delay,repeats:false) { _ in
                MainActor.assumeIsolated { if self.revision == stamp { self.hide() } }
            }
        }
    }
}
final class Availability: ObservableObject { @Published var enabled = false }
struct Comparison: View {
    @ObservedObject var check: Availability
    let reason: String
    let source: String
    let result: String
    let close: ()->Void
    let cancel: ()->Void
    let copy: ()->Void
    let apply: ()->Void
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Before").font(.headline).foregroundStyle(.secondary)
                Spacer()
                Button(action:close) {
                    Image(systemName:"xmark")
                        .font(.system(size:11,weight:.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width:24,height:24)
                        .background(.primary.opacity(0.07),in:Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .help("Close")
            }
            ScrollView { Text(source).frame(maxWidth:.infinity,alignment:.leading) }.frame(height:80)
            Divider()
            Text("After").font(.headline)
            ScrollView { Text(result).frame(maxWidth:.infinity,alignment:.leading) }.frame(height:130)
            if !reason.isEmpty { Text(reason).foregroundStyle(.secondary).font(.caption) }
            else if !check.enabled { Text("Can’t verify an editable selection. Copy to paste manually.").foregroundStyle(.secondary).font(.caption) }
            HStack {
                Button("Cancel",action:cancel)
                Spacer()
                Button("Copy",action:copy)
                Button("Replace",action:apply).buttonStyle(.borderedProminent).disabled(!check.enabled)
            }
        }.frame(width:400)
    }
}
#if !RECORDER_TEST
@main struct Launcher {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
