import Foundation

// The few lines of HTTP the debug remote speaks (`App/DebugRemote.swift`):
// one request per connection, read whole, answered, closed. Kept here so the
// parsing is covered by `swift test`.

/// One request as it came off the wire.
public struct RemoteRequest: Equatable, Sendable {
    public var method: String
    /// Without the query, percent-decoded: `/orb/tap`.
    public var path: String
    public var query: [String: String]
    /// Names in lower case.
    public var headers: [String: String]
    public var body: Data

    public enum Parsed: Equatable, Sendable {
        /// More bytes are needed.
        case incomplete
        case invalid
        case request(RemoteRequest)
    }

    public init(method: String, path: String, query: [String: String] = [:],
                headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    /// Reads what has arrived so far. `maxBody` bounds what a caller can
    /// make the app hold.
    public static func parse(_ data: Data, maxHead: Int = 16_384, maxBody: Int = 1 << 20) -> Parsed {
        let separator = Data("\r\n\r\n".utf8)
        guard let headEnd = data.range(of: separator) else {
            return data.count > maxHead ? .invalid : .incomplete
        }
        guard headEnd.lowerBound - data.startIndex <= maxHead,
              let head = String(data: data[data.startIndex..<headEnd.lowerBound], encoding: .utf8)
        else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1."), start[1].hasPrefix("/"),
              let target = URLComponents(string: "http://remote" + start[1])
        else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var length = 0
        if let declared = headers["content-length"] {
            guard let value = Int(declared), value >= 0, value <= maxBody else { return .invalid }
            length = value
        }
        let bodyStart = headEnd.upperBound
        guard data.endIndex - bodyStart >= length else { return .incomplete }

        var query: [String: String] = [:]
        for item in target.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return .request(RemoteRequest(
            method: start[0].uppercased(), path: target.path, query: query, headers: headers,
            body: Data(data[bodyStart..<(bodyStart + length)])))
    }

    /// The body as text, trimmed.
    public var text: String {
        (String(data: body, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The body as a JSON object, or nil.
    public var object: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    /// A switch in the query: `?on=1`, `?on=true`, `?on=0`… nil when absent or unreadable.
    public func flag(_ name: String) -> Bool? {
        switch query[name]?.lowercased() {
        case "1", "true", "on", "yes": return true
        case "0", "false", "off", "no": return false
        default: return nil
        }
    }

    /// True when the request carries `Authorization: Bearer <token>` for
    /// this token. An empty token opens nothing.
    public func isAuthorized(token: String) -> Bool {
        guard !token.isEmpty, let header = headers["authorization"] else { return false }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        let given = Array(parts[1].trimmingCharacters(in: .whitespaces).utf8)
        let expected = Array(token.utf8)
        // Every byte is compared, whatever the first difference.
        var difference = given.count ^ expected.count
        for index in 0..<max(given.count, expected.count) {
            difference |= Int((index < given.count ? given[index] : 0) ^ (index < expected.count ? expected[index] : 0))
        }
        return difference == 0
    }
}

/// One answer, sent whole before the connection closes.
public struct RemoteResponse: Equatable, Sendable {
    public var status: Int
    public var contentType: String
    public var body: Data

    public init(status: Int, contentType: String, body: Data) {
        self.status = status
        self.contentType = contentType
        self.body = body
    }

    public static func json(_ object: [String: Any], status: Int = 200) -> RemoteResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]))
            ?? Data("{}".utf8)
        return RemoteResponse(status: status, contentType: "application/json; charset=utf-8", body: body + Data("\n".utf8))
    }

    public static func failure(_ status: Int, _ message: String) -> RemoteResponse {
        json(["error": message], status: status)
    }

    public static func png(_ data: Data) -> RemoteResponse {
        RemoteResponse(status: 200, contentType: "image/png", body: data)
    }

    public func serialized() -> Data {
        let reasons = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found",
                       405: "Method Not Allowed", 409: "Conflict", 500: "Internal Server Error",
                       503: "Service Unavailable"]
        let head = "HTTP/1.1 \(status) \(reasons[status] ?? "Status")\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
