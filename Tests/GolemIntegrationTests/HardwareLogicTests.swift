import Foundation
import JavaScriptCore
import Testing
@testable import golemd

// The web console's hardware logic, run in JavaScriptCore straight from the bundled `index.html`,
// so the tests cover the code the browser gets.

/// The `hardware-logic` block of the bundled page, loaded into a fresh JavaScript context.
struct HardwareLogic {
    let context: JSContext

    /// The text between the `hardware-logic start` and `hardware-logic end` comments of the page.
    static func block() throws -> String {
        let page = String(decoding: PackageResources.index_html, as: UTF8.self)
        let start = try #require(page.range(of: "// hardware-logic start"), "no hardware-logic start marker")
        let end = try #require(page.range(of: "// hardware-logic end"), "no hardware-logic end marker")
        try #require(start.upperBound <= end.lowerBound, "markers out of order")
        return String(page[start.upperBound..<end.lowerBound])
    }

    init() throws {
        let context = try #require(JSContext())
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        context.evaluateScript("\"use strict\";\n" + (try Self.block()))
        try #require(failure == nil, "hardware-logic block threw: \(failure ?? "")")
        let dom = context.evaluateScript("typeof document")?.toString()
        try #require(dom == "undefined")
        self.context = context
    }

    /// Runs `expression`, which must produce a JSON-serialisable value, and decodes it.
    func eval<T: Decodable>(_ expression: String, as: T.Type = T.self) throws -> T {
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        let json = context.evaluateScript("JSON.stringify(\(expression))")?.toString() ?? "null"
        try #require(failure == nil, "\(expression): \(failure ?? "")")
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}

/// A `hardware` object with every item set to `value` (`true`, `false` or `null`), as JavaScript.
private func hw(_ value: String) -> String {
    "{battery:\(value),lid:\(value),built_in_display:\(value),built_in_input:\(value),built_in_mic:\(value)}"
}

/// The three ways an item can read, plus a report with no `hardware` key at all.
private let present = hw("true"), absent = hw("false"), unknown = hw("null"), missing = "undefined"

/// A status report with headless mode on and each listed protection enabled, active and applied or not.
private func report(hardware: String, applied: [String: Bool], mode: Bool = true) -> String {
    let prots = ["display", "input", "mic"].map { key in
        guard let a = applied[key] else { return "\(key):{enabled:false,active:false,applied:false,reason:null}" }
        return "\(key):{enabled:true,active:true,applied:\(a),reason:null}"
    }.joined(separator: ",")
    let hwPart = hardware == missing ? "" : ",hardware:\(hardware)"
    return "{headless_mode:\(mode),protections:{\(prots)}\(hwPart)}"
}

private let allApplied = ["display": true, "input": true, "mic": true]

@Suite("Web console hardware logic")
struct HardwareLogicTests {
    @Test("battery shows unless absent", arguments: [(present, true), (absent, false), (unknown, true), (missing, true)])
    func battery(_ h: String, _ shown: Bool) throws {
        #expect(try HardwareLogic().eval("hasBattery(\(h))", as: Bool.self) == shown)
    }

    @Test("the mode note leaves out the lid only when the Mac has none",
          arguments: [(present, "Keeps the Mac awake with the lid closed."), (absent, "Keeps the Mac awake."),
                      (unknown, "Keeps the Mac awake with the lid closed."),
                      (missing, "Keeps the Mac awake with the lid closed.")])
    func mode(_ h: String, _ note: String) throws {
        #expect(try HardwareLogic().eval("modeNote(\(h))", as: String.self) == note)
    }

    @Test("a protection hides only when its device is absent",
          arguments: [(present, ["display", "input", "mic"]), (absent, []), (unknown, ["display", "input", "mic"]),
                      (missing, ["display", "input", "mic"])])
    func protections(_ h: String, _ keys: [String]) throws {
        #expect(try HardwareLogic().eval("shownProtections(\(h)).map(p => p.key)", as: [String].self) == keys)
    }

    @Test("each protection follows its own device")
    func perDevice() throws {
        let js = try HardwareLogic()
        let mixed = "{battery:true,lid:true,built_in_display:false,built_in_input:null,built_in_mic:true}"
        #expect(try js.eval("shownProtections(\(mixed)).map(p => p.key)", as: [String].self) == ["input", "mic"])
        let noMic = "{battery:null,lid:null,built_in_display:true,built_in_input:true,built_in_mic:false}"
        #expect(try js.eval("shownProtections(\(noMic)).map(p => p.key)", as: [String].self) == ["display", "input"])
    }

    @Test("the state line is unchanged when hardware is present, unknown or missing", arguments: [present, unknown, missing])
    func stateToday(_ h: String) throws {
        let js = try HardwareLogic()
        #expect(try js.eval("stateLine(\(report(hardware: h, applied: allApplied)))", as: String.self)
                == "<strong>Held awake</strong> · all Protections applied")
        #expect(try js.eval("stateLine(\(report(hardware: h, applied: ["display": true, "mic": true])))", as: String.self)
                == "<strong>Held awake</strong> · 2 Protections applied")
        #expect(try js.eval("stateLine(\(report(hardware: h, applied: ["display": true, "mic": false])))", as: String.self)
                == "<strong>Held awake</strong> · 1 of 2 Protections applied")
        #expect(try js.eval("stateLine(\(report(hardware: h, applied: [:])))", as: String.self)
                == "<strong>Held awake</strong> · no Protections enabled")
        #expect(try js.eval("stateLine(\(report(hardware: h, applied: allApplied, mode: false)))", as: String.self)
                == "<strong>Sleeps normally</strong> · Headless Mode is off")
    }

    @Test("the state line counts only the protections shown")
    func stateCountsShown() throws {
        let js = try HardwareLogic()
        // A desktop with no built-in display or input: the mic alone applied reads "all".
        let desktop = "{battery:false,lid:false,built_in_display:false,built_in_input:false,built_in_mic:true}"
        #expect(try js.eval("stateLine(\(report(hardware: desktop, applied: ["mic": true])))", as: String.self)
                == "<strong>Held awake</strong> · all Protections applied")
        // A stale applied flag on a hidden protection is not counted.
        #expect(try js.eval("stateLine(\(report(hardware: desktop, applied: ["display": true, "mic": false])))",
                            as: String.self) == "<strong>Held awake</strong> · 0 of 1 Protections applied")
        let twoShown = "{battery:true,lid:true,built_in_display:false,built_in_input:true,built_in_mic:true}"
        #expect(try js.eval("stateLine(\(report(hardware: twoShown, applied: ["input": true, "mic": true])))",
                            as: String.self) == "<strong>Held awake</strong> · all Protections applied")
        #expect(try js.eval("stateLine(\(report(hardware: twoShown, applied: ["input": true])))", as: String.self)
                == "<strong>Held awake</strong> · 1 Protections applied")
    }

    @Test("the state line leaves out the protections clause when none is shown")
    func stateNoneShown() throws {
        let js = try HardwareLogic()
        #expect(try js.eval("stateLine(\(report(hardware: absent, applied: allApplied)))", as: String.self)
                == "<strong>Held awake</strong>")
        #expect(try js.eval("stateLine(\(report(hardware: absent, applied: allApplied, mode: false)))", as: String.self)
                == "<strong>Sleeps normally</strong> · Headless Mode is off")
    }
}
