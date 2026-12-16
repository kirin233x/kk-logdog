import Foundation

/// 分块的追加型日志存储（值类型）。
///
/// - 按 seq 访问 O(1)
/// - 拷贝（快照）只复制外层块数组：后台线程可以拿快照做全量过滤，
///   主线程继续追加时只会触发最后一个块的写时复制
/// - 超出容量时按整块丢弃最旧的日志
public struct LogStore: Sendable {
    public static let chunkSize = 8192

    public private(set) var chunks: [ContiguousArray<LogEntry>] = []
    /// chunks[0][0] 的 seq
    public private(set) var firstSeq: Int = 0
    /// 下一条要分配的 seq（= 最后一条 seq + 1）
    public private(set) var endSeq: Int = 0
    public var capacity: Int

    public init(capacity: Int = 2_000_000) {
        self.capacity = capacity
    }

    public var count: Int { endSeq - firstSeq }
    public var isEmpty: Bool { count == 0 }
    public var seqRange: Range<Int> { firstSeq..<endSeq }

    @inline(__always)
    public subscript(seq: Int) -> LogEntry {
        let off = seq - firstSeq
        return chunks[off / Self.chunkSize][off % Self.chunkSize]
    }

    public func entry(_ seq: Int) -> LogEntry? {
        guard seq >= firstSeq && seq < endSeq else { return nil }
        return self[seq]
    }

    /// 追加并分配 seq，返回新条目的 seq 区间
    @discardableResult
    public mutating func append<S: Sequence>(contentsOf entries: S) -> Range<Int> where S.Element == LogEntry {
        let start = endSeq
        for var e in entries {
            e.seq = endSeq
            if chunks.isEmpty || chunks[chunks.count - 1].count >= Self.chunkSize {
                var c = ContiguousArray<LogEntry>()
                c.reserveCapacity(Self.chunkSize)
                chunks.append(c)
            }
            chunks[chunks.count - 1].append(e)
            endSeq += 1
        }
        return start..<endSeq
    }

    @discardableResult
    public mutating func append(_ e: LogEntry) -> Int {
        append(contentsOf: CollectionOfOne(e)).lowerBound
    }

    /// 超出容量时丢弃最旧的整块。返回是否丢弃了数据。
    @discardableResult
    public mutating func trim() -> Bool {
        guard count > capacity + Self.chunkSize else { return false }
        var drop = 0
        var dropped = 0
        while drop < chunks.count - 1 && count - dropped > capacity {
            dropped += chunks[drop].count
            drop += 1
        }
        guard drop > 0 else { return false }
        chunks.removeFirst(drop)
        firstSeq += dropped
        return true
    }

    /// 清空（seq 继续递增，避免旧的过滤结果误指向新数据）
    public mutating func removeAll() {
        chunks.removeAll()
        firstSeq = endSeq
    }

    /// 遍历 seq 区间
    public func forEach(in range: Range<Int>, _ body: (LogEntry) -> Void) {
        let lo = max(range.lowerBound, firstSeq)
        let hi = min(range.upperBound, endSeq)
        guard lo < hi else { return }
        var seq = lo
        while seq < hi {
            let off = seq - firstSeq
            let ci = off / Self.chunkSize
            let chunk = chunks[ci]
            var k = off % Self.chunkSize
            while k < chunk.count && seq < hi {
                body(chunk[k])
                k += 1
                seq += 1
            }
        }
    }

    /// 用过滤器筛选 seq 区间，返回匹配的 seq。区间大时自动多线程并行（结果保持顺序）。
    public func filter(_ f: CompiledFilter, in range: Range<Int>? = nil, now: Double = Date().timeIntervalSince1970,
                       isCancelled: (() -> Bool)? = nil) -> [Int] {
        let r = range.map { max($0.lowerBound, firstSeq)..<min($0.upperBound, endSeq) } ?? seqRange
        guard !r.isEmpty else { return [] }
        if f.isTrivial { return Array(r) }

        let parallelThreshold = 20_000
        if r.count < parallelThreshold {
            var out: [Int] = []
            forEach(in: r) { if f.matches($0, now: now) { out.append($0.seq) } }
            return out
        }

        let sliceSize = 16_384
        let slices = (r.count + sliceSize - 1) / sliceSize
        var results = [[Int]](repeating: [], count: slices)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: slices) { idx in
            if let c = isCancelled, c() { return }
            let lo = r.lowerBound + idx * sliceSize
            let hi = min(lo + sliceSize, r.upperBound)
            var local: [Int] = []
            forEach(in: lo..<hi) { if f.matches($0, now: now) { local.append($0.seq) } }
            lock.lock(); results[idx] = local; lock.unlock()
        }
        var out: [Int] = []
        out.reserveCapacity(results.reduce(0) { $0 + $1.count })
        for r in results { out.append(contentsOf: r) }
        return out
    }
}
