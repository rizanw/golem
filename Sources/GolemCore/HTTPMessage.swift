import Foundation

/// One header line, name lower-cased.
public struct HTTPHeader: Equatable, Sendable {
    public var name: String
    public var value: String
    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// A complete, size-checked HTTP/1.x request.
public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    /// The request target as sent, e.g. `/api/status?x=1`.
    public var target: String
    public var headers: [HTTPHeader]
    /// Exactly `Content-Length` bytes (empty when there is none).
    public var body: Data

    public init(method: String, target: String, headers: [HTTPHeader], body: Data) {
        self.method = method
        self.target = target
        self.headers = headers
        self.body = body
    }

    /// The first value of header `name` (case-insensitive).
    public func header(_ name: String) -> String? {
        let n = name.lowercased()
        return headers.first { $0.name == n }?.value
    }

    /// `target` without its query string.
    public var path: String { String(target.prefix { $0 != "?" }) }
}

/// Why a request was refused; every case closes the connection.
public enum HTTPParseError: Error, Equatable, Sendable {
    case headersTooLarge   // 431
    case bodyTooLarge      // 413, also any Transfer-Encoding
    case lengthRequired    // 411
    case badRequest        // 400

    public var status: Int {
        switch self {
        case .headersTooLarge: 431
        case .bodyTooLarge: 413
        case .lengthRequired: 411
        case .badRequest: 400
        }
    }
}

public enum HTTPParseResult: Equatable, Sendable {
    case request(HTTPRequest)
    case needMoreBytes
    case error(HTTPParseError)
}

/// Bounded HTTP/1.x request parser.
public enum HTTPMessage {
    /// Request line plus headers plus the blank line.
    public static let maxHeaderBytes = 8 * 1024
    public static let maxBodyBytes = 4 * 1024
    /// A caller never needs to buffer more than this: `parse` answers before reaching it.
    public static let maxMessageBytes = maxHeaderBytes + maxBodyBytes

    private static let terminator = Data("\r\n\r\n".utf8)
    private static let bodyMethods: Set<String> = ["POST", "PUT", "PATCH"]

    /// Parses the bytes read so far. Checks run in order: 431, then 413, then 411.
    /// Bytes after the body are ignored (`Connection: close`, no pipelining).
    public static func parse(_ buffer: Data) -> HTTPParseResult {
        let buf = Data(buffer)   // zero-based indices
        let searchEnd = min(buf.count, maxHeaderBytes)
        guard let r = buf.range(of: terminator, in: 0..<searchEnd) else {
            return buf.count >= maxHeaderBytes ? .error(.headersTooLarge) : .needMoreBytes
        }
        let headEnd = r.upperBound

        guard let head = String(data: buf[0..<r.lowerBound], encoding: .isoLatin1) else { return .error(.badRequest) }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3,
              let method = requestLine.first, !method.isEmpty, method.allSatisfy({ $0.isASCII && $0.isUppercase }),
              requestLine[1].hasPrefix("/"),
              requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0" else { return .error(.badRequest) }

        var headers: [HTTPHeader] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .error(.badRequest) }
            let name = line[..<colon]
            guard !name.isEmpty, name.allSatisfy(isTokenChar) else { return .error(.badRequest) }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            headers.append(HTTPHeader(name: name.lowercased(), value: value))
        }

        if headers.contains(where: { $0.name == "transfer-encoding" }) { return .error(.bodyTooLarge) }
        let lengths = headers.filter { $0.name == "content-length" }.map(\.value)
        let length: Int
        if let first = lengths.first {
            guard lengths.allSatisfy({ $0 == first }), !first.isEmpty, first.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return .error(.badRequest)
            }
            guard let n = Int(first), n <= maxBodyBytes else { return .error(.bodyTooLarge) }
            length = n
        } else {
            if bodyMethods.contains(String(method)) { return .error(.lengthRequired) }
            length = 0
        }

        guard buf.count >= headEnd + length else { return .needMoreBytes }
        return .request(HTTPRequest(method: String(method), target: String(requestLine[1]),
                                    headers: headers, body: Data(buf[headEnd..<(headEnd + length)])))
    }

    private static func isTokenChar(_ c: Character) -> Bool {
        guard c.isASCII, let a = c.asciiValue, a > 32, a < 127 else { return false }
        return !"()<>@,;:\\\"/[]?={}".contains(c)
    }
}
