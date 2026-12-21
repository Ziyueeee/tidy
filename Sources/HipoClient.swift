import Foundation
import NaturalLanguage
import CryptoKit

typealias HipoJSON = [String:Any]

struct HipoToken: Codable {
    let access: String
    let refresh: String?
    let expires: Date
    let client: String
}

struct HipoAuth {
    static let resource = "https://mcp.hipohipo.ai"
    static let base = "https://hipohipo.ai/api/auth/oauth2/"
    static let scheme = "local.tidy.writer"
    static let redirect = scheme + ":/oauth/callback"
    static let scope = "read offline_access"
    static let reconnect = Problem("Reconnect HipoHipo to use memory.")
    let session: URLSession
    init(session: URLSession = Chat.ephemeral) { self.session = session }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    static func random() -> String {
        encode(Data((0..<32).map { _ in UInt8.random(in:0...255) }))
    }
    static func form(_ fields: [String:String]) -> String {
        let allowed = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key,value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "")
        }.joined(separator:"&")
    }
    static func authorization(client: String, state: String, verifier: String) -> URL {
        let fields = ["client_id":client,"redirect_uri":redirect,"state":state,"response_type":"code",
                      "scope":scope,"resource":resource,"code_challenge_method":"S256",
                      "code_challenge":encode(Data(SHA256.hash(data:Data(verifier.utf8))))]
        return URL(string:base + "authorize?" + form(fields))!
    }
    static func code(_ callback: URL, state: String) throws -> String {
        guard let parts = URLComponents(url:callback,resolvingAgainstBaseURL:false),
              parts.scheme == scheme, parts.host == nil, parts.path == "/oauth/callback",
              let items = parts.queryItems, !items.contains(where:{$0.name == "error"}),
              items.filter({$0.name == "state"}).map({$0.value}) == [state],
              items.filter({$0.name == "code"}).count == 1,
              let code = items.first(where:{$0.name == "code"})?.value, !code.isEmpty
        else { throw Problem("Sign-in was declined or could not be verified.") }
        return code
    }

    private func post(_ route:String, _ body:Data, json:Bool = false) async throws -> HipoJSON {
        var r = URLRequest(url:URL(string:Self.base + route)!,timeoutInterval:12)
        r.httpMethod = "POST"
        r.httpBody = body
        r.setValue(json ? "application/json" : "application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let (data,response) = try await session.data(for:r)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), let object = try? JSONSerialization.jsonObject(with:data) as? HipoJSON else {
            throw Problem("HipoHipo \(route) failed (HTTP \(status)). Try connecting again.")
        }
        return object
    }
    func register() async throws -> String {
        let payload:HipoJSON = ["client_name":"Tidy for macOS","application_type":"native",
            "redirect_uris":[Self.redirect],"token_endpoint_auth_method":"none",
            "grant_types":["authorization_code","refresh_token"],"response_types":["code"],"scope":Self.scope]
        let obj = try await post("register",JSONSerialization.data(withJSONObject:payload),json:true)
        guard let client = obj["client_id"] as? String, !client.isEmpty else { throw Self.reconnect }
        return client
    }
    func exchange(client:String, grant:[String:String], previous:String? = nil) async throws -> HipoToken {
        var fields = grant
        fields["client_id"] = client
        fields["resource"] = Self.resource
        let obj = try await post("token",Data(Self.form(fields).utf8))
        if let scope = obj["scope"] as? String {
            let scopes = Set(scope.split(separator:" ").map(String.init))
            guard scopes.contains("read"),scopes.isSubset(of:["read","offline_access"]) else {
                throw Problem("Unexpected permissions. Tidy only accepts read access.")
            }
        }
        guard let access = obj["access_token"] as? String, !access.isEmpty else { throw Self.reconnect }
        return HipoToken(access:access,refresh:obj["refresh_token"] as? String ?? previous,
                         expires:Date().addingTimeInterval(obj["expires_in"] as? Double ?? 3600),client:client)
    }
}

struct HipoClient {
    let session: URLSession
    let token: String
    var sessionID: String?
    var version = "2025-06-18"
    var tools = [String:String]()
    init(token:String, session:URLSession = Chat.ephemeral) { self.token = token; self.session = session }

    static func decode(_ bytes:Data, id:Int) throws -> HipoJSON {
        guard bytes.count < 4_000_000 else { throw Problem("HipoHipo response too large.") }
        let raw = String(decoding:bytes,as:UTF8.self)
        var frames = [raw]
        if !raw.trimmed.hasPrefix("{") {
            frames = raw.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n\n").map { frame in
                frame.components(separatedBy:"\n").filter { $0.hasPrefix("data:") }.map { String($0.dropFirst(5)) }.joined(separator:"\n")
            }
        }
        for frame in frames {
            guard let obj = try? JSONSerialization.jsonObject(with:Data(frame.utf8)) as? HipoJSON,
                  obj["id"] as? Int == id else { continue }
            guard let result = obj["result"] as? HipoJSON, result["isError"] as? Bool != true else {
                throw Problem("HipoHipo could not complete this request. Check access and Recall quota.")
            }
            return result
        }
        throw Problem("Unreadable HipoHipo response.")
    }

    mutating func rpc(_ method:String, _ params:HipoJSON, id:Int?) async throws -> HipoJSON {
        try Task.checkCancellation()
        var request = URLRequest(url:URL(string:HipoAuth.resource)!,timeoutInterval:6)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("application/json, text/event-stream",forHTTPHeaderField:"Accept")
        if method != "initialize" { request.setValue(version,forHTTPHeaderField:"MCP-Protocol-Version") }
        if let sessionID { request.setValue(sessionID,forHTTPHeaderField:"Mcp-Session-Id") }
        var message:HipoJSON = ["jsonrpc":"2.0","method":method,"params":params]
        if let id { message["id"] = id }
        request.httpBody = try JSONSerialization.data(withJSONObject:message)
        let (data,reply) = try await session.data(for:request)
        try Task.checkCancellation()
        guard let response = reply as? HTTPURLResponse else { throw HipoAuth.reconnect }
        if response.statusCode == 401 || response.statusCode == 403 { throw HipoAuth.reconnect }
        guard (200..<300).contains(response.statusCode) else { throw Problem("HipoHipo HTTP \(response.statusCode). Try again.") }
        if let sid = response.value(forHTTPHeaderField:"Mcp-Session-Id") { sessionID = sid }
        guard let id else { return [:] }
        return try Self.decode(data,id:id)
    }

    mutating func connect() async throws {
        let result = try await rpc("initialize",["protocolVersion":version,"capabilities":HipoJSON(),
                      "clientInfo":["name":"Tidy","version":"0.5.0"]],id:1)
        if let v = result["protocolVersion"] as? String, v.range(of:"^[0-9]{4}-[0-9]{2}-[0-9]{2}$",options:.regularExpression) != nil { version = v }
        _ = try await rpc("notifications/initialized",[:],id:nil)
        var page:HipoJSON = [:]
        for id in 2...6 {
            let list = try await rpc("tools/list",page,id:id)
            for tool in list["tools"] as? [HipoJSON] ?? [] {
                guard let name = tool["name"] as? String else { continue }
                switch name {
                case "memory.search","memory_search","search_memory","search_memories": tools["personal"] = name
                case "library.search","library_search","search_library","search_documents": tools["project"] = name
                default: continue
                }
            }
            guard let cursor = list["nextCursor"] as? String,!cursor.isEmpty else { break }
            page = ["cursor":cursor]
        }
        guard !tools.isEmpty else { throw Problem("No compatible read-only search tools found.") }
    }

    mutating func search(project:Bool, query:String, requestID:Int = 11) async throws -> [String] {
        guard let name = tools[project ? "project":"personal"] else { throw Problem("This search tool is unavailable.") }
        var args:HipoJSON = ["query":query]
        if project && ["library.search","library_search"].contains(name) { args["brainName"] = "default" }
        let result = try await rpc("tools/call",["name":name,"arguments":args],id:project ? 12:requestID)
        return Self.excerpts(result)
    }

    static func excerpts(_ result:HipoJSON) -> [String] {
        var snippets = [String]()
        func collect(_ value:Any, depth:Int, textAllowed:Bool = false) {
            guard depth < 9, snippets.count < 12 else { return }
            if let list = value as? [Any] { for entry in list.prefix(12) { collect(entry,depth:depth+1,textAllowed:textAllowed) } }
            else if let obj = value as? HipoJSON {
                for key in ["memories","results","items","matches","hits","documents","chunks","data","snippets","excerpts","memory","snippet","excerpt","text","content","summary"] {
                    if let part = obj[key] { collect(part,depth:depth+1,textAllowed:true) }
                }
            } else if let text = value as? String, textAllowed {
                let clean = text.trimmed
                if clean.hasPrefix("{") || clean.hasPrefix("[") {
                    if let json = try? JSONSerialization.jsonObject(with:Data(clean.utf8)) { collect(json,depth:depth+1) }
                    return
                }
                let sample = String(clean.prefix(320))
                guard !sample.isEmpty,!snippets.contains(sample),
                      sample.range(of:#"(?i)(sk-[a-z0-9_-]{10,}|github_pat_|ghp_|xox[baprs]-|bearer\s|password\s*[:=]|api[_ ]?key\s*[:=]|-----BEGIN .*PRIVATE KEY|no (matching )?(results|memories|matches))"#,options:.regularExpression) == nil else { return }
                snippets.append(sample)
            }
        }
        if let structured = result["structuredContent"] { collect(structured,depth:0) }
        else { collect(result["content"] ?? [],depth:0) }
        return snippets
    }
}

// Use Hipo's semantic ranking to find candidates, then require local topic
// overlap before sending private context to the writing model.
struct WritingContext {
    private static let filler = Set("""
    a an and as at are be can could do did does for from have has how i if in is it its just like me my of on or our so some than that the their them then there these they this to us was we were what when will with would you your
    hello hey hi yes no yep yeah yup ok okay sure np thanks thank good sounds great cool awesome nice got haha lol maybe think feel guess about really first try out let later after before tomorrow today hour hours minutes bit need time please check see works fine right all
    morning evening afternoon night happy weekend sorry please cool busy free later soon already doing done tomorrow today yesterday now gonna wanna getting looking forward catch chat talk call back around know wait second sec next week min mins sure thing agree makes sense fine too much you re ll ve still really quite don didn thank appreciate help welcome cheers btw yep alright absolutely perfect awesome amazing love glad hear hope take care yours everyone guys please ping about it working sounds interesting same here exactly right wrong understand gotcha no worries worry problem welcome thankyou thx omg congrats nice great
    你好 早上 晚上 明白 没事 知道 回头 一会 有空 收到 辛苦 不用 客气 行啊 好吧 好啦 等等 晚安 时间 一会儿 没关系 感谢 可以 好了 再说 确实 在吗 不错 不好意思 早安 没事儿 谢啦 麻烦 不好意思 稍后 再看 先看 看看 现在 今天 真的 有点 感觉 不是 没有 应该 有些 大家
    好的 好呀 好啊 可以 谢谢 哈哈 没问题 没事 收到 我们 觉得 一下 这个 那个 这样 那样 可能 需要 还是 要不 先试 试试 怎么 什么 时候 晚点 明天 今天 小时 分钟
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    static func topics(_ text:String) -> Set<String> {
        let tokenizer = NLTokenizer(unit:.word)
        tokenizer.string = text
        var terms = Set<String>()
        tokenizer.enumerateTokens(in:text.startIndex..<text.endIndex) { range,_ in
            let word = text[range].lowercased()
            if word.count >= 2, word.count <= 64, word.contains(where: { $0.isLetter }), !filler.contains(word) {
                terms.insert(word)
            }
            return true
        }
        return terms
    }

    let query: String
    let terms: Set<String>
    init(_ input:String) {
        query = String(input.trimmed.prefix(240))
        terms = Self.topics(query)
    }

    // No extra model call to decide whether a draft needs context.
    var shouldSearch: Bool {
        guard !terms.isEmpty else { return false }
        let signals = Set("project design review meeting sprint prototype spec deadline discussed decision feedback agreed launch thread release roadmap figma feature workspace slack api ui ux 项目 交互 设计 方案 需求 上次 讨论 决定 会议 评审 文档 首页".split(separator:" ").map(String.init))
        let named = query.split { !$0.isLetter }.contains {
            terms.contains($0.lowercased()) && ($0.first?.isUppercase == true || $0.dropFirst().contains(where: { $0.isUppercase }))
        }
        let outside = !signals.isDisjoint(with:terms) || named || query.contains("@") ||
            ["之前","上次","说过","提过","定的","last time","last week","follow up"].contains { query.localizedCaseInsensitiveContains($0) }
        return outside
    }

    var budget: Int {
        guard !terms.isEmpty else { return 0 }
        if !shouldSearch { return terms.count < 3 ? 0 : 300 }
        return terms.count >= 5 ? min(800,600 + 100 * (terms.count - 5)) : min(500,250 + 60 * terms.count)
    }

    // Conservative estimate for mixed scripts and punctuation across providers.
    static func tokens(_ text:String) -> Int {
        var total = 0, letters = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) {
                letters += 1
            } else {
                total += (letters + 2) / 3
                letters = 0
                if !scalar.isASCII { total += scalar.value > 65535 ? 3 : 2 }
                else if scalar != " " { total += 1 }
            }
        }
        return total + (letters + 2) / 3
    }

    static func cost(_ references:[String]) -> Int {
        guard !references.isEmpty else { return 0 }
        let json = (try? JSONEncoder().encode(references)) ?? Data()
        return 105 + tokens(String(decoding:json,as:UTF8.self))
    }

    static func unique(_ samples:[String]) -> [String] {
        var seen = Set<String>()
        return samples.filter {
            let key = $0.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator:" ")
            return !key.isEmpty && seen.insert(key).inserted
        }
    }

    var wantsWindow: Bool {
        // Acknowledgments rarely need extra text. Short questions and
        // ambiguous replies can depend on the preceding conversation.
        if query.contains("?") || query.contains("？") || !terms.isEmpty { return true }
        return ["that","this","it","later","instead","hour","maybe","这个","那个","晚点","这样","可以吗"].contains {
            query.lowercased().split(whereSeparator:{ !$0.isLetter }).contains(Substring($0)) ||
            ($0.first?.isASCII == false && query.contains($0))
        }
    }

    func select(style:String?, memories:[String], documents:[String], nearby:[String] = []) -> [String] {
        let window = wantsWindow ? nearby : []
        let limit = min(800, max(budget, window.isEmpty ? 0 : 230))
        guard limit > 0 else { return [] }
        var selected = [String]()
        if let style {
            let line = "Writing style: " + style
            if Self.cost([line]) <= limit { selected.append(line) }
        }
        var used = [String]()
        let screenCap = min(180, max(0,limit - max(105, Self.cost(selected))))
        for sample in window.prefix(5) {
            let line = "Nearby: " + sample
            if Self.cost(selected + [line]) <= limit &&
                Self.cost(used + [line]) - 105 <= screenCap {
                selected.append(line)
                used.append(line)
            }
        }
        var ranked = [(score:Int, label:String, text:String)]()
        for (label, results) in [("Related memory",memories),("Project terminology",documents)] {
            for (rank,text) in results.enumerated() {
                let hits = terms.intersection(Self.topics(text)).count
                guard hits > 0 else { continue }
                ranked.append((hits * 20 - rank,label,text))
            }
        }
        var seen = used.map { String($0.dropFirst(8)) }
        for match in ranked.sorted(by: { $0.score > $1.score }) {
            guard Self.unique(seen + [match.text]).count > seen.count else { continue }
            let line = match.label + ": " + match.text
            if Self.cost(selected + [line]) <= limit {
                selected.append(line)
                seen.append(match.text)
            }
        }
        return selected
    }
}
