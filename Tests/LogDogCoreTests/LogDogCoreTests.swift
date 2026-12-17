import XCTest
@testable import LogDogCore

final class ParserTests: XCTestCase {
    func testNewOSTraceFormat() {
        let line = "Dec 16 10:44:21.123456 SpringBoard(FrontBoard)[57] <Notice>: hello world"
        guard case .entry(let e) = SyslogParser.parse(line) else { return XCTFail("not parsed") }
        XCTAssertEqual(e.timeText, "12-16 10:44:21.123")
        XCTAssertEqual(e.process, "SpringBoard")
        XCTAssertEqual(e.image, "FrontBoard")
        XCTAssertEqual(e.pid, 57)
        XCTAssertEqual(e.level, .notice)
        XCTAssertEqual(e.message, "hello world")
        XCTAssertEqual(e.device, "")
    }

    func testLegacyFormatWithDevice() {
        let line = "Jan  5 09:01:02 iPhone MyApp[1234] <Error>: boom: [x]"
        guard case .entry(let e) = SyslogParser.parse(line) else { return XCTFail("not parsed") }
        XCTAssertEqual(e.timeText, "01-05 09:01:02.000")
        XCTAssertEqual(e.device, "iPhone")
        XCTAssertEqual(e.process, "MyApp")
        XCTAssertEqual(e.image, "")
        XCTAssertEqual(e.pid, 1234)
        XCTAssertEqual(e.level, .error)
        XCTAssertEqual(e.message, "boom: [x]")
    }

    func testANSIColors() {
        let line = "\u{1B}[0;37mDec 16 10:44:21.000001 \u{1B}[1;36mkernel\u{1B}[0;36m[0]\u{1B}[0m \u{1B}[0;32m<Notice>:\u{1B}[0m \u{1B}[0;37mmsg\u{1B}[0m\r"
        guard case .entry(let e) = SyslogParser.parse(line) else { return XCTFail("not parsed") }
        XCTAssertEqual(e.process, "kernel")
        XCTAssertEqual(e.pid, 0)
        XCTAssertEqual(e.message, "msg")
    }

    func testVisDecode() {
        // "中" = E4 B8 AD → \M-d \M-8 \M--
        let line = "Dec 16 10:44:21 iPhone App[1] <Notice>: \\M-d\\M-8\\M--文"
        guard case .entry(let e) = SyslogParser.parse(line) else { return XCTFail("not parsed") }
        XCTAssertEqual(e.message, "中文")
    }

    func testStatusLines() {
        guard case .status(let c, let u) = SyslogParser.parse("[connected:00008030-ABC]") else { return XCTFail() }
        XCTAssertTrue(c)
        XCTAssertEqual(u, "00008030-ABC")
        guard case .status(false, _) = SyslogParser.parse("[disconnected:00008030-ABC]") else { return XCTFail() }
    }

    func testStreamDecoderMultilineAndSplitChunks() {
        let d = SyslogStreamDecoder()
        let text = "Dec 16 10:44:21.000000 A[1] <Notice>: first\ncontinued\nDec 16 10:44:22.000000 B[2] <Error>: second\n"
        let bytes = Array(text.utf8)
        var entries: [LogEntry] = []
        // 每次喂 7 个字节，模拟半行
        var i = 0
        while i < bytes.count {
            let chunk = Array(bytes[i..<min(i + 7, bytes.count)])
            for ev in chunk.withUnsafeBytes({ d.feed($0, hostTime: 1) }) {
                if case .entries(let es) = ev { entries += es }
            }
            i += 7
        }
        if let p = d.flush() { entries.append(p) }
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].message, "first\ncontinued")
        XCTAssertEqual(entries[1].process, "B")
        XCTAssertEqual(entries[1].level, .error)
    }

    func testExportRoundTrip() {
        let e = LogEntry(level: .warning, pid: 42, timeText: "12-16 10:44:21.123",
                         process: "My App", image: "CFNetwork", message: "hi <there>: x")
        let line = LogExporter.textLine(e)
        XCTAssertEqual(line, "12-16 10:44:21.123 [42] My App(CFNetwork) <Warning>: hi <there>: x")
        guard case .entry(let r) = SyslogParser.parse(line) else { return XCTFail("not parsed") }
        XCTAssertEqual(r.process, "My App")
        XCTAssertEqual(r.image, "CFNetwork")
        XCTAssertEqual(r.pid, 42)
        XCTAssertEqual(r.level, .warning)
        XCTAssertEqual(r.message, "hi <there>: x")
        XCTAssertEqual(r.timeText, "12-16 10:44:21.123")
    }

    func testJSONEscape() {
        let e = LogEntry(message: "a\"b\\c\nd\u{1}")
        XCTAssertTrue(LogExporter.jsonLine(e).contains(#""message":"a\"b\\c\nd\u0001""#))
    }
}

final class FilterTests: XCTestCase {
    let entries: [LogEntry] = [
        LogEntry(level: .debug, pid: 1, hostTime: 100, process: "SpringBoard", image: "FrontBoard", message: "scene update"),
        LogEntry(level: .error, pid: 2, hostTime: 200, process: "MyApp", image: "CFNetwork", message: "Task <ABC> HTTP load failed"),
        LogEntry(level: .notice, pid: 2, hostTime: 300, process: "MyApp", image: "", message: "登录成功 user=42"),
        LogEntry(level: .fault, pid: 3, hostTime: 400, process: "backboardd", image: "", message: "fault happened"),
    ]

    func run(_ q: String, _ configure: (inout LogFilter) -> Void = { _ in }) throws -> [Int32] {
        var f = LogFilter(query: q)
        configure(&f)
        let c = try f.compile()
        return entries.filter { c.matches($0, now: 450) }.map(\.pid)
    }

    func testFreeText() throws {
        XCTAssertEqual(try run("http"), [2])
        XCTAssertEqual(try run("HTTP failed"), [2])
        XCTAssertEqual(try run("登录"), [2])
        XCTAssertEqual(try run("\"load failed\""), [2])
        XCTAssertEqual(try run("myapp"), [2, 2]) // 也匹配进程名
    }

    func testCaseSensitive() throws {
        XCTAssertEqual(try run("http") { $0.caseSensitive = true }, [])
        XCTAssertEqual(try run("HTTP") { $0.caseSensitive = true }, [2])
    }

    func testFields() throws {
        XCTAssertEqual(try run("proc:myapp"), [2, 2])
        XCTAssertEqual(try run("proc=MyApp"), [2, 2])
        XCTAssertEqual(try run("proc:spring proc:backboard"), [1, 3]) // 同字段 OR
        XCTAssertEqual(try run("proc:myapp image:cfnet"), [2])       // 不同字段 AND
        XCTAssertEqual(try run("pid:3"), [3])
        XCTAssertEqual(try run("-proc:myapp"), [1, 3])
        XCTAssertEqual(try run("-pid:1 -pid:3"), [2, 2])
    }

    func testLevel() throws {
        XCTAssertEqual(try run("level:e"), [2, 3])
        XCTAssertEqual(try run("level=error"), [2])
        XCTAssertEqual(try run("") { $0.minLevel = .notice }, [2, 2, 3])
    }

    func testRegex() throws {
        XCTAssertEqual(try run("/user=\\d+/"), [2])
        XCTAssertEqual(try run("msg~^scene"), [1])
        XCTAssertEqual(try run("proc:/^back/"), [3])
        XCTAssertEqual(try run("^task") { $0.regexMode = true }, [2])
        XCTAssertThrowsError(try run("/([/"))
    }

    func testAge() throws {
        XCTAssertEqual(try run("age:100s"), [3])
        XCTAssertEqual(try run("age:200s"), [2, 3])
        XCTAssertEqual(try run("age:6m"), [1, 2, 2, 3])
    }

    func testProcessPicker() throws {
        XCTAssertEqual(try run("") { $0.processes = ["MyApp", "backboardd"] }, [2, 2, 3])
    }

    func testUnknownKeyIsPlainWord() throws {
        XCTAssertNoThrow(try run("http://x"))
        XCTAssertEqual(try run("http://x"), [])
    }

    func testMarkersAlwaysShown() throws {
        let c = try LogFilter(query: "nothing-matches").compile()
        XCTAssertTrue(c.matches(.marker("disconnected")))
    }

    func testHighlight() throws {
        let c = try LogFilter(query: "fail /HT+P/").compile()
        let ranges = c.highlightRanges(in: "Task <ABC> HTTP load failed")
        XCTAssertEqual(Set(ranges.map { $0.location }), [11, 21])
    }
}

final class StoreTests: XCTestCase {
    func testAppendTrimAndFilter() throws {
        var s = LogStore(capacity: 20_000)
        let many = (0..<50_000).map { i in
            LogEntry(level: i % 10 == 0 ? .error : .info, pid: Int32(i), process: "P\(i % 3)", message: "line \(i)")
        }
        s.append(contentsOf: many)
        XCTAssertEqual(s.count, 50_000)
        XCTAssertEqual(s[49_999].message, "line 49999")
        XCTAssertTrue(s.trim())
        XCTAssertLessThanOrEqual(s.count, 20_000 + LogStore.chunkSize)
        XCTAssertEqual(s[s.endSeq - 1].message, "line 49999")
        XCTAssertNil(s.entry(0))

        let f = try LogFilter(minLevel: .error).compile()
        let r = s.filter(f)
        XCTAssertEqual(r.count, s.count / 10)
        XCTAssertEqual(r, r.sorted())
        XCTAssertTrue(r.allSatisfy { s[$0].level == .error })
    }

    func testFilterPerformance() throws {
        var s = LogStore()
        s.append(contentsOf: (0..<300_000).map { i in
            LogEntry(level: .notice, pid: Int32(i % 500), process: "Proc\(i % 50)",
                     message: "some fairly typical log message number \(i) with payload")
        })
        let f = try LogFilter(query: "payload proc:proc4 -pid:7").compile()
        measure { _ = s.filter(f) }
    }
}

final class FinderTests: XCTestCase {
    func testPlainCaseInsensitive() throws {
        let f = try TextFinder(query: "http")
        XCTAssertTrue(f.matches(LogEntry(process: "A", message: "GET HTTP 200")))
        XCTAssertFalse(f.matches(LogEntry(process: "A", message: "nothing")))
        XCTAssertTrue(f.matches(LogEntry(process: "httpd", message: "x")))
        XCTAssertEqual(f.ranges(in: "http HTTP xhttp").map(\.location), [0, 5, 11])
    }

    func testCaseSensitiveAndChinese() throws {
        let f = try TextFinder(query: "Error", caseSensitive: true)
        XCTAssertFalse(f.matchText("error"))
        XCTAssertTrue(f.matchText("an Error"))
        let c = try TextFinder(query: "登录")
        XCTAssertEqual(c.ranges(in: "用户登录成功，再次登录").map(\.location), [2, 9])
    }

    func testRegex() throws {
        let f = try TextFinder(query: "id=\\d+", regex: true)
        XCTAssertEqual(f.ranges(in: "id=12 id=x id=3").count, 2)
        XCTAssertThrowsError(try TextFinder(query: "([", regex: true))
    }

    func testSearchKeepsOrderAndParallel() throws {
        var s = LogStore()
        s.append(contentsOf: (0..<100_000).map { LogEntry(message: $0 % 7 == 0 ? "hit \($0)" : "miss") })
        let f = try TextFinder(query: "HIT")
        let seqs = Array(s.seqRange)
        let r = f.search(seqs[...], in: s)
        XCTAssertEqual(r.count, (100_000 + 6) / 7)
        XCTAssertEqual(r, r.sorted())
        XCTAssertEqual(f.search(seqs[10..<20], in: s), [14])
    }
}

final class DeviceErrorTests: XCTestCase {
    func testTranslate() {
        XCTAssertEqual(DeviceErrors.translate("ERROR: Could not connect to lockdownd: -17"), DeviceErrors.lockdownHint(-17))
        XCTAssertTrue(DeviceErrors.translate("ERROR: Could not connect to lockdownd: -19")!.contains("信任"))
        XCTAssertNil(DeviceErrors.translate("Waiting for device with UDID 1234 to become available..."))
        XCTAssertNil(DeviceErrors.translate("[connected:00008030]"))
        XCTAssertNotNil(DeviceErrors.translate("ERROR: Could not start service com.apple.os_trace_relay."))
        XCTAssertFalse(DeviceErrors.translate("Could not start logger for udid 00008110-001")!.hasPrefix("Could"))
        XCTAssertEqual(DeviceErrors.translate("No device found. Plug in a device or pass UDID with -u to wait for device to be available."),
                       "找不到设备，请检查数据线连接")
    }
}
