import Foundation
import JavaScriptCore
import Testing
@testable import golemd

// The web console's session token code, run in JavaScriptCore straight from the bundled
// `index.html`, over a fake browser storage and a fake `fetch`.

/// The `session-logic` block of the bundled page in a fresh JavaScript context, with the fakes.
struct SessionLogic {
    let context: JSContext

    /// The text between the `session-logic start` and `session-logic end` comments of the page.
    static func block() throws -> String {
        let page = String(decoding: PackageResources.index_html, as: UTF8.self)
        let start = try #require(page.range(of: "// session-logic start"), "no session-logic start marker")
        let end = try #require(page.range(of: "// session-logic end"), "no session-logic end marker")
        try #require(start.upperBound <= end.lowerBound, "markers out of order")
        return String(page[start.upperBound..<end.lowerBound])
    }

    /// `fakeStorage(refuses)` throws from each method named in `refuses`. `fetch` records each call
    /// and stays unanswered until `answer(index, status)`.
    private static let fakes = """
        function fakeStorage(refuses = []) {
          const items = {};
          const guard = (name) => { if (refuses.includes(name)) throw new Error(name + " refused"); };
          return {
            items,
            getItem(k) { guard("getItem"); return k in items ? items[k] : null; },
            setItem(k, v) { guard("setItem"); items[k] = String(v); },
            removeItem(k) { guard("removeItem"); delete items[k]; },
          };
        }
        var tokens;
        var calls = [];
        function fetch(path, init) {
          return new Promise((resolve, reject) => { calls.push({ path, init, resolve, reject }); });
        }
        function answer(index, status) { calls[index].resolve({ status }); }
        """

    init() throws {
        context = try #require(JSContext())
        try run("\"use strict\";\n" + Self.fakes + "\n" + Self.block())
        try #require(context.evaluateScript("typeof document")?.toString() == "undefined")
    }

    /// Runs statements. Promise callbacks that are ready have run by the time this returns.
    func run(_ script: String) throws {
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        context.evaluateScript(script)
        try #require(failure == nil, "\(script.suffix(200)): \(failure ?? "")")
    }

    /// The string `expression` gives, or nil when it is null or undefined.
    func string(_ expression: String) throws -> String? {
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        let value = try #require(context.evaluateScript(expression))
        try #require(failure == nil, "\(expression): \(failure ?? "")")
        return value.isNull || value.isUndefined ? nil : value.toString()
    }
}

@Suite("Session logic: the token store")
struct TokenStoreTests {
    @Test func blockIsFreeOfTheDOM() throws {
        let block = try SessionLogic.block()
        #expect(!block.contains("document.") && !block.contains("window."))
    }

    @Test func keepsTheTokenUnderItsKeyAndForgetsIt() throws {
        let js = try SessionLogic()
        try js.run("var s = fakeStorage(); tokens = makeTokenStore(s);")
        #expect(try js.string("tokens.get()") == nil)
        try js.run("tokens.set('a')")
        #expect(try js.string("s.items.golem_session") == "a")
        #expect(try js.string("tokens.get()") == "a")
        try js.run("tokens.drop('a')")
        #expect(try js.string("tokens.get()") == nil)
        #expect(try js.string("s.items.golem_session") == nil)
    }

    @Test func readsTheStorageEveryTime() throws {
        let js = try SessionLogic()
        try js.run("var s = fakeStorage(); tokens = makeTokenStore(s); tokens.set('a'); s.items.golem_session = 'b';")
        #expect(try js.string("tokens.get()") == "b")
        // Signed out in another tab: this tab's memory must not bring the token back.
        try js.run("delete s.items.golem_session")
        #expect(try js.string("tokens.get()") == nil)
    }

    @Test(arguments: ["undefined", "null", "fakeStorage(['getItem', 'setItem', 'removeItem'])", "fakeStorage(['setItem'])"])
    func fallsBackToMemory(storage: String) throws {
        let js = try SessionLogic()
        try js.run("tokens = makeTokenStore(\(storage));")
        #expect(try js.string("tokens.get()") == nil)
        try js.run("tokens.set('a'); tokens.set('b'); tokens.drop('a');")
        #expect(try js.string("tokens.get()") == "b")
        try js.run("tokens.drop('b')")
        #expect(try js.string("tokens.get()") == nil)
    }

    @Test func aRefusedWriteDoesNotLeaveAnOlderTokenBehind() throws {
        let js = try SessionLogic()
        try js.run("var s = fakeStorage(['setItem']); s.items.golem_session = 'old'; tokens = makeTokenStore(s); tokens.set('new');")
        #expect(try js.string("tokens.get()") == "new")
        try js.run("tokens.drop('new')")
        #expect(try js.string("tokens.get()") == nil)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// For any order of sign-ins and drops, over two tabs sharing a storage or one tab without any,
    /// a drop removes the token only when it names the kept one.
    @Test(arguments: [1, 42, 0xDEAD_BEEF] as [UInt64], [true, false])
    func aDropOnlyRemovesTheTokenItNames(seed: UInt64, stored: Bool) throws {
        var g = Seeded(state: seed)
        let js = try SessionLogic()
        for _ in 0..<100 {
            try js.run(stored ? "var s = fakeStorage(); var tabs = [makeTokenStore(s), makeTokenStore(s)];"
                              : "var tabs = [makeTokenStore(null)];")
            var kept: String?
            var steps: [String] = []
            for _ in 0..<Int.random(in: 1...15, using: &g) {
                let tab = stored ? Int.random(in: 0...1, using: &g) : 0
                let token = ["a", "b", "c", "d"].randomElement(using: &g)!
                if Bool.random(using: &g) {
                    steps.append("tabs[\(tab)].set('\(token)')")
                    kept = token
                } else {
                    steps.append("tabs[\(tab)].drop('\(token)')")
                    if kept == token { kept = nil }
                }
                try js.run(steps.last!)
                for reader in 0..<(stored ? 2 : 1) {
                    #expect(try js.string("tabs[\(reader)].get()") == kept, "\(steps)")
                }
            }
        }
    }
}

@Suite("Session logic: requests")
struct APIFetchTests {
    private func signedIn(_ token: String?) throws -> SessionLogic {
        let js = try SessionLogic()
        try js.run("tokens = makeTokenStore(fakeStorage());")
        if let token { try js.run("tokens.set('\(token)')") }
        return js
    }

    @Test func sendsTheTokenNextToTheCallersOptions() throws {
        let js = try signedIn("a")
        try js.run("apiFetch('/api/command', { method: 'POST', body: '{}', headers: { 'Content-Type': 'application/json' } });")
        #expect(try js.string("calls[0].path") == "/api/command")
        #expect(try js.string("calls[0].init.method + calls[0].init.body") == "POST{}")
        #expect(try js.string("calls[0].init.headers['Content-Type']") == "application/json")
        #expect(try js.string("calls[0].init.headers.Authorization") == "Bearer a")
    }

    @Test func sendsNoHeaderWithoutAToken() throws {
        let js = try signedIn(nil)
        try js.run("apiFetch('/api/status');")
        #expect(try js.string("String('Authorization' in calls[0].init.headers)") == "false")
    }

    @Test(arguments: [(200, "a"), (204, "a"), (401, nil), (422, "a"), (429, "a"), (503, "a")] as [(Int, String?)])
    func onlyA401DropsTheToken(status: Int, left: String?) throws {
        let js = try signedIn("a")
        try js.run("var got = null; apiFetch('/api/status').then((r) => { got = r.status; }); answer(0, \(status));")
        #expect(try js.string("got") == "\(status)")
        #expect(try js.string("tokens.get()") == left)
    }

    @Test func aLate401KeepsANewerSignIn() throws {
        let js = try signedIn("old")
        try js.run("apiFetch('/api/status'); tokens.set('new'); answer(0, 401);")
        #expect(try js.string("tokens.get()") == "new")
        try js.run("apiFetch('/api/status');")
        #expect(try js.string("calls[1].init.headers.Authorization") == "Bearer new")
    }

    @Test func aNetworkErrorReachesTheCallerAndKeepsTheToken() throws {
        let js = try signedIn("a")
        try js.run("var failed = null; apiFetch('/api/status').catch((e) => { failed = e.message; }); calls[0].reject(new Error('offline'));")
        #expect(try js.string("failed") == "offline")
        #expect(try js.string("tokens.get()") == "a")
    }
}
