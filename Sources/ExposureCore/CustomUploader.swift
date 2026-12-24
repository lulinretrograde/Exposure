import Foundation

/// A custom HTTP uploader, field-compatible with ShareX `.sxcu` files so existing configs import as-is.
public struct CustomUploader: Codable, Equatable, Identifiable, Sendable {
    public enum BodyType: String, Codable, CaseIterable, Sendable {
        case none = "None", multipartFormData = "MultipartFormData", formURLEncoded = "FormURLEncoded"
        case json = "JSON", xml = "XML", binary = "Binary"
    }

    public var id = UUID()
    public var version: String?
    public var name: String?
    public var destinationType: String?
    public var requestMethod: String?
    public var requestURL: String
    public var parameters: [String: String]?
    public var headers: [String: String]?
    public var body: BodyType?
    public var arguments: [String: String]?
    public var fileFormName: String?
    public var data: String?
    public var url: String?
    public var thumbnailURL: String?
    public var deletionURL: String?
    public var errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case version = "Version"
        case name = "Name"
        case destinationType = "DestinationType"
        case requestMethod = "RequestMethod"
        case requestURL = "RequestURL"
        case parameters = "Parameters"
        case headers = "Headers"
        case body = "Body"
        case arguments = "Arguments"
        case fileFormName = "FileFormName"
        case data = "Data"
        case url = "URL"
        case thumbnailURL = "ThumbnailURL"
        case deletionURL = "DeletionURL"
        case errorMessage = "ErrorMessage"
    }

    public init(name: String, requestURL: String, method: String = "POST", body: BodyType = .multipartFormData, fileFormName: String = "file") {
        self.name = name
        self.requestURL = requestURL
        requestMethod = method
        self.body = body
        self.fileFormName = fileFormName
        destinationType = "ImageUploader, FileUploader"
        version = "17.0.0"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        destinationType = try c.decodeIfPresent(String.self, forKey: .destinationType)
        requestMethod = try c.decodeIfPresent(String.self, forKey: .requestMethod)
        requestURL = try c.decode(String.self, forKey: .requestURL)
        parameters = try c.decodeIfPresent([String: String].self, forKey: .parameters)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers)
        body = try c.decodeIfPresent(CustomUploader.BodyType.self, forKey: .body)
        arguments = try c.decodeIfPresent([String: String].self, forKey: .arguments)
        fileFormName = try c.decodeIfPresent(String.self, forKey: .fileFormName)
        data = try c.decodeIfPresent(String.self, forKey: .data)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        thumbnailURL = try c.decodeIfPresent(String.self, forKey: .thumbnailURL)
        deletionURL = try c.decodeIfPresent(String.self, forKey: .deletionURL)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
    }

    /// Name shown in the UI: the explicit name, else the request host.
    public var displayName: String {
        if let n = name, !n.isEmpty { return n }
        return URL(string: requestURL)?.host ?? requestURL
    }

    public static func load(sxcu data: Data) throws -> CustomUploader {
        var u = try JSONDecoder().decode(CustomUploader.self, from: data)
        u.id = UUID()
        return u
    }

    public func exportSXCU() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    // MARK: Request

    public enum UploadError: LocalizedError, Equatable {
        case invalidURL(String), server(String), noURL
        public var errorDescription: String? {
            switch self {
            case let .invalidURL(u): "The request URL is not valid: \(u)"
            case let .server(m): m
            case .noURL: "The response did not contain a link."
            }
        }
    }

    /// Builds the upload request for one file. Interactive functions ({inputbox}, {select}) go through `context.ask`.
    public func makeRequest(file: Data, fileName: String, mimeType: String, context: TemplateContext = TemplateContext()) throws -> URLRequest {
        var ctx = context
        ctx.fileName = fileName
        let expand = { (s: String) in UploaderTemplate.expand(s, context: ctx) }

        guard var comps = URLComponents(string: expand(requestURL)) else { throw UploadError.invalidURL(requestURL) }
        if let p = parameters, !p.isEmpty {
            var items = comps.queryItems ?? []
            for k in p.keys.sorted() { items.append(URLQueryItem(name: k, value: expand(p[k]!))) }
            comps.queryItems = items
        }
        guard let url = comps.url else { throw UploadError.invalidURL(requestURL) }
        var req = URLRequest(url: url)
        req.httpMethod = (requestMethod ?? "POST").uppercased()
        for (k, v) in headers ?? [:] { req.setValue(expand(v), forHTTPHeaderField: k) }

        let args = (arguments ?? [:]).mapValues(expand)
        switch body ?? .multipartFormData {
        case .none:
            break
        case .multipartFormData:
            var form = MultipartForm()
            for k in args.keys.sorted() { form.addField(k, args[k]!) }
            form.addFile(fileFormName ?? "file", fileName: fileName, mimeType: mimeType, data: file)
            req.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            req.httpBody = form.finish()
        case .formURLEncoded:
            var c = URLComponents()
            c.queryItems = args.keys.sorted().map { URLQueryItem(name: $0, value: args[$0]) }
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = (c.percentEncodedQuery ?? "").data(using: .utf8)
        case .json:
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let d = data { req.httpBody = expand(d).data(using: .utf8) } else {
                req.httpBody = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
            }
        case .xml:
            req.setValue("application/xml", forHTTPHeaderField: "Content-Type")
            req.httpBody = expand(data ?? "").data(using: .utf8)
        case .binary:
            if req.value(forHTTPHeaderField: "Content-Type") == nil { req.setValue(mimeType, forHTTPHeaderField: "Content-Type") }
            req.httpBody = file
        }
        return req
    }

    public struct Result: Equatable, Sendable {
        public var url: String
        public var thumbnailURL: String?
        public var deletionURL: String?
        public init(url: String, thumbnailURL: String?, deletionURL: String?) {
            self.url = url; self.thumbnailURL = thumbnailURL; self.deletionURL = deletionURL
        }
    }

    /// Reads the links out of a response. An empty `URL` template means the body itself is the link.
    public func parse(response body: Data, status: Int, headers: [String: String], responseURL: String?,
                      fileName: String, context: TemplateContext = TemplateContext()) throws -> Result {
        var ctx = context
        ctx.fileName = fileName
        ctx.response = String(data: body, encoding: .utf8) ?? ""
        ctx.responseHeaders = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        ctx.responseURL = responseURL
        if !(200..<300).contains(status) {
            let msg = errorMessage.map { UploaderTemplate.expand($0, context: ctx) } ?? ""
            throw UploadError.server(msg.isEmpty ? "The server answered with status \(status)." : msg)
        }
        let template = (url ?? "").trimmingCharacters(in: .whitespaces)
        let url = (template.isEmpty ? ctx.response : UploaderTemplate.expand(template, context: ctx)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { throw UploadError.noURL }
        func opt(_ t: String?) -> String? {
            guard let t, !t.isEmpty else { return nil }
            let v = UploaderTemplate.expand(t, context: ctx).trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? nil : v
        }
        return Result(url: url, thumbnailURL: opt(thumbnailURL), deletionURL: opt(deletionURL))
    }

    /// Ready-made destinations that work without an account, plus Imgur (needs a client ID).
    public static let presets: [CustomUploader] = {
        var catbox = CustomUploader(name: "Catbox", requestURL: "https://catbox.moe/user/api.php", fileFormName: "fileToUpload")
        catbox.arguments = ["reqtype": "fileupload"]
        var zerox = CustomUploader(name: "0x0.st", requestURL: "https://0x0.st", fileFormName: "file")
        zerox.headers = ["User-Agent": "Exposure"]
        var imgur = CustomUploader(name: "Imgur", requestURL: "https://api.imgur.com/3/image", fileFormName: "image")
        imgur.headers = ["Authorization": "Client-ID YOUR_CLIENT_ID"]
        imgur.url = "{json:data.link}"
        imgur.deletionURL = "https://imgur.com/delete/{json:data.deletehash}"
        imgur.errorMessage = "{json:data.error}"
        return [catbox, zerox, imgur]
    }()
}

public struct TemplateContext: Sendable {
    public var fileName = ""
    public var input = ""
    public var response = ""
    public var responseURL: String?
    public var responseHeaders: [String: String] = [:]
    /// Answers {inputbox:title|default} and {select:a|b}; returns nil to use the default.
    public var ask: (@Sendable (_ kind: String, _ args: [String]) -> String?)?
    public var random: @Sendable (Int) -> Int = { Int.random(in: 0..<max($0, 1)) }
    public init() {}
}

/// The `.sxcu` expression language: `{function:arg|arg}` with `\` escaping `{ } | \`.
public enum UploaderTemplate {
    public static func expand(_ s: String, context: TemplateContext) -> String {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\\", s.index(after: i) < s.endIndex {
                out.append(s[s.index(after: i)])
                i = s.index(i, offsetBy: 2)
                continue
            }
            if ch == "{", let end = matchingBrace(s, from: i) {
                let inner = String(s[s.index(after: i)..<end])
                out += evaluate(inner, context: context)
                i = s.index(after: end)
                continue
            }
            out.append(ch)
            i = s.index(after: i)
        }
        return out
    }

    static func matchingBrace(_ s: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var i = start
        while i < s.endIndex {
            let c = s[i]
            if c == "\\" { i = s.index(i, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex; continue }
            if c == "{" { depth += 1 }
            if c == "}" { depth -= 1; if depth == 0 { return i } }
            i = s.index(after: i)
        }
        return nil
    }

    /// Splits on unescaped `|` outside nested braces, keeping escapes for the later expand pass.
    static func splitArgs(_ s: String) -> [String] {
        var parts: [String] = [], cur = ""
        var depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\\", s.index(after: i) < s.endIndex {
                cur.append(c); cur.append(s[s.index(after: i)])
                i = s.index(i, offsetBy: 2)
                continue
            }
            if c == "{" { depth += 1 }
            if c == "}" { depth -= 1 }
            if c == "|", depth == 0 { parts.append(cur); cur = "" } else { cur.append(c) }
            i = s.index(after: i)
        }
        parts.append(cur)
        return parts
    }

    static func evaluate(_ inner: String, context ctx: TemplateContext) -> String {
        let name: String, rawArgs: String?
        if let colon = inner.firstIndex(of: ":") {
            name = String(inner[..<colon]).lowercased()
            rawArgs = String(inner[inner.index(after: colon)...])
        } else {
            name = inner.lowercased()
            rawArgs = nil
        }
        let args = rawArgs.map { splitArgs($0).map { expand($0, context: ctx) } } ?? []
        switch name {
        case "response": return ctx.response
        case "responseurl": return ctx.responseURL ?? ""
        case "filename": return ctx.fileName
        case "input": return ctx.input
        case "header": return ctx.responseHeaders[(args.first ?? "").lowercased()] ?? ""
        case "base64": return Data((args.joined(separator: "|")).utf8).base64EncodedString()
        case "random": return args.isEmpty ? "" : args[ctx.random(args.count)]
        case "select": return ctx.ask?("select", args) ?? args.first ?? ""
        case "inputbox": return ctx.ask?("inputbox", args) ?? (args.count > 1 ? args[1] : "")
        case "outputbox": return ""
        case "json":
            let (input, path) = args.count > 1 ? (args[0], args[1]) : (ctx.response, args.first ?? "")
            return jsonValue(input, path: path) ?? ""
        case "xml":
            let (input, path) = args.count > 1 ? (args[0], args[1]) : (ctx.response, args.first ?? "")
            return xmlValue(input, xpath: path) ?? ""
        case "regex":
            let input: String, pattern: String, group: String?
            switch args.count {
            case 0: return ""
            case 1: (input, pattern, group) = (ctx.response, args[0], nil)
            case 2: (input, pattern, group) = (ctx.response, args[0], args[1])
            default: (input, pattern, group) = (args[0], args[1], args[2])
            }
            return regexValue(input, pattern: pattern, group: group) ?? ""
        default:
            return "{\(inner)}"
        }
    }

    /// Minimal JsonPath: `data.link`, `files[0].url`, optional leading `$.`.
    public static func jsonValue(_ text: String, path: String) -> String? {
        guard let data = text.data(using: .utf8), var node = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.hasPrefix("$.") { p.removeFirst(2) } else if p == "$" { p = "" }
        var tokens: [Any] = []
        for seg in p.split(separator: ".", omittingEmptySubsequences: true) {
            var s = String(seg)
            if let b = s.firstIndex(of: "[") {
                let key = String(s[..<b])
                if !key.isEmpty { tokens.append(key) }
                s = String(s[b...])
                while let open = s.firstIndex(of: "["), let close = s.firstIndex(of: "]") {
                    let idx = s[s.index(after: open)..<close].trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                    tokens.append(Int(idx).map { $0 as Any } ?? idx)
                    s = String(s[s.index(after: close)...])
                }
            } else {
                tokens.append(s)
            }
        }
        for t in tokens {
            if let i = t as? Int, let arr = node as? [Any], i >= 0, i < arr.count { node = arr[i] }
            else if let k = t as? String, let dict = node as? [String: Any], let v = dict[k] { node = v }
            else { return nil }
        }
        switch node {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        case is NSNull: return nil
        default:
            guard let d = try? JSONSerialization.data(withJSONObject: node, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
            return String(data: d, encoding: .utf8)
        }
    }

    public static func xmlValue(_ text: String, xpath: String) -> String? {
        guard let doc = try? XMLDocument(xmlString: text, options: []), let node = try? doc.nodes(forXPath: xpath).first else { return nil }
        return node.stringValue
    }

    /// `group` may be an index (0 = whole match) or a group name.
    public static func regexValue(_ text: String, pattern: String, group: String?) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let range: NSRange
        if let g = group, let i = Int(g) { guard i <= m.numberOfRanges - 1 else { return nil }; range = m.range(at: i) }
        else if let g = group, !g.isEmpty { range = m.range(withName: g) }
        else { range = m.range }
        guard range.location != NSNotFound, let r = Range(range, in: text) else { return nil }
        return String(text[r])
    }
}

/// multipart/form-data body builder.
public struct MultipartForm: Sendable {
    public let boundary = "ExposureBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    private var body = Data()
    public init() {}

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    public mutating func addField(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    public mutating func addFile(_ name: String, fileName: String, mimeType: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    public func finish() -> Data { body + Data("--\(boundary)--\r\n".utf8) }
}
