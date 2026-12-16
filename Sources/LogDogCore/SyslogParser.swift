import Foundation

/// 解析 idevicesyslog 的输出。同时支持两种格式：
///
/// libimobiledevice ≥ 1.4（os_trace_relay，带微秒、无设备名）：
///   `Dec 16 10:44:21.123456 SpringBoard(FrontBoard)[57] <Notice>: message`
/// 旧版（syslog_relay，带设备名）：
///   `Dec 16 10:44:21 iPhone SpringBoard(FrontBoard)[57] <Notice>: message`
///
/// 解析全部在字节层面完成，不用正则，单行开销在微秒级以下。
public enum SyslogLine {
    case entry(LogEntry)
    /// 不是日志头的行：多行消息的后续行
    case continuation(String)
    /// idevicesyslog 自己打印的 `[connected:UDID]` / `[disconnected:UDID]`
    case status(connected: Bool, udid: String)
    case empty
}

public enum SyslogParser {
    private static let monthTable: [UInt32: Int] = {
        let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        var d: [UInt32: Int] = [:]
        for (i, n) in names.enumerated() {
            let b = Array(n.utf8)
            d[UInt32(b[0]) << 16 | UInt32(b[1]) << 8 | UInt32(b[2])] = i + 1
        }
        return d
    }()

    @inline(__always)
    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

    /// 解析一行（不含换行符）。`hostTime` 为收到这一行的主机时间。
    public static func parse(_ line: UnsafeBufferPointer<UInt8>, hostTime: Double) -> SyslogLine {
        var n = line.count
        // 去掉行尾 \r（PTY 下可能出现）
        while n > 0 && (line[n - 1] == 0x0D || line[n - 1] == 0x00) { n -= 1 }
        if n == 0 { return .empty }

        // 需要预处理（ANSI 颜色码 / vis 编码）时拷贝一份处理后再解析
        var needsANSI = false
        var needsVis = false
        var i = 0
        while i < n {
            let c = line[i]
            if c == 0x1B { needsANSI = true }
            else if c == 0x5C /* \ */ && i + 2 < n && line[i + 1] == 0x4D /* M */ && (line[i + 2] == 0x2D || line[i + 2] == 0x5E) { needsVis = true }
            i += 1
        }
        if needsANSI || needsVis {
            var bytes = Array(UnsafeBufferPointer(rebasing: line[0..<n]))
            if needsANSI { bytes = stripANSI(bytes) }
            if needsVis { bytes = visDecode(bytes) }
            return bytes.withUnsafeBufferPointer { parseClean($0, hostTime: hostTime) }
        }
        return parseClean(UnsafeBufferPointer(rebasing: line[0..<n]), hostTime: hostTime)
    }

    public static func parse(_ line: String, hostTime: Double = 0) -> SyslogLine {
        var s = line
        return s.withUTF8 { parse($0, hostTime: hostTime) }
    }

    private static func parseClean(_ b: UnsafeBufferPointer<UInt8>, hostTime: Double) -> SyslogLine {
        let n = b.count
        if n == 0 { return .empty }

        // [connected:UDID] / [disconnected:UDID]
        if b[0] == 0x5B /* [ */ && b[n - 1] == 0x5D /* ] */ {
            let s = String(decoding: b, as: UTF8.self)
            if s.hasPrefix("[connected:") {
                return .status(connected: true, udid: String(s.dropFirst(11).dropLast()))
            }
            if s.hasPrefix("[disconnected:") {
                return .status(connected: false, udid: String(s.dropFirst(14).dropLast()))
            }
        }

        guard let entry = parseHeader(b, hostTime: hostTime) ?? parseExported(b, hostTime: hostTime) else {
            return .continuation(String(decoding: b, as: UTF8.self))
        }
        return .entry(entry)
    }

    private static func parseHeader(_ b: UnsafeBufferPointer<UInt8>, hostTime: Double) -> LogEntry? {
        let n = b.count
        // "Mmm dd HH:MM:SS" 共 15 字节
        guard n >= 20,
              b[3] == 0x20, b[6] == 0x20, b[9] == 0x3A, b[12] == 0x3A,
              let month = monthTable[UInt32(b[0]) << 16 | UInt32(b[1]) << 8 | UInt32(b[2])],
              isDigit(b[5]), isDigit(b[7]), isDigit(b[8]), isDigit(b[10]), isDigit(b[11]), isDigit(b[13]), isDigit(b[14])
        else { return nil }

        let day = (isDigit(b[4]) ? Int(b[4] - 0x30) * 10 : 0) + Int(b[5] - 0x30)
        var p = 15
        var millis = -1
        var device = ""

        if b[p] == 0x2E /* . */ {
            // 新格式：.uuuuuu
            p += 1
            var ms = 0
            var digits = 0
            while p < n && isDigit(b[p]) {
                if digits < 3 { ms = ms * 10 + Int(b[p] - 0x30) }
                digits += 1
                p += 1
            }
            while digits < 3 { ms *= 10; digits += 1 }
            millis = ms
            guard p < n && b[p] == 0x20 else { return nil }
            p += 1
        } else {
            // 旧格式：后面跟设备名
            guard b[p] == 0x20 else { return nil }
            p += 1
            let ds = p
            while p < n && b[p] != 0x20 { p += 1 }
            guard p < n else { return nil }
            device = String(decoding: UnsafeBufferPointer(rebasing: b[ds..<p]), as: UTF8.self)
            p += 1
        }

        // 进程段：process(image)[pid]
        let procStart = p
        while p < n && b[p] != 0x5B /* [ */ { p += 1 }
        guard p < n else { return nil }
        let bracket = p
        // pid
        p += 1
        var pid: Int32 = 0
        var pidDigits = 0
        while p < n && isDigit(b[p]) {
            pid = pid &* 10 &+ Int32(b[p] - 0x30)
            pidDigits += 1
            p += 1
        }
        guard pidDigits > 0, p + 2 < n, b[p] == 0x5D, b[p + 1] == 0x20, b[p + 2] == 0x3C /* < */ else { return nil }
        p += 3
        let levelStart = p
        while p < n && b[p] != 0x3E /* > */ { p += 1 }
        guard p < n else { return nil }
        let levelEnd = p
        p += 1
        guard p < n, b[p] == 0x3A /* : */ else { return nil }
        p += 1
        if p < n && b[p] == 0x20 { p += 1 }

        // 拆出 image
        var procEnd = bracket
        var image = ""
        var q = procStart
        while q < bracket && b[q] != 0x28 /* ( */ { q += 1 }
        if q < bracket {
            procEnd = q
            var close = bracket
            if close > q + 1 && b[close - 1] == 0x29 /* ) */ { close -= 1 }
            image = String(decoding: UnsafeBufferPointer(rebasing: b[(q + 1)..<close]), as: UTF8.self)
        }

        let process = String(decoding: UnsafeBufferPointer(rebasing: b[procStart..<procEnd]), as: UTF8.self)
        let levelText = String(decoding: UnsafeBufferPointer(rebasing: b[levelStart..<levelEnd]), as: UTF8.self)
        let level = LogLevel(text: levelText) ?? .notice
        let message = String(decoding: UnsafeBufferPointer(rebasing: b[p..<n]), as: UTF8.self)

        if millis < 0 { millis = hostTime > 0 ? TimeFormat.millis(hostTime) : 0 }
        // "MM-dd HH:MM:SS.mmm"
        var t = [UInt8](repeating: 0x20, count: 18)
        t[0] = UInt8(0x30 + month / 10); t[1] = UInt8(0x30 + month % 10)
        t[2] = 0x2D
        t[3] = UInt8(0x30 + day / 10); t[4] = UInt8(0x30 + day % 10)
        t[5] = 0x20
        for k in 0..<8 { t[6 + k] = b[7 + k] }
        t[14] = 0x2E
        t[15] = UInt8(0x30 + millis / 100); t[16] = UInt8(0x30 + (millis / 10) % 10); t[17] = UInt8(0x30 + millis % 10)

        return LogEntry(kind: .log, level: level, pid: pid, hostTime: hostTime,
                        timeText: String(decoding: t, as: UTF8.self),
                        device: device, process: process, image: image, message: message)
    }

    /// 解析本工具导出的文本格式：
    /// `12-16 10:44:21.123 [57] SpringBoard(FrontBoard) <Notice>: message`
    private static func parseExported(_ b: UnsafeBufferPointer<UInt8>, hostTime: Double) -> LogEntry? {
        let n = b.count
        guard n >= 26, b[2] == 0x2D, b[5] == 0x20, b[8] == 0x3A, b[11] == 0x3A, b[14] == 0x2E,
              b[18] == 0x20, b[19] == 0x5B,
              isDigit(b[0]), isDigit(b[1]), isDigit(b[3]), isDigit(b[4]), isDigit(b[17])
        else { return nil }
        var p = 20
        var pid: Int32 = 0
        var digits = 0
        while p < n && isDigit(b[p]) { pid = pid &* 10 &+ Int32(b[p] - 0x30); p += 1; digits += 1 }
        guard digits > 0, p + 1 < n, b[p] == 0x5D, b[p + 1] == 0x20 else { return nil }
        p += 2
        // 进程段直到 " <"
        let procStart = p
        while p + 1 < n && !(b[p] == 0x20 && b[p + 1] == 0x3C) { p += 1 }
        guard p + 1 < n else { return nil }
        let procSegEnd = p
        p += 2
        let levelStart = p
        while p < n && b[p] != 0x3E { p += 1 }
        guard p + 1 < n, b[p + 1] == 0x3A else { return nil }
        let levelEnd = p
        p += 2
        if p < n && b[p] == 0x20 { p += 1 }

        var procEnd = procSegEnd
        var image = ""
        var q = procStart
        while q < procSegEnd && b[q] != 0x28 { q += 1 }
        if q < procSegEnd {
            procEnd = q
            var close = procSegEnd
            if close > q + 1 && b[close - 1] == 0x29 { close -= 1 }
            image = String(decoding: UnsafeBufferPointer(rebasing: b[(q + 1)..<close]), as: UTF8.self)
        }
        let levelText = String(decoding: UnsafeBufferPointer(rebasing: b[levelStart..<levelEnd]), as: UTF8.self)
        let isMarker = levelText == "Marker"
        return LogEntry(kind: isMarker ? .marker : .log,
                        level: LogLevel(text: levelText) ?? .notice,
                        pid: pid, hostTime: hostTime,
                        timeText: String(decoding: UnsafeBufferPointer(rebasing: b[0..<18]), as: UTF8.self),
                        process: String(decoding: UnsafeBufferPointer(rebasing: b[procStart..<procEnd]), as: UTF8.self),
                        image: image,
                        message: String(decoding: UnsafeBufferPointer(rebasing: b[p..<n]), as: UTF8.self))
    }

    /// 去掉 ANSI 转义序列（ESC [ ... 字母）
    public static func stripANSI(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var i = 0
        let n = bytes.count
        while i < n {
            let c = bytes[i]
            if c == 0x1B {
                i += 1
                if i < n && bytes[i] == 0x5B {
                    i += 1
                    while i < n && !((bytes[i] >= 0x40 && bytes[i] <= 0x7E)) { i += 1 }
                    i += 1
                } else {
                    i += 1
                }
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// 解码 BSD vis(3) 的元字符编码：`\M-x` → x|0x80，`\M^x` → (x^0x40)|0x80。
    /// 旧版 syslog_relay 会把 UTF-8（例如中文）编码成这种形式。
    public static func visDecode(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var i = 0
        let n = bytes.count
        while i < n {
            if bytes[i] == 0x5C && i + 3 < n && bytes[i + 1] == 0x4D {
                if bytes[i + 2] == 0x2D { // \M-x
                    out.append(bytes[i + 3] | 0x80)
                    i += 4
                    continue
                } else if bytes[i + 2] == 0x5E { // \M^x
                    let x = bytes[i + 3]
                    out.append(x == 0x3F ? 0xFF : ((x ^ 0x40) | 0x80))
                    i += 4
                    continue
                }
            }
            out.append(bytes[i])
            i += 1
        }
        return out
    }
}

/// 字节流 → 日志条目。负责按行切分、合并多行消息。
/// 非线程安全：只在一个串行队列上使用。
public final class SyslogStreamDecoder {
    public enum Event {
        case entries([LogEntry])
        case status(connected: Bool, udid: String)
    }

    private var carry: [UInt8] = []
    private var pending: LogEntry?
    /// 单条消息的最大长度，防止异常输出撑爆内存
    public var maxMessageLength = 256 * 1024

    public init() {}

    /// 喂入一段字节，返回解析出的事件（已完成的条目 + 状态）。
    /// 最后一条日志会被暂存（可能还有后续行），需要调用 `flush()` 取出。
    public func feed(_ data: UnsafeRawBufferPointer, hostTime: Double = Date().timeIntervalSince1970) -> [Event] {
        var events: [Event] = []
        var done: [LogEntry] = []

        func handle(_ line: UnsafeBufferPointer<UInt8>) {
            switch SyslogParser.parse(line, hostTime: hostTime) {
            case .entry(let e):
                if let p = pending { done.append(p) }
                pending = e
            case .continuation(let s):
                if var p = pending {
                    if p.message.utf8.count < maxMessageLength {
                        p.message += "\n" + s
                    }
                    pending = p
                } else {
                    // 没有前导头的孤立行：作为一条无元数据的日志
                    pending = LogEntry(hostTime: hostTime, timeText: TimeFormat.hostText(hostTime), message: s)
                }
            case .status(let c, let u):
                if let p = pending { done.append(p); pending = nil }
                if !done.isEmpty { events.append(.entries(done)); done.removeAll() }
                events.append(.status(connected: c, udid: u))
            case .empty:
                break
            }
        }

        let bytes = data.bindMemory(to: UInt8.self)
        var start = 0
        if !carry.isEmpty {
            // 先补齐上次残留的半行
            if let nl = bytes.firstIndex(of: 0x0A) {
                carry.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[0..<nl]))
                carry.withUnsafeBufferPointer { handle($0) }
                carry.removeAll(keepingCapacity: true)
                start = nl + 1
            } else {
                carry.append(contentsOf: bytes)
                return events
            }
        }
        var i = start
        let n = bytes.count
        while i < n {
            if bytes[i] == 0x0A {
                handle(UnsafeBufferPointer(rebasing: bytes[start..<i]))
                start = i + 1
            }
            i += 1
        }
        if start < n {
            carry.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<n]))
        }
        if !done.isEmpty { events.append(.entries(done)) }
        return events
    }

    public func feed(_ data: Data, hostTime: Double = Date().timeIntervalSince1970) -> [Event] {
        data.withUnsafeBytes { feed($0, hostTime: hostTime) }
    }

    /// 取出暂存的最后一条（空闲一小段时间后调用）。
    /// 注意：不处理 carry 中的半行，半行只有遇到换行才算完整。
    public func flush() -> LogEntry? {
        defer { pending = nil }
        return pending
    }

    /// 流结束：处理残留半行并取出所有内容
    public func finish(hostTime: Double = Date().timeIntervalSince1970) -> [LogEntry] {
        var out: [LogEntry] = []
        if !carry.isEmpty {
            let rest = carry + [0x0A]
            carry.removeAll()
            let evs = rest.withUnsafeBytes { feed($0, hostTime: hostTime) }
            for e in evs { if case .entries(let es) = e { out += es } }
        }
        if let p = flush() { out.append(p) }
        return out
    }
}
