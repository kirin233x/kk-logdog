import Foundation

/// 过滤条件（UI 状态 → 编译后的匹配器）。
///
/// 查询语法（与 Android Studio 新版 logcat 类似）：
///
/// | 写法                | 含义                                    |
/// |---------------------|-----------------------------------------|
/// | `foo`               | 消息/进程/镜像 包含 foo（多个词为 AND）     |
/// | `"foo bar"`         | 短语                                      |
/// | `/re.*gex/`         | 正则匹配消息/进程/镜像                     |
/// | `proc:Foo`          | 进程名包含 Foo（同字段多个条件为 OR）        |
/// | `proc=Foo`          | 进程名等于 Foo                            |
/// | `proc~^Foo$`        | 进程名正则                                |
/// | `msg:` `image:` `device:` | 同上，分别匹配消息、镜像(库)、设备名 |
/// | `pid:123`           | PID 等于 123                              |
/// | `level:warning`     | 最低级别（d/i/n/w/e/f）                    |
/// | `level=error`       | 仅此级别                                  |
/// | `age:5m`            | 最近 5 分钟（s/m/h/d）                      |
/// | `-xxx`              | 任意条件前加 `-` 表示排除                   |
public struct LogFilter: Equatable, Sendable {
    public var query: String
    public var minLevel: LogLevel
    /// 进程选择器选中的进程名（为空表示不限）
    public var processes: Set<String>
    public var caseSensitive: Bool
    /// 普通单词按正则处理
    public var regexMode: Bool
    /// 标记行（断开/重连等）是否总是显示
    public var alwaysShowMarkers: Bool

    public init(query: String = "",
                minLevel: LogLevel = .debug,
                processes: Set<String> = [],
                caseSensitive: Bool = false,
                regexMode: Bool = false,
                alwaysShowMarkers: Bool = true) {
        self.query = query
        self.minLevel = minLevel
        self.processes = processes
        self.caseSensitive = caseSensitive
        self.regexMode = regexMode
        self.alwaysShowMarkers = alwaysShowMarkers
    }

    public var isEmpty: Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty && minLevel == .debug && processes.isEmpty
    }

    public func compile() throws -> CompiledFilter {
        try CompiledFilter(self)
    }
}

public struct FilterError: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ d: String) { description = d }
}

/// 编译后的过滤器：不可变、线程安全，可在多个线程并行匹配。
public final class CompiledFilter: @unchecked Sendable {
    enum Field: Hashable {
        case any, message, process, image, device, pid, level, age
    }

    enum Matcher {
        /// needle 已按大小写规则预处理（不区分大小写时为小写 ASCII）
        case contains([UInt8])
        case equals(String)
        case regex(NSRegularExpression)
        case pid(Int32)
        case levelMin(LogLevel)
        case levelEq(LogLevel)
        case age(Double)
    }

    struct Term {
        var field: Field
        var negate: Bool
        var matcher: Matcher
    }

    let caseSensitive: Bool
    let minLevel: LogLevel
    let processes: Set<String>
    let alwaysShowMarkers: Bool
    /// 每组内 OR，组之间 AND
    let groups: [[Term]]
    let negatives: [Term]
    let trivial: Bool
    let needsNow: Bool
    /// 用于高亮的条件
    let highlightTerms: [Term]

    public var isTrivial: Bool { trivial }

    init(_ f: LogFilter) throws {
        caseSensitive = f.caseSensitive
        processes = f.processes
        alwaysShowMarkers = f.alwaysShowMarkers
        var minLevel = f.minLevel

        let tokens = try QueryTokenizer.tokenize(f.query)
        var groupsByField: [Field: [Term]] = [:]
        var fieldOrder: [Field] = []
        var anyGroups: [[Term]] = []
        var negatives: [Term] = []
        var highlight: [Term] = []

        for tok in tokens {
            let term = try Self.makeTerm(tok, caseSensitive: f.caseSensitive, regexMode: f.regexMode)
            if case .levelMin(let l) = term.matcher, !term.negate {
                minLevel = max(minLevel, l)
                continue
            }
            if term.negate {
                negatives.append(term)
            } else if term.field == .any {
                anyGroups.append([term])
                highlight.append(term)
            } else {
                if groupsByField[term.field] == nil { fieldOrder.append(term.field) }
                groupsByField[term.field, default: []].append(term)
                if term.field == .message { highlight.append(term) }
            }
        }
        self.minLevel = minLevel
        self.groups = fieldOrder.map { groupsByField[$0]! } + anyGroups
        self.negatives = negatives
        self.highlightTerms = highlight
        self.needsNow = (groups.joined().contains { $0.field == .age }) || negatives.contains { $0.field == .age }
        self.trivial = groups.isEmpty && negatives.isEmpty && minLevel == .debug && processes.isEmpty
    }

    static func makeTerm(_ tok: QueryTokenizer.Token, caseSensitive: Bool, regexMode: Bool) throws -> Term {
        let field: Field
        switch tok.key?.lowercased() {
        case nil: field = .any
        case "msg", "message", "m": field = .message
        case "proc", "process", "p", "app", "package", "pkg": field = .process
        case "image", "img", "lib", "sub", "subsystem", "tag", "t": field = .image
        case "dev", "device": field = .device
        case "pid": field = .pid
        case "level", "lv", "l": field = .level
        case "age": field = .age
        case let k?: throw FilterError("未知字段 \(k):")
        }

        let value = tok.value
        func regex(_ pattern: String) throws -> NSRegularExpression {
            do {
                return try NSRegularExpression(pattern: pattern,
                                               options: caseSensitive ? [] : [.caseInsensitive])
            } catch {
                throw FilterError("正则无效：\(pattern)")
            }
        }

        let matcher: Matcher
        switch field {
        case .pid:
            guard let p = Int32(value) else { throw FilterError("pid 需要数字：\(value)") }
            matcher = .pid(p)
        case .level:
            guard let l = LogLevel(text: value) else { throw FilterError("未知级别：\(value)（可用 d/i/n/w/e/f）") }
            matcher = tok.op == .equals ? .levelEq(l) : .levelMin(l)
        case .age:
            guard let secs = Self.parseDuration(value) else { throw FilterError("age 格式如 30s / 5m / 2h") }
            matcher = .age(secs)
        default:
            if tok.isRegex || tok.op == .regex || (regexMode && tok.op == .contains && !tok.quoted) {
                matcher = .regex(try regex(value))
            } else if tok.op == .equals {
                matcher = .equals(value)
            } else {
                matcher = .contains(Array((caseSensitive ? value : Self.asciiLower(value)).utf8))
            }
        }
        return Term(field: field, negate: tok.negate, matcher: matcher)
    }

    static func parseDuration(_ s: String) -> Double? {
        guard let last = s.last else { return nil }
        let mult: Double
        var num = s
        switch last {
        case "s": mult = 1; num.removeLast()
        case "m": mult = 60; num.removeLast()
        case "h": mult = 3600; num.removeLast()
        case "d": mult = 86400; num.removeLast()
        default: mult = 1
        }
        guard let v = Double(num), v >= 0 else { return nil }
        return v * mult
    }

    static func asciiLower(_ s: String) -> String {
        String(decoding: s.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 + 32 : $0 }, as: UTF8.self)
    }

    // MARK: - 匹配

    @inline(__always)
    public func matches(_ e: LogEntry, now: Double = 0) -> Bool {
        if e.kind == .marker && alwaysShowMarkers { return true }
        if trivial { return true }
        if e.level < minLevel { return false }
        if !processes.isEmpty && !processes.contains(e.process) { return false }
        for g in groups {
            var ok = false
            for t in g where match(t, e, now) { ok = true; break }
            if !ok { return false }
        }
        for t in negatives where match(t, e, now) { return false }
        return true
    }

    private func match(_ t: Term, _ e: LogEntry, _ now: Double) -> Bool {
        switch t.field {
        case .any:
            return matchText(t.matcher, e.message) || matchText(t.matcher, e.process) || matchText(t.matcher, e.image)
        case .message: return matchText(t.matcher, e.message)
        case .process: return matchText(t.matcher, e.process)
        case .image: return matchText(t.matcher, e.image)
        case .device: return matchText(t.matcher, e.device)
        case .pid:
            if case .pid(let p) = t.matcher { return e.pid == p }
            return false
        case .level:
            switch t.matcher {
            case .levelEq(let l): return e.level == l
            case .levelMin(let l): return e.level >= l
            default: return false
            }
        case .age:
            if case .age(let secs) = t.matcher { return e.hostTime >= now - secs }
            return false
        }
    }

    @inline(__always)
    private func matchText(_ m: Matcher, _ s: String) -> Bool {
        switch m {
        case .contains(let needle):
            return Self.contains(s, needle, caseInsensitive: !caseSensitive)
        case .equals(let v):
            return caseSensitive ? s == v : s.caseInsensitiveCompare(v) == .orderedSame
        case .regex(let re):
            return re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: s.utf16.count)) != nil
        default:
            return false
        }
    }

    /// 字节级子串搜索；不区分大小写时只折叠 ASCII（needle 已小写）。
    static func contains(_ hay: String, _ needle: [UInt8], caseInsensitive: Bool) -> Bool {
        let m = needle.count
        if m == 0 { return true }
        var h = hay
        return h.withUTF8 { hb -> Bool in
            let n = hb.count
            if m > n { return false }
            let first = needle[0]
            let firstUpper: UInt8 = (caseInsensitive && first >= 0x61 && first <= 0x7A) ? first - 32 : first
            var i = 0
            let last = n - m
            return needle.withUnsafeBufferPointer { nb -> Bool in
                while i <= last {
                    let c = hb[i]
                    if c == first || c == firstUpper {
                        var j = 1
                        while j < m {
                            var x = hb[i + j]
                            if caseInsensitive && x >= 0x41 && x <= 0x5A { x += 32 }
                            if x != nb[j] { break }
                            j += 1
                        }
                        if j == m { return true }
                    }
                    i += 1
                }
                return false
            }
        }
    }

    // MARK: - 高亮

    /// 返回消息中需要高亮的范围（UTF-16，供 NSAttributedString 使用）。只对可见行调用。
    public func highlightRanges(in message: String, limit: Int = 64) -> [NSRange] {
        if highlightTerms.isEmpty || message.isEmpty { return [] }
        let ns = message as NSString
        let full = NSRange(location: 0, length: ns.length)
        var out: [NSRange] = []
        for t in highlightTerms {
            switch t.matcher {
            case .contains(let needle):
                let n = String(decoding: needle, as: UTF8.self)
                var r = full
                while out.count < limit {
                    let found = ns.range(of: n, options: caseSensitive ? [.literal] : [.caseInsensitive, .literal], range: r)
                    if found.location == NSNotFound || found.length == 0 { break }
                    out.append(found)
                    let next = found.location + found.length
                    r = NSRange(location: next, length: full.length - next)
                }
            case .equals(let v):
                let found = ns.range(of: v, options: caseSensitive ? [] : [.caseInsensitive])
                if found.location != NSNotFound { out.append(found) }
            case .regex(let re):
                for m in re.matches(in: message, options: [], range: full).prefix(limit) where m.range.length > 0 {
                    out.append(m.range)
                }
            default:
                break
            }
        }
        return out
    }
}

/// 查询分词器
public enum QueryTokenizer {
    public enum Op: Equatable { case contains, equals, regex }

    public struct Token: Equatable {
        public var negate = false
        public var key: String?
        public var op: Op = .contains
        public var value: String
        public var isRegex = false
        public var quoted = false
    }

    static let keyChars = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    /// 只有这些才被当成字段名，其它如 `http://x` 按普通词处理
    public static let knownKeys: Set<String> = [
        "msg", "message", "m",
        "proc", "process", "p", "app", "package", "pkg",
        "image", "img", "lib", "sub", "subsystem", "tag", "t",
        "dev", "device", "pid", "level", "lv", "l", "age",
    ]

    public static func tokenize(_ q: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(q)
        var i = 0
        let n = chars.count

        func readValue(_ tok: inout Token) throws {
            guard i < n else { tok.value = ""; return }
            if chars[i] == "\"" {
                i += 1
                var v = ""
                while i < n && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < n && chars[i + 1] == "\"" { v.append("\""); i += 2; continue }
                    v.append(chars[i]); i += 1
                }
                guard i < n else { throw FilterError("引号未闭合") }
                i += 1
                tok.value = v
                tok.quoted = true
            } else if chars[i] == "/" {
                // /regex/ ：直到后面紧跟空白或结尾的 '/'
                i += 1
                var v = ""
                var closed = false
                while i < n {
                    if chars[i] == "\\" && i + 1 < n && chars[i + 1] == "/" { v.append("/"); i += 2; continue }
                    if chars[i] == "/" && (i + 1 == n || chars[i + 1].isWhitespace) { closed = true; i += 1; break }
                    v.append(chars[i]); i += 1
                }
                guard closed else { throw FilterError("正则 /…/ 未闭合") }
                tok.value = v
                tok.isRegex = true
            } else {
                var v = ""
                while i < n && !chars[i].isWhitespace { v.append(chars[i]); i += 1 }
                tok.value = v
            }
        }

        while i < n {
            if chars[i].isWhitespace { i += 1; continue }
            var tok = Token(value: "")
            if chars[i] == "-" && i + 1 < n && !chars[i + 1].isWhitespace {
                tok.negate = true
                i += 1
            }
            // 尝试 key[:=~]
            var j = i
            while j < n && keyChars.contains(chars[j]) { j += 1 }
            if j > i && j < n && (chars[j] == ":" || chars[j] == "=" || chars[j] == "~")
                && knownKeys.contains(String(chars[i..<j]).lowercased()) {
                tok.key = String(chars[i..<j])
                switch chars[j] {
                case "=": tok.op = .equals
                case "~": tok.op = .regex
                default: tok.op = .contains
                }
                i = j + 1
            }
            try readValue(&tok)
            if tok.value.isEmpty && !tok.quoted {
                if tok.key != nil { continue } // 输入到一半的 "proc:"，忽略
                if tok.negate { continue }
            }
            tokens.append(tok)
        }
        return tokens
    }
}
