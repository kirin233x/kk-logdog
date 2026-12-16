import Foundation

/// ⌘F 查找：在当前显示的日志里定位关键字（不过滤，只高亮和跳转）。
/// 不可变、线程安全，可在后台线程批量匹配。
public final class TextFinder: @unchecked Sendable {
    public let query: String
    public let caseSensitive: Bool
    public let isRegex: Bool

    private let needle: [UInt8]
    private let needleString: String
    private let regex: NSRegularExpression?

    public var isEmpty: Bool { query.isEmpty }

    public init(query: String, caseSensitive: Bool = false, regex: Bool = false) throws {
        self.query = query
        self.caseSensitive = caseSensitive
        self.isRegex = regex
        if regex && !query.isEmpty {
            do {
                self.regex = try NSRegularExpression(pattern: query, options: caseSensitive ? [] : [.caseInsensitive])
            } catch {
                throw FilterError("正则无效")
            }
        } else {
            self.regex = nil
        }
        needleString = query
        needle = Array((caseSensitive ? query : CompiledFilter.asciiLower(query)).utf8)
    }

    /// 匹配消息、进程名、镜像名
    public func matches(_ e: LogEntry) -> Bool {
        if query.isEmpty { return false }
        return matchText(e.message) || matchText(e.process) || matchText(e.image)
    }

    public func matchText(_ s: String) -> Bool {
        if let regex {
            return regex.firstMatch(in: s, options: [], range: NSRange(location: 0, length: s.utf16.count)) != nil
        }
        return CompiledFilter.contains(s, needle, caseInsensitive: !caseSensitive)
    }

    /// 文本中所有匹配的范围（UTF-16），用于高亮
    public func ranges(in s: String, limit: Int = 200) -> [NSRange] {
        if query.isEmpty || s.isEmpty { return [] }
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        if let regex {
            return regex.matches(in: s, options: [], range: full).prefix(limit).map(\.range).filter { $0.length > 0 }
        }
        var out: [NSRange] = []
        var r = full
        let opts: NSString.CompareOptions = caseSensitive ? [.literal] : [.caseInsensitive, .literal]
        while out.count < limit {
            let f = ns.range(of: needleString, options: opts, range: r)
            if f.location == NSNotFound || f.length == 0 { break }
            out.append(f)
            let next = f.location + f.length
            r = NSRange(location: next, length: full.length - next)
        }
        return out
    }

    /// 在给定的 seq 列表（例如当前过滤结果）里找出所有匹配，保持顺序。大列表自动并行。
    public func search(_ seqs: ArraySlice<Int>, in store: LogStore, isCancelled: (() -> Bool)? = nil) -> [Int] {
        if query.isEmpty || seqs.isEmpty { return [] }
        let slice = 16_384
        if seqs.count < slice * 2 {
            return seqs.filter { seq in store.entry(seq).map(matches) ?? false }
        }
        let n = (seqs.count + slice - 1) / slice
        var parts = [[Int]](repeating: [], count: n)
        let lock = NSLock()
        let base = seqs.startIndex
        DispatchQueue.concurrentPerform(iterations: n) { i in
            if let c = isCancelled, c() { return }
            let lo = base + i * slice
            let hi = min(lo + slice, seqs.endIndex)
            var local: [Int] = []
            for k in lo..<hi {
                let seq = seqs[k]
                if let e = store.entry(seq), matches(e) { local.append(seq) }
            }
            lock.lock(); parts[i] = local; lock.unlock()
        }
        return parts.flatMap { $0 }
    }
}
