import Foundation
import AppKit
import Combine
import LogDogCore

/// ⌘F 查找的状态。单独一个 ObservableObject：
/// 日志不断进来时匹配数会频繁变化，只让查找栏重绘，不牵动整个窗口。
@MainActor
final class FindModel: ObservableObject {
    @Published var visible = false
    @Published var query = ""
    @Published var caseSensitive = false
    @Published var regex = false

    @Published var count = 0
    /// 当前定位到第几个匹配（0 起）；nil 表示还没有定位
    @Published var currentIndex: Int?
    @Published var error: String?
    @Published var searching = false

    /// 当前生效的查找器（查找栏关闭或查询为空时为 nil）
    var finder: TextFinder?
    /// 当前过滤结果中所有匹配行的 seq（升序）
    var matches: [Int] = []
    var currentSeq: Int?
    /// 已经查找过的最大 seq，用于增量查找新日志
    var coveredSeq = -1
    var jobRunning = false
    var generation = 0
    let generationSnapshot = AtomicInt()

    /// 递增后会让查找输入框获取焦点并全选
    @Published var focusRequest = 0

    func isMatch(_ seq: Int) -> Bool {
        guard finder != nil else { return false }
        return Self.lowerBound(matches, seq).map { matches[$0] == seq } ?? false
    }

    static func lowerBound(_ a: [Int], _ v: Int) -> Int? {
        var lo = 0, hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if a[mid] < v { lo = mid + 1 } else { hi = mid }
        }
        return lo < a.count ? lo : nil
    }

    static func lowerBoundIndex(_ a: [Int], _ v: Int) -> Int {
        lowerBound(a, v) ?? a.count
    }
}

extension AppModel {
    // MARK: - 查找（⌘F）

    func showFind() {
        let wasVisible = find.visible
        find.visible = true
        find.focusRequest += 1
        if !wasVisible && !find.query.isEmpty { rebuildFinder() }
    }

    func closeFind() {
        guard find.visible else { return }
        find.visible = false
        rebuildFinder()
    }

    /// 查询、选项变化或过滤结果整体替换后，重新在后台查找
    func rebuildFinder() {
        let fm = find
        fm.generation += 1
        fm.generationSnapshot.store(fm.generation)
        fm.jobRunning = false
        let q = fm.query
        guard fm.visible, !q.isEmpty else {
            resetFindResults(error: nil)
            return
        }
        let f: TextFinder
        do {
            f = try TextFinder(query: q, caseSensitive: fm.caseSensitive, regex: fm.regex)
        } catch {
            resetFindResults(error: (error as? FilterError)?.description ?? "无效的查询")
            return
        }
        fm.error = nil
        fm.finder = f
        onTableChange?(.redrawVisible)

        let gen = fm.generation
        let gs = fm.generationSnapshot
        let seqs = filtered[...]
        let lastSeq = filtered.last ?? -1
        let snapshot = store
        fm.jobRunning = true
        fm.searching = true
        DispatchQueue.global(qos: .userInitiated).async {
            let res = f.search(seqs, in: snapshot, isCancelled: { gs.load() != gen })
            Task { @MainActor [weak self] in
                guard let self, gen == self.find.generation else { return }
                let fm = self.find
                fm.jobRunning = false
                fm.searching = false
                let first = self.store.firstSeq
                fm.matches = (res.first ?? first) >= first ? res : res.filter { $0 >= first }
                fm.coveredSeq = lastSeq
                self.findCatchUp()
                self.syncFindIndex()
                self.onTableChange?(.redrawVisible)
            }
        }
    }

    private func resetFindResults(error: String?) {
        let fm = find
        let hadFinder = fm.finder != nil
        fm.finder = nil
        fm.matches = []
        fm.count = 0
        fm.currentIndex = nil
        fm.currentSeq = nil
        fm.error = error
        fm.searching = false
        fm.coveredSeq = -1
        if hadFinder { onTableChange?(.redrawVisible) }
    }

    /// 过滤结果追加了新行后，增量查找
    func findCatchUp() {
        let fm = find
        guard let f = fm.finder, !fm.jobRunning, let last = filtered.last, last > fm.coveredSeq else { return }
        let start = FindModel.lowerBoundIndex(filtered, fm.coveredSeq + 1)
        fm.coveredSeq = last
        guard start < filtered.count else { return }
        let new = f.search(filtered[start...], in: store)
        if !new.isEmpty {
            fm.matches.append(contentsOf: new)
        }
        if fm.count != fm.matches.count { fm.count = fm.matches.count }
    }

    /// 头部日志因容量限制被丢弃后，同步丢弃匹配
    func findTrimHead() {
        let fm = find
        guard !fm.matches.isEmpty else { return }
        let cut = FindModel.lowerBoundIndex(fm.matches, store.firstSeq)
        if cut > 0 {
            fm.matches.removeFirst(cut)
            syncFindIndex()
        }
    }

    func syncFindIndex() {
        let fm = find
        if fm.count != fm.matches.count { fm.count = fm.matches.count }
        var idx: Int?
        if let cur = fm.currentSeq, let i = FindModel.lowerBound(fm.matches, cur), fm.matches[i] == cur {
            idx = i
        } else {
            fm.currentSeq = nil
        }
        if fm.currentIndex != idx { fm.currentIndex = idx }
    }

    /// 下一个 / 上一个匹配（循环）
    func findStep(forward: Bool) {
        let fm = find
        if !fm.visible || fm.query.isEmpty {
            showFind()
            return
        }
        let m = fm.matches
        guard !m.isEmpty else {
            NSSound.beep()
            return
        }
        var idx: Int
        if let base = selectedSeq ?? fm.currentSeq {
            let lb = FindModel.lowerBoundIndex(m, base)
            if forward {
                idx = (lb < m.count && m[lb] == base) ? lb + 1 : lb
                if idx >= m.count { idx = 0 }
            } else {
                idx = lb - 1
                if idx < 0 { idx = m.count - 1 }
            }
        } else {
            // 还没有定位过：从最新的一条开始
            idx = m.count - 1
        }
        let seq = m[idx]
        fm.currentSeq = seq
        fm.currentIndex = idx
        followTail = false
        selectedSeq = seq
        onTableChange?(.reveal(seq))
    }
}
