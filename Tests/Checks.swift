import AppKit

typealias Sample = Selection<String>
let original = Sample(pid:42,element:"composer",range:NSRange(location:2,length:5),text:"中\nCTA",document:"😀中\nCTA!")
@MainActor final class FakeTarget: Target {
    var selection = original
    var writes = [String]()
    var secure = false
    var writable = true
    var ignoreWrite = false
    var clipboard = "old"
    func read() throws -> Sample {
        guard readable("AXTextField",secure ? "AXSecureTextField" : "",protected:false) else { throw Problem("Protected") }
        return selection
    }
    func write(_ s: Sample, _ out: String) -> Bool {
        guard writable else { return false }
        precondition(s == selection)
        writes.append(out)
        if !ignoreWrite { selection = s.replacing(out)! }
        return true
    }
}
actor Deferred: Provider {
    var waiting = [CheckedContinuation<String,Error>]()
    func run(_ model: Model, key: String, prompt: String, input: String) async throws -> String {
        precondition(input == original.text)
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }
    func wait(_ count: Int = 1) async {
        while waiting.count < count { await Task.yield() }
    }
    func respond(_ value: String, index: Int = 0) { waiting.remove(at:index).resume(returning:value) }
    func fail() { waiting.removeFirst().resume(throwing:URLError(.timedOut)) }
}
final class Offline: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self,didFailWithError:URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
@main struct Tests {
    static var total = 0
    static func check(_ ok: Bool,_ label: String) {
        precondition(ok,label)
        total += 1
        print("PASS",label)
    }
    @MainActor static func main() async throws {
        var config = Configuration.initial()
        config.actions[0].prompt = "Translate"
        let m = Model(name:"local",base:"http://127.0.0.1:11434/v1/",model:"example")
        config.models = [m]
        config.actions[0].modelID = m.id
        let data = try JSONEncoder().encode(config)
        check(try JSONDecoder().decode(Configuration.self,from:data) == config,"settings round trip")
        let r = try Chat().request(m,key:"",prompt:"Translate",input:original.text)
        let object = try JSONSerialization.jsonObject(with:r.httpBody!) as! [String:Any]
        let messages = object["messages"] as! [[String:String]]
        check(r.url?.absoluteString == "http://127.0.0.1:11434/v1/chat/completions" && r.httpMethod == "POST" && r.value(forHTTPHeaderField:"Authorization") == nil,"local custom endpoint")
        check(object.count == 2 && object["model"] as? String == m.model && messages.count == 2 && messages[0]["role"] == "system" && messages[0]["content"]!.hasPrefix("Translate") && messages[1] == ["role":"user","content":original.text],"minimal model payload, isolated input")
        check((try? Model(base:"http://example.com").endpoint()) == nil,"reject remote HTTP")
        let response = #"{"choices":[{"message":{"content":"Hi\nCTA"}}]}"#
        check(try Chat.validate(Data(response.utf8),200) == "Hi\nCTA","multiline response")
        for bad in ["", "null", "{}", "[]", #"{"choices":[{"message":{"content":"  \n "}}]}"#, #"{"choices":[{"finish_reason":"length","message":{"content":"partial"}}]}"#] {
            check((try? Chat.validate(Data(bad.utf8),200)) == nil,"reject malformed, empty or truncated")
        }
        for status in [301,400,401,402,403,404,422,429,500] {
            check((try? Chat.validate(Data(response.utf8),status)) == nil,"reject HTTP \(status)")
        }
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [Offline.self]
        do {
            _ = try await Chat(session:URLSession(configuration:session)).run(m,key:"",prompt:"test",input:"Hello")
            fatalError("Expected failure")
        } catch { check(error.localizedDescription.contains("Connection failed"),"offline") }
        check(!readable("AXTextField","",protected:true),"protected field")
        check(original.verified && original.replacing("Hey")?.document == "😀Hey!","UTF16 offsets")
        check(Hotkeys.keys["E"] == 14 && Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").isSubset(of:Hotkeys.keys.keys),"shortcut coverage")
        let fake = FakeTarget()
        let backend = Deferred()
        let pipeline = Pipeline(fake,backend)
        var state = ""
        pipeline.update = {
            switch $0 {
            case .unconfirmed(let output): state = "unconfirmed " + output
            case .preview: state = "preview"
            case .replaced: state = "done"
            case .message(let s): state = s
            case .processing: state = "busy"
            }
        }
        func start(_ preview: Bool = false) {
            var a = config.actions[0]
            a.preview = preview
            pipeline.start(a,m,key:{""})
        }
        func finish() async { while state == "busy" { await Task.yield() } }
        fake.secure = true
        start()
        check(state == "Protected","secure capture denied")
        fake.secure = false
        fake.selection = Sample(pid:42,element:"composer",range:nil,text:"",document:nil)
        start()
        check(state.contains("Select"),"empty selection")
        fake.selection = original
        for value in ["", " \n ", original.text] {
            start()
            await backend.wait()
            await backend.respond(value)
            await finish()
            check(fake.writes.isEmpty && (value == original.text ? state == "No changes needed" : state.contains("Empty")),"no-op output")
        }
        start()
        await backend.wait()
        await backend.fail()
        await finish()
        check(fake.writes.isEmpty && state.hasPrefix("Failed"),"timeout")
        for (label,selection) in [
            ("window",Sample(pid:42,element:"composer",range:original.range,text:original.text,document:original.document,windowTitle:"another channel")),
            ("PID",Sample(pid:43,element:"composer",range:original.range,text:original.text,document:original.document)),
            ("element",Sample(pid:42,element:"other",range:original.range,text:original.text,document:original.document)),
            ("range",Sample(pid:42,element:"composer",range:NSRange(location:1,length:5),text:original.text,document:original.document)),
            ("text",Sample(pid:42,element:"composer",range:original.range,text:"other",document:"😀other!")),
            ("surroundings",Sample(pid:42,element:"composer",range:original.range,text:original.text,document:"😀中\nCTA?")),
            ("unknown",Sample(pid:42,element:"composer",range:nil,text:original.text,document:nil))
        ] {
            start()
            await backend.wait()
            fake.selection = selection
            await backend.respond("unsafe")
            await finish()
            check(fake.writes.isEmpty && state == "preview","stale " + label)
            fake.selection = original
        }
        start(true)
        await backend.wait()
        await backend.respond("Manual")
        await finish()
        check(fake.writes.isEmpty && state == "preview","manual mode")
        fake.writable = false
        pipeline.apply(original,"Manual")
        check(fake.writes.isEmpty && state == "preview","non-writable destination")
        fake.writable = true
        start()
        await backend.wait()
        pipeline.cancel()
        await backend.respond("too late")
        try await Task.sleep(for:.milliseconds(10))
        check(state == "Cancelled" && fake.writes.isEmpty,"cancellation")
        start()
        await backend.wait()
        start()
        await backend.wait(2)
        fake.clipboard = "user copy"
        await backend.respond("new",index:1)
        await finish()
        await backend.respond("stale")
        try await Task.sleep(for:.milliseconds(10))
        check(fake.writes == ["new"] && fake.selection.document == "😀new!","duplicate, out of order")
        check(fake.clipboard == "user copy","user clipboard unaffected")
        let delayed = FakeTarget()
        delayed.ignoreWrite = true
        let confirm = Pipeline(delayed,backend)
        var previews = 0
        confirm.update = { event in
            switch event {
            case .unconfirmed(let output): state = "unconfirmed " + output
            case .preview: previews += 1; state = "preview"
            case .replaced: state = "replaced"
            case .message(let message): state = message
            default: state = "pending"
            }
        }
        confirm.start(config.actions[0],m,onlyInput:"sample",key:{ fatalError("must not access key") })
        check(state.hasPrefix("Check stopped"),"sample guard blocks unrelated draft")
        state = "pending"
        confirm.apply(original,"edited")
        try await Task.sleep(for:.milliseconds(2300))
        check(state == "unconfirmed edited" && previews == 0 && delayed.writes == ["edited"] && delayed.selection == original,"unconfirmed edit offers copy only, no preview or retry")
        confirm.apply(original,"delayed")
        try await Task.sleep(for:.milliseconds(1000))
        check(previews == 0 && delayed.writes.count == 2,"no false preview after previous 800ms timeout")
        delayed.selection = original.replacing("delayed")!
        try await Task.sleep(for:.milliseconds(600))
        check(state == "replaced" && previews == 0 && delayed.writes.count == 2,"late read-back confirms exactly once")
        delayed.selection = original
        confirm.apply(original,"cancelled")
        confirm.cancel()
        try await Task.sleep(for:.milliseconds(110))
        check(state == "Cancelled","cancel during verification")
        print(total,"checks passed")
    }
}
