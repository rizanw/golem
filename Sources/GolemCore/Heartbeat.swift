import Foundation

/// Heartbeat URL rules: pure validation and masking, no system calls.
public enum HeartbeatURL {
    /// The trimmed input when it is a valid http or https address, unchanged otherwise.
    /// A refusal never carries the entered text, so a mistyped secret is not echoed back.
    public static func validate(_ raw: String) -> Result<String, CommandError> {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return .failure(.heartbeatNotHTTP) }
        guard !s.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains) else {
            return .failure(.heartbeatHasSpaces)
        }
        guard let url = URL(string: s) else { return .failure(.heartbeatNotRoundTrip) }
        guard let host = url.host, !host.isEmpty else { return .failure(.heartbeatNoHost) }
        guard url.absoluteString == s else { return .failure(.heartbeatNotRoundTrip) }
        return .success(s)
    }

    /// The host alone, e.g. `"hc-ping.com"`; `"(hidden)"` when `url` has no parseable host.
    public static func mask(_ url: String) -> String {
        let s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: s)?.host, !host.isEmpty else { return hidden }
        return host
    }

    public static let hidden = "(hidden)"
}

extension CommandError {
    /// The fixed text of a Heartbeat refusal, nil for other errors.
    public var heartbeatReason: String? {
        switch self {
        case .heartbeatNotHTTP: "must start with http:// or https://"
        case .heartbeatNoHost: "must include a host name"
        case .heartbeatHasSpaces: "must not contain spaces"
        case .heartbeatNotRoundTrip: "is not a valid URL"
        case .heartbeatOff: "Heartbeat is off"
        case .thresholdOutOfRange, .passwordTooShort,
             .noBattery, .noBuiltInDisplay, .noBuiltInInput, .noBuiltInMic: nil
        }
    }

    /// The owner-facing sentence for a Heartbeat refusal: the URL reasons read
    /// "Heartbeat URL must …"; `heartbeatOff` stands alone.
    public var heartbeatMessage: String? {
        guard let reason = heartbeatReason else { return nil }
        return self == .heartbeatOff ? reason : "Heartbeat URL \(reason)"
    }
}

/// The Heartbeat row of the status report. Carries the masked host, never the URL.
/// Wire: `{"on":true,"host":"hc-ping.com","last_success_at":"…"|null}`, every key present.
public struct HeartbeatStatus: Codable, Equatable, Sendable {
    public var on: Bool
    /// `HeartbeatURL.mask` of the saved URL; null when off.
    public var host: String?
    /// The last 2xx reply to a scheduled or test send for the current URL, or null.
    public var lastSuccessAt: Date?

    public init(on: Bool, host: String?, lastSuccessAt: Date?) {
        self.on = on
        self.host = host
        self.lastSuccessAt = lastSuccessAt
    }

    /// Off with no success yet: the value until the Controller fills it.
    public static let off = HeartbeatStatus(on: false, host: nil, lastSuccessAt: nil)

    enum CodingKeys: String, CodingKey {
        case on, host
        case lastSuccessAt = "last_success_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(on, forKey: .on)
        try c.encode(host, forKey: .host)
        try c.encode(lastSuccessAt, forKey: .lastSuccessAt)
    }
}

/// The outcome of one test send. No URL text, so it can be shown and logged as is.
/// Wire: `{"type":"success","status":200}`, `{"type":"http_status","status":404}`,
/// `{"type":"redirect_refused","status":302}`, `{"type":"timed_out"}`, `{"type":"failed"}`, `{"type":"abandoned"}`.
public enum HeartbeatTestResult: Codable, Equatable, Sendable {
    case success(status: Int)
    case httpStatus(Int)
    case redirectRefused(status: Int)
    case timedOut
    case failed
    case abandoned

    enum CodingKeys: String, CodingKey { case type, status }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let (type, status): (String, Int?) = switch self {
        case .success(let s): ("success", s)
        case .httpStatus(let s): ("http_status", s)
        case .redirectRefused(let s): ("redirect_refused", s)
        case .timedOut: ("timed_out", nil)
        case .failed: ("failed", nil)
        case .abandoned: ("abandoned", nil)
        }
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(status, forKey: .status)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "success": self = .success(status: try c.decode(Int.self, forKey: .status))
        case "http_status": self = .httpStatus(try c.decode(Int.self, forKey: .status))
        case "redirect_refused": self = .redirectRefused(status: try c.decode(Int.self, forKey: .status))
        case "timed_out": self = .timedOut
        case "failed": self = .failed
        case "abandoned": self = .abandoned
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown heartbeat result \(type)")
        }
    }
}

extension HeartbeatTestResult {
    /// True only for a 2xx reply.
    public var succeeded: Bool {
        if case .success = self { return true }
        return false
    }

    /// The owner-facing line for a test send; never carries URL text.
    public var message: String {
        switch self {
        case .success(let s): "Heartbeat sent: the service answered \(s)"
        case .httpStatus(let s): "HTTP \(s)"
        case .redirectRefused(let s): "redirect not followed (HTTP \(s))"
        case .timedOut: "timed out after 30 s"
        case .failed: "could not reach the service"
        case .abandoned: "the Heartbeat_URL changed or was cleared; test abandoned"
        }
    }
}
