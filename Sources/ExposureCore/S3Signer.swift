import CryptoKit
import Foundation

public struct S3Config: Codable, Equatable, Sendable {
    public var endpoint: String = "https://s3.amazonaws.com"
    public var region: String = "us-east-1"
    public var bucket: String = ""
    public var accessKey: String = ""
    public var pathPrefix: String = ""
    public var publicBaseURL: String = ""
    public var pathStyle: Bool = false
    public init() {}

    /// Buckets with dots break virtual-host TLS (`a.b.s3.amazonaws.com` does not match the wildcard cert).
    public var effectivePathStyle: Bool { pathStyle || bucket.contains(".") }

    public func objectKey(for fileName: String) -> String {
        let p = pathPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return p.isEmpty ? fileName : "\(p)/\(fileName)"
    }

    public func objectURL(key: String) -> URL? {
        guard var comps = URLComponents(string: endpoint) else { return nil }
        let encodedKey = key.split(separator: "/").map { SigV4.uriEncode(String($0)) }.joined(separator: "/")
        if effectivePathStyle {
            comps.percentEncodedPath = "/\(bucket)/\(encodedKey)"
        } else {
            comps.host = "\(bucket).\(comps.host ?? "")"
            comps.percentEncodedPath = "/\(encodedKey)"
        }
        return comps.url
    }

    public func publicURL(key: String) -> URL? {
        if !publicBaseURL.isEmpty {
            let base = publicBaseURL.hasSuffix("/") ? String(publicBaseURL.dropLast()) : publicBaseURL
            return URL(string: base + "/" + key.split(separator: "/").map { SigV4.uriEncode(String($0)) }.joined(separator: "/"))
        }
        return objectURL(key: key)
    }
}

/// AWS Signature Version 4 header signing.
public enum SigV4 {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func hmac(_ key: Data, _ msg: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
    }

    /// RFC 3986 unreserved characters stay, everything else is percent-encoded.
    public static func uriEncode(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Fixed Gregorian/POSIX formatting: a Buddhist or Japanese calendar would otherwise produce invalid stamps.
    public static func amzDate(_ date: Date) -> (stamp: String, day: String) {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = f.string(from: date)
        return (stamp, String(stamp.prefix(8)))
    }

    /// Signs `request` in place (adds `x-amz-date`, `x-amz-content-sha256`, `Authorization`).
    public static func sign(_ request: inout URLRequest, body: Data, accessKey: String, secretKey: String,
                            region: String, service: String = "s3", date: Date = Date(),
                            includeContentHash: Bool = true) {
        guard let url = request.url, let host = url.host else { return }
        let (stamp, day) = amzDate(date)
        let payloadHash = sha256Hex(body)
        let hostHeader = url.port.map { "\(host):\($0)" } ?? host
        request.setValue(stamp, forHTTPHeaderField: "x-amz-date")
        if includeContentHash { request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256") }

        var headers: [String: String] = ["host": hostHeader]
        for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k.lowercased()] = v.trimmingCharacters(in: .whitespaces) }
        let names = headers.keys.sorted()
        let canonicalHeaders = names.map { "\($0):\(headers[$0]!)\n" }.joined()
        let signedHeaders = names.joined(separator: ";")

        let path = url.path.isEmpty ? "/" : (URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/")
        let items: [URLQueryItem] = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var pairs: [(String, String)] = items.map { (uriEncode($0.name), uriEncode($0.value ?? "")) }
        pairs.sort { (a: (String, String), b: (String, String)) -> Bool in a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }
        let query: String = pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")

        let canonicalRequest = [request.httpMethod ?? "GET", path, query, canonicalHeaders, signedHeaders, payloadHash]
            .joined(separator: "\n")
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let stringToSign = ["AWS4-HMAC-SHA256", stamp, scope, sha256Hex(Data(canonicalRequest.utf8))].joined(separator: "\n")

        var key = hmac(Data("AWS4\(secretKey)".utf8), day)
        key = hmac(key, region)
        key = hmac(key, service)
        key = hmac(key, "aws4_request")
        let signature = hmac(key, stringToSign).map { String(format: "%02x", $0) }.joined()
        request.setValue("AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
    }
}
