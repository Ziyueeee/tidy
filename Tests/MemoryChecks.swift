import AppKit

final class MockHipo: URLProtocol {
    static var fail = false
    static var updates = 0
    static var invalid = false
    static var methods = [String]()
    static var queries = [String]()
    static var modelMessage = ""
    static var scope = "read offline_access"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = Data()
        if let body = request.httpBody { data = body }
        else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating:0,count:4096)
            while true {
                let n = stream.read(&buffer,maxLength:buffer.count)
                if n <= 0 { break }
                data.append(contentsOf:buffer.prefix(n))
            }
        }
        let url = request.url!
        var headers = ["Content-Type":"application/json"]
        var status = 200
        var response:HipoJSON = [:]
        if url.host == "hipohipo.ai" {
            response = ["scope":Self.scope,"access_token":UUID().uuidString,"expires_in":3600]
        } else {
            let body = try! JSONSerialization.jsonObject(with:data) as! HipoJSON
            if url.host == "model.invalid" {
                let messages = body["messages"] as! [[String:String]]
                Self.modelMessage = messages.last!["content"]!
                precondition(!messages[0]["content"]!.contains("Style example"))
                precondition(request.value(forHTTPHeaderField:"Authorization") == nil)
                var reply = "Edited text"
                if let limit = body["max_tokens"] as? Int {
                    precondition(limit == 200 && Self.modelMessage.contains("Style example") && Self.modelMessage.contains("Keep casual"))
                    Self.updates += 1
                    reply = Self.invalid ? "invalid" : #"["Keep casual","Prefer short replies","Prefer short replies."]"#
                } else { precondition(messages[0]["content"]!.hasPrefix("Edit")) }
                response = ["choices":[["message":["content":reply]]],"usage":["prompt_tokens":210,"completion_tokens":9]]
            } else {
                precondition(url.host == "mcp.hipohipo.ai")
                let method = body["method"] as! String
                Self.methods.append(method)
                if method != "initialize" { precondition(request.value(forHTTPHeaderField:"Mcp-Session-Id") == "session") }
                if Self.fail { status = 503 }
                var result:HipoJSON = [:]
                switch method {
                case "initialize":
                    headers["Mcp-Session-Id"] = "session"
                    result = ["protocolVersion":"2025-06-18"]
                case "notifications/initialized": status = 202
                case "tools/list":
                    result = ["tools":[["name":"memory.search"],["name":"memory.write"],["name":"library_search"]]]
                case "tools/call":
                    let p = body["params"] as! HipoJSON
                    let args = p["arguments"] as! HipoJSON
                    Self.queries.append(args["query"] as! String)
                    if p["name"] as? String == "memory.search" {
                        if Self.queries.last!.contains("Slack tone") {
                        result = ["content":[["type":"text","text":#"{"memories":[{"text":"Style example"},{"text":"Style example."},{"text":"Style correction"}]}"#]]]
                        } else {
                            result = ["structuredContent":["memories":[["text":"Project context"],["text":"Unrelated topic"]]]]
                        }
                    } else {
                        precondition(p["name"] as? String == "library_search" && args["brainName"] as? String == "default")
                        result = ["structuredContent":["results":[["excerpt":"Project example"]]]]
                    }
                default: fatalError("Unexpected call")
                }
                response = ["jsonrpc":"2.0","id":body["id"] ?? 0,"result":result]
            }
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:headers)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:response))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct MemoryTests {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockHipo.self]
        let net = URLSession(configuration:config)
        let auth = HipoAuth(session:net)
        let state = HipoAuth.random()
        let url = HipoAuth.authorization(client:"test",state:state,verifier:HipoAuth.random())
        precondition(url.absoluteString.contains("scope=read%20offline_access") && !url.absoluteString.contains("scope=write"))
        let callback = URL(string:HipoAuth.redirect+"?state="+state+"&code=ok")!
        let code = try HipoAuth.code(callback,state:state)
        precondition(code == "ok" && (try? HipoAuth.code(callback,state:"wrong")) == nil)
        MockHipo.scope = "read write"
        do { _ = try await auth.exchange(client:"test",grant:[:]); fatalError() } catch {}
        MockHipo.scope = HipoAuth.scope
        let token = try await auth.exchange(client:"test",grant:[:])
        print("PASS authorization scope, state, write rejection")
        let name = UUID().uuidString
        let settings = UserDefaults(suiteName:name)!
        defer { settings.removePersistentDomain(forName:name) }
        var stored = try JSONEncoder().encode(token).base64EncodedString()
        settings.set(UUID().uuidString,forKey:"hipo.account")
        let model = Model(base:"https://model.invalid/v1")
        let action = Action(name:"Test",prompt:"Keep casual",modelID:model.id)
        let cfg = Configuration(models:[model],actions:[action],primary:action.id)
        func load() -> MemoryStore {
            MemoryStore(settings:settings,session:net,get:{id in id == model.id ? "" : stored},set:{_,s in stored=s})
        }
        let memory = load()
        let writer = MemoryWriter(memory:memory,chat:Chat(session:net))
        func run(_ text:String) async throws {
            let result = try await writer.run(model,key:"",prompt:"Edit",input:text)
            precondition(result == "Edited text")
        }
        try await run("draft")
        precondition(MockHipo.methods.isEmpty && MockHipo.modelMessage == "draft")
        memory.personal = true
        try await run("Atlas Workspace")
        precondition(MockHipo.methods.isEmpty && MockHipo.modelMessage == "Atlas Workspace")
        await memory.updateStyle(cfg)
        precondition(MockHipo.updates == 1 && MockHipo.queries.count == 1 && memory.styleNotice.contains("2 memories"))
        precondition(settings.string(forKey:"hipo.style") == "Prefer short replies")
        let reload = load()
        let cached = try await reload.retrieve("Atlas Workspace")
        precondition(cached == ["Writing style: Prefer short replies"])
        try await run("Atlas Workspace")
        precondition(MockHipo.modelMessage.contains("Prefer short replies") && MockHipo.queries.count == 1)
        MockHipo.invalid = true
        await memory.updateStyle(cfg)
        precondition(memory.styleNotice.contains("unchanged") && settings.string(forKey:"hipo.style") == "Prefer short replies")
        memory.project = true
        let before = MockHipo.methods.count
        for casual in ["np, sounds good!", "np, maybe after 1 hour?", "好的，谢谢！","Hey how are you?", "I'll check later", "好呀 那晚点？"] {
            try await run(casual)
            precondition(MockHipo.methods.count == before && MockHipo.modelMessage == casual && memory.status.contains("0 extra"))
        }
        print("PASS manual update only, dedup, prompt priority, persistent reuse, failed update, zero lookup greetings")
        try await run("Project " + String(repeating:"a",count:300))
        precondition(MockHipo.queries.count == 4 && MockHipo.queries[2] == MockHipo.queries[3])
        precondition(MockHipo.modelMessage.contains("Project context") && !MockHipo.modelMessage.contains("Unrelated topic"))
        precondition(MockHipo.queries.last!.count == 240 && MockHipo.modelMessage.contains("Project example"))
        precondition(MockHipo.updates == 2 && MockHipo.modelMessage.contains("Prefer short replies"))
        MockHipo.fail = true
        try await run("Project")
        precondition(MockHipo.modelMessage.contains("Prefer short replies") && memory.status.contains("incomplete"))
        MockHipo.fail = false
        memory.personal = false
        try await run("project")
        precondition(!MockHipo.modelMessage.contains("Prefer short replies") && MockHipo.queries.count == 6 && MockHipo.queries.last == "project")
        precondition(MockHipo.modelMessage.contains("Project context") && memory.usage.contains("210 input"))
        var reads = 0
        let nearby: @MainActor () async -> WindowExcerpt? = {
            reads += 1
            return WindowExcerpt(source:"Test",lines:["Could you walk us through the proposal today?"])
        }
        let draft = "maybe in an hour?"
        let disabled = try await memory.retrieve(draft,window:nearby)
        precondition(reads == 0 && disabled.isEmpty)
        memory.screen = true
        precondition(load().screen)
        let hello = try await memory.retrieve("np, thanks!",window:nearby)
        precondition(hello.isEmpty && reads == 0)
        let combined = try await memory.retrieve("Project",window:nearby)
        precondition(reads == 1 && combined.contains(where: { $0.hasPrefix("Nearby:") }))
        precondition(MockHipo.queries.suffix(2).allSatisfy { $0 == "Project" })
        precondition(WritingContext.cost(combined) <= 310)
        let countBefore = MockHipo.methods.count
        memory.project = false
        let contextOnly = try await memory.retrieve(draft,window:nearby)
        precondition(contextOnly.count == 1 && WritingContext.cost(contextOnly) <= 230 && MockHipo.methods.count == countBefore)
        print("PASS independent toggles, no context to Hipo, reported usage, short reply estimate",WritingContext.cost(contextOnly))
        do {
            _ = try await memory.retrieve(draft,window:{ memory.screen = false; return await nearby() })
            fatalError("late excerpt accepted")
        } catch {}
        memory.project = true
        print("PASS off by default, personal and project separation, context injection, read-only calls")
        MockHipo.fail = true
        try await run("project")
        precondition(MockHipo.modelMessage == "project" && memory.status.contains("prompt only"))
        try memory.disconnect()
        precondition(!memory.connected && !memory.personal && !memory.project && stored.isEmpty && settings.object(forKey:"hipo.style") == nil)
        memory.screen = true
        let noAccount = try await memory.retrieve(draft,window:nearby)
        precondition(noAccount == contextOnly)
        let question = "Can we review the draft today?"
        let doc = question + "\n" + draft
        let selection = Selection(pid:1,element:1,range:(doc as NSString).range(of:draft),text:draft,document:doc)
        precondition(WindowExcerpt.nearby(selection) == [question])
        let actualDraft = "np, maybe after 1 hour?"
        let editor = NSTextView(frame:NSRect(x:0,y:0,width:520,height:180))
        editor.string = "Can we review the draft together now?\n" + actualDraft
        editor.setSelectedRange((editor.string as NSString).range(of:actualDraft))
        let snap = Selection(pid:getpid(),element:1,range:editor.accessibilitySelectedTextRange(),text:editor.accessibilitySelectedText()!,document:editor.string)
        let actualNotes = try await memory.retrieve(actualDraft,window:{
            WindowExcerpt(source:"Editor",lines:WindowExcerpt.nearby(snap))
        })
        precondition(actualNotes == ["Nearby: Can we review the draft together now?"])
        let chat = Chat(session:net,references:actualNotes)
        _ = try await chat.run(model,key:"",prompt:"Edit",input:actualDraft)
        let sent = try JSONSerialization.jsonObject(with:Data(MockHipo.modelMessage.utf8)) as! HipoJSON
        precondition(sent["text"] as? String == actualDraft && sent["references"] as? [String] == actualNotes)
        print("PASS native NSTextView selection to mock API, extra token estimate",WritingContext.cost(actualNotes))
        let safe = WindowExcerpt.clean([draft,question,question,"password: example","验证码 111222","person@example.org","https://example.org"],excluding:draft)
        precondition(safe == [question])
        let sample = NSImage(size:NSSize(width:920,height:120))
        sample.lockFocus()
        NSColor.white.setFill()
        NSRect(origin:.zero,size:sample.size).fill()
        (question as NSString).draw(at:NSPoint(x:20,y:35),withAttributes:[.font:NSFont.systemFont(ofSize:44),.foregroundColor:NSColor.black])
        sample.unlockFocus()
        let image = sample.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        let read = try WindowExcerpt.recognize(image)
        precondition(read.joined().lowercased().contains("review"))
        print("PASS editor extraction, private text filter, actual Vision OCR on synthetic image, no-account screen")
        let event = Data("event: message\ndata: {\"id\":1,\"result\":{\"ok\":true}}\n\n".utf8)
        let decoded = try HipoClient.decode(event,id:1)
        precondition(decoded["ok"] as? Bool == true)
        let snippets = HipoClient.excerpts(["structuredContent":["items":[["text":"password: example"],["text":String(repeating:"a",count:600)],["text":"ok"],["text":"ignored"]]]])
        precondition(snippets.count == 3 && snippets[0].count == 320)
        let topic = WritingContext("Atlas Workspace 的交互要怎么改？")
        let matches = topic.select(style:"casual",memories:["Atlas Workspace example","atlas  workspace EXAMPLE","gardening"],documents:["Atlas layout","Workspace interaction","Atlas Workspace gestures"])
        precondition(matches.count == 5 && !matches.contains(where: { $0.contains("gardening") }))
        precondition(WritingContext("好的，谢谢！").terms.isEmpty)
        precondition(!WritingContext("首页交互方案").terms.isEmpty)
        precondition(WritingContext("Atlas").select(style:nil,memories:[],documents:["garden"]).isEmpty)
        let many = (1...12).map { "Atlas " + String($0) + String(repeating:" x",count:145) }
        let small = WritingContext("Atlas").select(style:nil,memories:many,documents:[])
        let large = WritingContext("Atlas Workspace design meeting gesture review").select(style:nil,memories:many,documents:[])
        precondition(small.count < large.count && WritingContext.cost(large) <= 700)
        precondition(WritingContext("ask Alice").shouldSearch && WritingContext("上次讨论的方案").shouldSearch)
        for input in ["Atlas", "Atlas Workspace 设计评审", "Atlas Workspace design meeting gesture review project launch deadline roadmap thread"] {
            let plan = WritingContext(input)
            let docs = (0..<12).map { "Atlas " + String($0) + String(repeating:"讨论",count:39) }
            let chosen = plan.select(style:"Keep it short",memories:many,documents:docs)
            precondition(WritingContext.cost(chosen) <= plan.budget && plan.budget <= 800)
            let screenLines = (1...5).map { "Meeting notes from " + String($0) + " about the project proposal" }
            let withScreen = plan.select(style:"Keep it short",memories:many,documents:docs,nearby:screenLines)
            let used = withScreen.filter { $0.hasPrefix("Nearby:") }
            precondition(!used.isEmpty && WritingContext.cost(used) - 105 <= 180 && WritingContext.cost(withScreen) <= plan.budget)
            print("PASS combined budget including window", WritingContext.cost(withScreen), "of", plan.budget)
            print("PASS estimated context",WritingContext.cost(chosen),"of",plan.budget)
        }
        print("PASS variable retrieval, bilingual topics, duplicate removal and relevance")
        print("PASS fallback, disconnect, SSE, limits and credential filter")
    }
}
