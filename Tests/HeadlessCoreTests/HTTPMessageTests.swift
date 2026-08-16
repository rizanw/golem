import Foundation
import Testing
@testable import HeadlessCore

private func bytes(_ s: String) -> Data { Data(s.utf8) }

private func post(_ body: String, extra: String = "") -> Data {
    bytes("POST /api/login HTTP/1.1\r\nHost: mac.local:8420\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\(extra)\r\n\(body)")
}

/// Near-valid requests with random lengths, truncations and limit-breaking parts, plus pure noise.
private func randomMessage(_ g: inout SeededRandom) -> Data {
    if Int.random(in: 0..<5, using: &g) == 0 {
        return Data((0..<Int.random(in: 0...(HTTPMessage.maxMessageBytes + 100), using: &g)).map { _ in
            UInt8.random(in: .min ... .max, using: &g)
        })
    }
    let method = ["GET", "POST", "PUT", "get", "DELETE"].randomElement(using: &g)!
    var head = "\(method) \(["/", "/api/status", "x", "/a?b=c"].randomElement(using: &g)!) \(["HTTP/1.1", "HTTP/1.0", "HTTP/2"].randomElement(using: &g)!)\r\nHost: h\r\n"
    let padding = [0, 10, 4000, 8100, 9000].randomElement(using: &g)!
    if padding > 0 { head += "X-Pad: \(String(repeating: "p", count: padding))\r\n" }
    let bodyLen = [0, 1, 100, 4096, 4097, 6000].randomElement(using: &g)!
    let declared = [bodyLen, bodyLen, bodyLen + 1, max(0, bodyLen - 1)].randomElement(using: &g)!
    switch Int.random(in: 0..<6, using: &g) {
    case 0: break                                          // no Content-Length
    case 1: head += "Transfer-Encoding: chunked\r\n"
    case 2: head += "Content-Length: +\(declared)\r\n"
    case 3: head += "Content-Length: \(declared)\r\nContent-Length: \(declared + 1)\r\n"
    default: head += "Content-Length: \(declared)\r\n"
    }
    var d = bytes(head + "\r\n") + Data(repeating: 0x61, count: bodyLen)
    if Bool.random(using: &g) { d = d.prefix(Int.random(in: 0...d.count, using: &g)) }
    return d
}

@Suite("The HTTP parser stays within its limits")
struct HTTPMessageTests {
    @Test(arguments: propertySeeds)
    func staysWithinLimits(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let d = randomMessage(&g)
            switch HTTPMessage.parse(d) {
            case .request(let r):
                let declared = r.header("content-length").flatMap { Int($0) } ?? 0
                #expect(r.body.count == declared)
                #expect(r.body.count <= HTTPMessage.maxBodyBytes)
                #expect(r.header("transfer-encoding") == nil)
                #expect(!["POST", "PUT", "PATCH"].contains(r.method) || r.header("content-length") != nil)
            case .needMoreBytes:
                // Never asks to buffer past the limits.
                #expect(d.count < HTTPMessage.maxMessageBytes)
            case .error:
                break
            }
        }
    }

    @Test(arguments: propertySeeds)
    func everyPrefixOfAValidRequestNeedsMoreBytes(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<20 {
            let body = String(repeating: "b", count: Int.random(in: 0...HTTPMessage.maxBodyBytes, using: &g))
            let m = post(body)
            for cut in [0, 1, m.count / 2, m.count - body.utf8.count - 1, m.count - 1] where cut >= 0 && cut < m.count {
                #expect(HTTPMessage.parse(m.prefix(cut)) == .needMoreBytes)
            }
            guard case .request(let r) = HTTPMessage.parse(m + bytes("trailing junk")) else {
                Issue.record("valid request not parsed"); continue
            }
            #expect(r.body == bytes(body))
        }
    }

    @Test func parsesAPost() throws {
        guard case .request(let r) = HTTPMessage.parse(post(#"{"password":"x"}"#, extra: "Origin: http://mac.local:8420\r\n")) else {
            Issue.record("not parsed"); return
        }
        #expect(r.method == "POST")
        #expect(r.target == "/api/login")
        #expect(r.path == "/api/login")
        #expect(r.header("CONTENT-TYPE") == "application/json")
        #expect(r.header("origin") == "http://mac.local:8420")
        #expect(r.body == bytes(#"{"password":"x"}"#))
        #expect(r.body.startIndex == 0)
    }

    @Test func getNeedsNoContentLength() {
        guard case .request(let r) = HTTPMessage.parse(bytes("GET /?a=1 HTTP/1.1\r\nHost: h\r\n\r\n")) else {
            Issue.record("not parsed"); return
        }
        #expect(r.path == "/")
        #expect(r.body.isEmpty)
    }

    @Test func headerLimitIs8KB() {
        func get(totalHead: Int) -> Data {
            let base = "GET / HTTP/1.1\r\nX: \r\n\r\n"
            return bytes("GET / HTTP/1.1\r\nX: \(String(repeating: "a", count: totalHead - base.utf8.count))\r\n\r\n")
        }
        #expect(get(totalHead: 8192).count == 8192)
        if case .request = HTTPMessage.parse(get(totalHead: 8192)) {} else { Issue.record("8192-byte head refused") }
        #expect(HTTPMessage.parse(get(totalHead: 8193)) == .error(.headersTooLarge))
        #expect(HTTPMessage.parse(Data(repeating: 0x61, count: 8192)) == .error(.headersTooLarge))
        #expect(HTTPMessage.parse(Data(repeating: 0x61, count: 8191)) == .needMoreBytes)
    }

    @Test func bodyLimits() {
        if case .request = HTTPMessage.parse(post(String(repeating: "a", count: 4096))) {} else { Issue.record("4096 refused") }
        #expect(HTTPMessage.parse(post(String(repeating: "a", count: 4097))) == .error(.bodyTooLarge))
        // 413 is decided from the header alone, before the body arrives.
        #expect(HTTPMessage.parse(bytes("POST / HTTP/1.1\r\nContent-Length: 99999999999999999999999\r\n\r\n")) == .error(.bodyTooLarge))
        #expect(HTTPMessage.parse(bytes("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")) == .error(.bodyTooLarge))
        #expect(HTTPMessage.parse(bytes("GET / HTTP/1.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 1\r\n\r\na")) == .error(.bodyTooLarge))
    }

    @Test func postWithoutContentLengthIs411() {
        #expect(HTTPMessage.parse(bytes("POST /api/login HTTP/1.1\r\nHost: h\r\n\r\n")) == .error(.lengthRequired))
    }

    @Test func checkOrderIs431Then413Then411() {
        let big = "X: \(String(repeating: "a", count: 9000))\r\n"
        #expect(HTTPMessage.parse(bytes("POST / HTTP/1.1\r\n\(big)Transfer-Encoding: chunked\r\n\r\n")) == .error(.headersTooLarge))
        #expect(HTTPMessage.parse(bytes("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")) == .error(.bodyTooLarge))
    }

    @Test(arguments: [
        "GET / HTTP/1.1\r\nno colon\r\n\r\n",
        "GET /\r\n\r\n",
        "GET / HTTP/2\r\n\r\n",
        "GET relative HTTP/1.1\r\n\r\n",
        "get / HTTP/1.1\r\n\r\n",
        "GET / HTTP/1.1\r\nBad Name: x\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: +1\r\n\r\na",
        "POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab",
        "POST / HTTP/1.1\r\nContent-Length: \r\n\r\n",
    ])
    func malformedIs400(raw: String) {
        #expect(HTTPMessage.parse(bytes(raw)) == .error(.badRequest))
    }

    @Test func statusCodes() {
        #expect([HTTPParseError.headersTooLarge, .bodyTooLarge, .lengthRequired, .badRequest].map(\.status) == [431, 413, 411, 400])
    }
}
