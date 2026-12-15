import AppKit
import Carbon
import Security

enum Vault {
    static func query(_ id: UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"local.tidy.writer", kSecAttrAccount as String:id.uuidString]
    }
    static func check(_ code: OSStatus) throws {
        if code != errSecSuccess && code != errSecItemNotFound { throw Problem("Keychain error \(code). Unlock your login keychain and retry.") }
    }
    static func get(_ id: UUID) throws -> String {
        var q = query(id)
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        try check(SecItemCopyMatching(q as CFDictionary,&value))
        return (value as? Data).flatMap { String(data:$0,encoding:.utf8) } ?? ""
    }
    static func set(_ id: UUID, _ key: String) throws {
        var q = query(id)
        if key.isEmpty { try check(SecItemDelete(q as CFDictionary)); return }
        let data = [kSecValueData as String:Data(key.utf8)]
        let status = SecItemUpdate(q as CFDictionary,data as CFDictionary)
        if status == errSecItemNotFound {
            q.merge(data) { _,v in v }
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(q as CFDictionary,nil))
        } else { try check(status) }
    }
}
func readable(_ role: String, _ subrole: String, protected: Bool) -> Bool {
    !protected && !subrole.lowercased().contains("secure") && ["AXTextArea","AXTextField","AXComboBox"].contains(role)
}
@MainActor struct Desktop: Target {
    typealias Element = AXUIElement
    func value(_ el: Element, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el,key as CFString,&result) == .success else { return nil }
        return result
    }
    static let slackID = "com.tinyspeck.slackmacgap"
    func confirms(_ expected: Selection<Element>) -> Bool {
        guard let current = try? read(allowCaret:true, expected:expected, checkingValue:true),
              let doc = current.document, let after = expected.document else { return false }
        return doc.utf16.elementsEqual(after.utf16)
    }
    func read() throws -> Selection<Element> { try read(allowCaret:false) }
    func recheck(_ expected: Selection<Element>) throws -> Selection<Element> {
        try read(allowCaret:false,expected:expected)
    }
    func read(allowCaret: Bool, expected: Selection<Element>? = nil, checkingValue: Bool = false) throws -> Selection<Element> {
        guard AXIsProcessTrusted() else { throw Problem("Allow Tidy in System Settings → Privacy & Security → Accessibility.") }
        guard let app = NSWorkspace.shared.frontmostApplication else { throw Problem("Focus an editor first.") }
        let pid = app.processIdentifier
        let changed = Problem("The active editor changed.")
        if let expected, expected.pid != pid { throw changed }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.25)
        if app.bundleIdentifier == Self.slackID && expected == nil && value(root,"AXManualAccessibility") as? Bool != true {
            AXUIElementSetAttributeValue(root,"AXManualAccessibility" as CFString,kCFBooleanTrue)
        }
        guard let raw = value(root,"AXFocusedUIElement"), CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            throw Problem("Cannot access the focused editor. Reselect the text and retry.")
        }
        let el = raw as! AXUIElement
        if let expected, expected.element != el { throw changed }
        var owner: pid_t = 0
        let role = value(el,"AXRole") as? String ?? ""
        let sub = value(el,"AXSubrole") as? String ?? ""
        guard AXUIElementGetPid(el,&owner) == .success, owner == pid,
              readable(role,sub,protected:value(el,"AXProtectedContent") as? Bool == true),
              value(el,"AXEnabled") as? Bool != false, value(el,"AXFocused") as? Bool != false else {
            throw Problem("Protected or unsupported field. Select text in a message editor.")
        }
        var range: NSRange?
        if let r = value(el,"AXSelectedTextRange"), CFGetTypeID(r) == AXValueGetTypeID() {
            var span = CFRange()
            if AXValueGetValue(r as! AXValue,.cfRange,&span), span.location >= 0, span.length >= 0 {
                range = NSRange(location:span.location,length:span.length)
            }
        }
        let window = value(root,"AXFocusedWindow")
        let title = window.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? value($0 as! AXUIElement,"AXTitle") as? String : nil }
        if let expected {
            guard expected.windowTitle == title, checkingValue || range == expected.range ||
                  (allowCaret && range?.length == 0) else { throw changed }
        }
        let doc = value(el,"AXValue") as? String
        var text = value(el,"AXSelectedText") as? String
        if text == nil, let doc, let r = range, r.location <= doc.utf16.count, r.length <= doc.utf16.count-r.location {
            text = (doc as NSString).substring(with:r)
        }
        if checkingValue { text = "" }
        guard let text, allowCaret || (!text.isEmpty && range?.length != 0) else { throw Problem("Select text first. If already selected, try a supported editor.") }
        return Selection(pid:pid,element:el,range:range,text:text,document:doc,windowTitle:title)
    }
    func writable(_ el: Element) -> Bool {
        var pid: pid_t = 0
        if AXUIElementGetPid(el,&pid) == .success, NSRunningApplication(processIdentifier:pid)?.bundleIdentifier == Self.slackID {
            return value(el,"AXRole") as? String == "AXTextArea"
        }
        var flag = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(el,"AXSelectedText" as CFString,&flag) == .success && flag.boolValue
    }
    func write(_ original: Selection<Element>, _ output: String) -> Bool {
        guard writable(original.element), NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid else { return false }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.slackID {
            return pasteInSlack(original, output)
        }
        return AXUIElementSetAttributeValue(original.element,"AXSelectedText" as CFString,output as CFString) == .success
    }
}

final class Hotkeys {
    static let letters = Array("ASDFHGZXCVBQWERTY123465=97-80]OU[IP")
    static let codes = [0,1,2,3,4,5,6,7,8,9,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35]
    static let keys = Dictionary(uniqueKeysWithValues:zip(letters,codes)).merging(["J":38,"K":40,"L":37,"N":45,"M":46]) { a,_ in a }
    static let keyNames: [Int:String] = {
        var names = Dictionary(uniqueKeysWithValues: keys.map { ($1,String($0)) })
        names.merge([36:"↩",39:"'",41:";",42:"\\",43:",",44:"/",47:".",49:"Space",50:"`",
                     115:"Home",116:"Page Up",119:"End",121:"Page Down",
                     123:"←",124:"→",125:"↓",126:"↑"]) { _, new in new }
        for (i,code) in [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90].enumerated() {
            names[code] = "F" + String(i+1)
        }
        return names
    }()
    // Preserve the modifier ordering used by existing saved actions.
    static let modifiers: [(NSEvent.ModifierFlags,String,Int)] = [
        (.control,"⌃",controlKey), (.command,"⌘",cmdKey),
        (.option,"⌥",optionKey), (.shift,"⇧",shiftKey)
    ]
    static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
        modifiers.filter { flags.contains($0.0) }.map { $0.1 }.joined()
    }
    static func shortcut(code: Int, flags: NSEvent.ModifierFlags) throws -> String {
        guard let key = keyNames[code] else { throw Problem("Choose another key.") }
        let prefix = symbols(flags)
        if flags.intersection([.command,.control,.option]).isEmpty && !(key.hasPrefix("F") && key.count > 1) {
            throw Problem("Include ⌘, ⌃ or ⌥.")
        }
        if prefix == "⌘" && ["A","C","V","X","Z","Q","W","H","M","S","P","N","O",",","Space"].contains(key) {
            throw Problem("Common Mac shortcut. Add a modifier.")
        }
        return prefix + key
    }
    static func binding(_ shortcut: String) -> (UInt32,UInt32)? {
        var key = shortcut
        var mask = 0
        for (_,symbol,bit) in modifiers where key.hasPrefix(symbol) {
            mask |= bit
            key.removeFirst()
        }
        guard let code = keyNames.first(where: { $0.value == key })?.key,
              mask != 0 || (key.hasPrefix("F") && key.count > 1) else { return nil }
        return (UInt32(code),UInt32(mask))
    }
    static let signature: UInt32 = 0x54494459
    var entries = [UInt32:EventHotKeyRef]()
    var handler: EventHandlerRef?
    var onPress: (UInt32)->Void = { _ in }
    init() {
        var event = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _,event,ptr in
            guard let ptr, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&id)
            guard status == noErr, id.signature == Hotkeys.signature else { return OSStatus(eventNotHandledErr) }
            Unmanaged<Hotkeys>.fromOpaque(ptr).takeUnretainedValue().onPress(id.id)
            return noErr
        },1,&event,Unmanaged.passUnretained(self).toOpaque(),&handler)
    }
    func remove(_ id: UInt32) {
        if let ref = entries.removeValue(forKey:id) { UnregisterEventHotKey(ref) }
    }
    func register(_ id: UInt32, _ shortcut: String) -> Bool {
        remove(id)
        guard let (code,mods) = Self.binding(shortcut) else { return false }
        return bind(id,code,mods)
    }
    func bind(_ id: UInt32, _ code: UInt32, _ mods: UInt32) -> Bool {
        var ref: EventHotKeyRef?
        guard handler != nil, RegisterEventHotKey(code,mods,EventHotKeyID(signature:Self.signature,id:id),GetApplicationEventTarget(),UInt32(kEventHotKeyExclusive),&ref) == noErr, let ref else { return false }
        entries[id] = ref
        return true
    }
}

extension Desktop {
    func restoreAtCaret(_ expected: Selection<Element>, _ original: String) -> Bool {
        guard expected.verified, let range = expected.range, writable(expected.element),
              let current = try? read(allowCaret:true,expected:expected), current.pid == expected.pid, current.element == expected.element, current.windowTitle == expected.windowTitle,
              current.range == NSRange(location:NSMaxRange(range),length:0),
              let doc = current.document, let expectedDoc = expected.document, doc.utf16.elementsEqual(expectedDoc.utf16) else { return false }
        var r = CFRange(location:range.location,length:range.length)
        guard let ax = AXValueCreate(.cfRange,&r),
              AXUIElementSetAttributeValue(expected.element,"AXSelectedTextRange" as CFString,ax) == .success,
              let selected = try? recheck(expected), selected == expected, selected.verified,
              selected.document?.utf16.elementsEqual(doc.utf16) == true else { return false }
        return write(expected,original)
    }
}

// Slack's rich text composer needs a native editing command so its internal
// document and the visible draft stay in sync. Never synthesize Return or Cmd+V.
extension Desktop {
    private func pasteItem(pid: pid_t) -> Element? {
        let app = AXUIElementCreateApplication(pid)
        guard let bar = value(app,"AXMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        func children(_ node: Element) -> [Element] { value(node,"AXChildren") as? [Element] ?? [] }
        for item in children(bar as! AXUIElement) {
            guard let title = value(item,"AXTitle") as? String,
                  ["Edit","编辑","編輯"].contains(title.trimmed), let menu = children(item).first else { continue }
            return children(menu).first { entry in
                guard let label = value(entry,"AXTitle") as? String,
                      ["Paste","粘贴","黏贴","貼上","粘貼"].contains(label.trimmed) else { return false }
                return value(entry,"AXIdentifier") as? String == "paste:" ||
                    ((value(entry,"AXMenuItemCmdChar") as? String)?.lowercased() == "v" &&
                    value(entry,"AXMenuItemCmdModifiers") as? Int == 0)
            }
        }
        return nil
    }

    private func pasteInSlack(_ s: Selection<Element>, _ output: String) -> Bool {
        guard let paste = pasteItem(pid:s.pid), let before = s.document, s.verified else { return false }
        func unchanged() -> Bool {
            guard let now = try? recheck(s), now == s, now.verified,
                  let doc = now.document, doc.utf16.elementsEqual(before.utf16),
                  let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleIdentifier == Self.slackID, app.processIdentifier == s.pid else { return false }
            return true
        }
        guard unchanged(), let lease = PasteLease(board:.general) else { return false }
        return lease.perform(output) {
            guard value(paste,"AXEnabled") as? Bool == true, unchanged(), lease.stillOwned else { return false }
            return AXUIElementPerformAction(paste,kAXPressAction as CFString) == .success
        }
    }
}

@MainActor final class PasteLease {
    private let board: NSPasteboard
    private var snapshot = [NSPasteboardItem]()
    private let start: Int
    private var owned: Int?
    var stillOwned: Bool { owned == board.changeCount }
    init?(board: NSPasteboard) {
        self.board = board
        start = board.changeCount
        var bytes = 0
        let items = board.pasteboardItems ?? []
        if items.isEmpty && !(board.types ?? []).isEmpty { return nil }
        for old in items {
            let copy = NSPasteboardItem()
            guard !old.types.isEmpty else { return nil }
            for type in old.types {
                guard !type.rawValue.lowercased().contains("concealed"),
                      !type.rawValue.lowercased().contains("transient") else { return nil }
                guard let data = old.data(forType:type) else {
                    // AppKit may advertise a synthesized UTF-16 flavor with no bytes.
                    if type.rawValue == "public.utf16-external-plain-text", old.data(forType:.string) != nil { continue }
                    return nil
                }
                bytes += data.count
                guard bytes <= 8_000_000, copy.setData(data,forType:type) else { return nil }
            }
            snapshot.append(copy)
        }
    }
    func perform(_ output: String, command: () -> Bool) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(output,forType:.string),
              item.setData(Data(),forType:.init("org.nspasteboard.TransientType")),
              board.changeCount == start else { return false }
        owned = board.clearContents()
        guard stillOwned, board.writeObjects([item]) else { restore(); return false }
        guard board.pasteboardItems?.first?.string(forType:.string) == output,
              board.types?.contains(.init("org.nspasteboard.TransientType")) == true else { return false }
        owned = board.changeCount
        guard command() else { restore(); return false }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) { self.restore() }
        return true
    }
    func restore() {
        guard stillOwned else { return }
        owned = nil
        let cleared = board.clearContents()
        if !snapshot.isEmpty && board.changeCount == cleared { board.writeObjects(snapshot) }
    }
}
