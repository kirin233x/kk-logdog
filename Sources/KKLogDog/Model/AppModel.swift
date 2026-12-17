import Foundation
import SwiftUI
import Combine
import LogDogCore

/// 表格需要做的更新
enum TableChange {
    /// 尾部追加了行
    case appended
    /// 整体替换（重新过滤/清空）
    case reload
    /// 头部因容量限制被裁掉了 n 行
    case trimmedHead(Int)
    /// 只重绘可见行（高亮变化）
    case redrawVisible
    /// 选中并滚动到指定 seq（居中）
    case reveal(Int)
}

/// 线程安全的收件箱：解析线程不断投递，主线程每 ~50ms 批量取走，避免逐行刷新 UI。
final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LogEntry] = []
    private var scheduled = false

    /// 返回 true 表示需要安排一次主线程 drain
    func push(_ es: [LogEntry]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        items.append(contentsOf: es)
        if scheduled { return false }
        scheduled = true
        return true
    }

    func take() -> [LogEntry] {
        lock.lock(); defer { lock.unlock() }
        scheduled = false
        let out = items
        items.removeAll(keepingCapacity: true)
        return out
    }
}

@MainActor
final class AppModel: ObservableObject {
    // MARK: 设备
    @Published private(set) var devices: [DeviceInfo] = []
    @Published var selectedUDID: String? {
        didSet {
            guard selectedUDID != oldValue else { return }
            UserDefaults.standard.set(selectedUDID, forKey: "lastUDID")
            restartSession()
            loadApps()
        }
    }
    @Published private(set) var sessionState: SyslogSession.State = .stopped
    @Published var isCapturing = true {
        didSet { if isCapturing != oldValue { restartSession() } }
    }

    // MARK: App 列表
    @Published private(set) var apps: [AppInfo] = []
    @Published private(set) var appsError: String?
    @Published private(set) var appsLoading = false

    // MARK: 过滤
    @Published var filter = LogFilter() {
        didSet { if filter != oldValue { scheduleRefilter(debounce: filter.query != oldValue.query) } }
    }
    @Published private(set) var filterError: String?
    private(set) var compiled: CompiledFilter = try! LogFilter().compile()

    // MARK: 显示
    /// 暂停显示（仍在后台收集，恢复后补上）
    @Published var isPaused = false {
        didSet { if !isPaused { catchUp() } }
    }
    /// 自动滚动到底部
    @Published var followTail = true
    @Published var selectedSeq: Int?
    /// 右侧检查器
    @Published var showDetail = UserDefaults.standard.bool(forKey: "showInspector") {
        didSet { UserDefaults.standard.set(showDetail, forKey: "showInspector") }
    }

    // MARK: 导出 App 数据
    let appData = AppDataExport()

    // MARK: 查找（⌘F）
    let find = FindModel()
    private var findCancellable: AnyCancellable?

    // MARK: 统计（最多 4Hz 刷新）
    @Published private(set) var totalCount = 0
    @Published private(set) var shownCount = 0
    @Published private(set) var linesPerSecond = 0
    @Published private(set) var isFiltering = false
    /// 日志里出现过的进程及行数
    @Published private(set) var processCounts: [String: Int] = [:]

    // MARK: 数据（不发布，表格直接读）
    private(set) var store: LogStore
    private(set) var filtered: [Int] = []
    private var filteredUpTo = 0

    var onTableChange: ((TableChange) -> Void)?

    private let inbox = Inbox()
    private let monitor = DeviceMonitor()
    private var session: SyslogSession?
    private var filterGeneration = 0
    private var filterJobRunning = false
    private var refilterWork: DispatchWorkItem?
    private var ingestedSinceTick = 0
    private var statsTimer: Timer?
    private var pendingProcessCounts: [String: Int] = [:]
    private var infoLoading: Set<String> = []
    private var demo: DemoFeeder?

    init() {
        let cap = UserDefaults.standard.integer(forKey: "capacity")
        store = LogStore(capacity: cap > 0 ? cap : 1_000_000)
        // 直接初始化底层存储：在 init 里给 @Published 赋值会触发 didSet（启动多余的会话）
        _selectedUDID = Published(initialValue: UserDefaults.standard.string(forKey: "lastUDID"))
        var f = LogFilter()
        if let q = UserDefaults.standard.string(forKey: "lastQuery") {
            f.query = q
        }
        if let raw = UserDefaults.standard.object(forKey: "lastLevel") as? Int, let l = LogLevel(rawValue: UInt8(raw)) {
            f.minLevel = l
        }
        _filter = Published(initialValue: f)
        compileFilter()

        findCancellable = find.$query.combineLatest(find.$caseSensitive, find.$regex)
            .dropFirst()
            .debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.rebuildFinder() }
            }

        if DemoFeeder.isEnabled {
            startDemo()
            return
        }

        monitor.onEvent = { [weak self] ev in
            Task { @MainActor in self?.handleDevice(ev) }
        }
        monitor.start()

        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickStats() }
        }
        restartSession()
    }

    var capacity: Int {
        get { store.capacity }
        set {
            store.capacity = max(50_000, newValue)
            UserDefaults.standard.set(store.capacity, forKey: "capacity")
        }
    }

    func entry(atRow row: Int) -> LogEntry? {
        guard row >= 0 && row < filtered.count else { return nil }
        return store.entry(filtered[row])
    }

    func row(forSeq seq: Int) -> Int? {
        // filtered 有序，二分查找
        var lo = 0, hi = filtered.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if filtered[mid] < seq { lo = mid + 1 } else { hi = mid }
        }
        return lo < filtered.count && filtered[lo] == seq ? lo : nil
    }

    var selectedEntry: LogEntry? { selectedSeq.flatMap { store.entry($0) } }

    var selectedDevice: DeviceInfo? { devices.first { $0.udid == selectedUDID } }

    // MARK: - 设备事件

    private func handleDevice(_ ev: DeviceMonitor.Event) {
        switch ev {
        case .attached(let udid, let network):
            var isNew = false
            if let i = devices.firstIndex(where: { $0.udid == udid }) {
                let wasConnected = devices[i].connected
                if network { devices[i].wifi = true } else { devices[i].usb = true }
                if !wasConnected && udid == selectedUDID {
                    appendMarker("📱 设备已重新连接：\(devices[i].displayName)")
                }
            } else {
                devices.append(DeviceInfo(udid: udid, usb: !network, wifi: network))
                isNew = true
            }
            if isNew || devices.first(where: { $0.udid == udid })?.name == nil {
                loadInfo(udid: udid, network: network)
            }
            // 未选择设备，或上次记住的设备不在列表里：自动选中新插入的设备
            if selectedUDID == nil || selectedDevice == nil {
                selectedUDID = udid
            }
        case .detached(let udid, let network):
            guard let i = devices.firstIndex(where: { $0.udid == udid }) else { return }
            if network { devices[i].wifi = false } else { devices[i].usb = false }
            if !devices[i].connected && udid == selectedUDID {
                appendMarker("🔌 设备已断开：\(devices[i].displayName) — 日志已保留，重新连接后自动继续")
            }
        }
    }

    private func loadInfo(udid: String, network: Bool) {
        guard !infoLoading.contains(udid) else { return }
        infoLoading.insert(udid)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let info = DeviceInfoLoader.load(udid: udid, network: network)
            Task { @MainActor in
                guard let self else { return }
                self.infoLoading.remove(udid)
                guard let i = self.devices.firstIndex(where: { $0.udid == udid }) else { return }
                self.devices[i].name = info.name
                self.devices[i].productType = info.type
                self.devices[i].productVersion = info.version
                if info.name == nil {
                    // 可能还没信任，稍后重试
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        Task { @MainActor in
                            guard let self, self.devices.first(where: { $0.udid == udid })?.connected == true else { return }
                            self.loadInfo(udid: udid, network: network)
                        }
                    }
                } else if udid == self.selectedUDID && self.apps.isEmpty {
                    self.loadApps()
                }
            }
        }
    }

    // MARK: - 采集

    func restartSession() {
        if demo != nil { return }
        session?.stop()
        session = nil
        guard isCapturing, let udid = selectedUDID else {
            sessionState = .stopped
            return
        }
        let dev = devices.first { $0.udid == udid }
        let s = SyslogSession(udid: udid, network: dev.map { !$0.usb && $0.wifi } ?? false)
        s.onEntries = makeSink()
        s.onState = { [weak self, weak s] st in
            Task { @MainActor in
                guard let self, let s, self.session === s else { return }
                self.sessionState = st
            }
        }
        session = s
        s.start()
    }

    private func startDemo() {
        let d = DemoFeeder()
        demo = d
        devices = [DeviceInfo(udid: "00008110-001234567890801E", usb: true, wifi: false,
                              name: "演示 iPhone", productType: "iPhone15,2", productVersion: "18.2")]
        selectedUDID = devices[0].udid
        sessionState = .running
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickStats() }
        }
        d.onEntries = makeSink()
        d.start()
        appendMarker("📱 设备已连接：演示 iPhone（演示模式）")
        loadApps()
        if ProcessInfo.processInfo.environment["KKLOGDOG_DEMO_APPDATA"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                Task { @MainActor in self?.showDemoAppDataResult() }
            }
        }
        // 截图用：自动打开查找并定位
        if let q = ProcessInfo.processInfo.environment["KKLOGDOG_DEMO_FIND"], !q.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.find.query = q
                    self.showFind()
                    self.showDetail = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        Task { @MainActor in
                            self?.findStep(forward: false)
                            self?.findStep(forward: false)
                        }
                    }
                }
            }
        }
    }

    /// 解析线程投递日志的入口：先进收件箱，50ms 内合并成一次主线程刷新
    private func makeSink() -> @Sendable ([LogEntry]) -> Void {
        let inbox = self.inbox
        let ref = WeakModel(self)
        return { es in
            if inbox.push(es) {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) {
                    Task { @MainActor in ref.model?.drain() }
                }
            }
        }
    }

    func appendMarker(_ text: String) {
        if inbox.push([.marker(text)]) {
            DispatchQueue.main.async { Task { @MainActor in self.drain() } }
        }
    }

    private func drain() {
        let batch = inbox.take()
        guard !batch.isEmpty else { return }
        store.append(contentsOf: batch)
        ingestedSinceTick += batch.count
        for e in batch where e.kind == .log {
            pendingProcessCounts[e.process, default: 0] += 1
        }

        if store.trim() {
            // 裁掉 filtered 中已被丢弃的部分
            var cut = 0
            while cut < filtered.count && filtered[cut] < store.firstSeq { cut += 1 }
            if cut > 0 {
                filtered.removeFirst(cut)
                onTableChange?(.trimmedHead(cut))
            }
            filteredUpTo = max(filteredUpTo, store.firstSeq)
            if let s = selectedSeq, s < store.firstSeq { selectedSeq = nil }
            findTrimHead()
        }
        catchUp()
    }

    // MARK: - 过滤

    /// 把 filteredUpTo..<endSeq 之间的新日志过滤后追加
    private func catchUp() {
        guard !isPaused, !filterJobRunning else { return }
        let range = filteredUpTo..<store.endSeq
        guard !range.isEmpty else { return }
        if range.count > 30_000 {
            runFilterJob(range: range, replace: false)
            return
        }
        let res = store.filter(compiled, in: range)
        filteredUpTo = range.upperBound
        if !res.isEmpty {
            filtered.append(contentsOf: res)
            findCatchUp()
            onTableChange?(.appended)
        }
    }

    @discardableResult
    private func compileFilter() -> Bool {
        do {
            compiled = try filter.compile()
            filterError = nil
            return true
        } catch {
            filterError = (error as? FilterError)?.description ?? error.localizedDescription
            return false
        }
    }

    private func scheduleRefilter(debounce: Bool) {
        refilterWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.refilter() }
        }
        refilterWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (debounce ? 0.15 : 0), execute: work)
    }

    func refilter() {
        UserDefaults.standard.set(filter.query, forKey: "lastQuery")
        UserDefaults.standard.set(Int(filter.minLevel.rawValue), forKey: "lastLevel")
        guard compileFilter() else { return }
        runFilterJob(range: store.seqRange, replace: true)
    }

    /// 在后台对存储快照做（并行）过滤
    private func runFilterJob(range: Range<Int>, replace: Bool) {
        filterGeneration += 1
        let gen = filterGeneration
        let snapshot = store
        let f = compiled
        filterJobRunning = true
        isFiltering = true
        let gs = generationSnapshot
        gs.store(gen)
        let cancelled: @Sendable () -> Bool = { gs.load() != gen }
        DispatchQueue.global(qos: .userInitiated).async {
            let res = snapshot.filter(f, in: range, isCancelled: cancelled)
            Task { @MainActor [weak self] in
                guard let self, gen == self.filterGeneration else { return }
                self.filterJobRunning = false
                self.isFiltering = false
                if replace {
                    self.filtered = res
                    self.filteredUpTo = range.upperBound
                    self.onTableChange?(.reload)
                    if self.find.finder != nil { self.rebuildFinder() }
                } else {
                    self.filtered.append(contentsOf: res)
                    self.filteredUpTo = range.upperBound
                    self.findCatchUp()
                    self.onTableChange?(.appended)
                }
                self.shownCount = self.filtered.count
                self.catchUp()
            }
        }
    }

    nonisolated let generationSnapshot = AtomicInt()

    // MARK: - 操作

    func clear() {
        store.removeAll()
        filtered.removeAll()
        filteredUpTo = store.endSeq
        selectedSeq = nil
        processCounts.removeAll()
        pendingProcessCounts.removeAll()
        filterGeneration += 1
        generationSnapshot.store(filterGeneration)
        filterJobRunning = false
        isFiltering = false
        onTableChange?(.reload)
        if find.finder != nil { rebuildFinder() }
        tickStats()
    }

    func resetFilters() {
        filter.query = ""
        filter.processes = []
        filter.minLevel = .debug
    }

    func toggleProcess(_ p: String) {
        if filter.processes.contains(p) { filter.processes.remove(p) } else { filter.processes.insert(p) }
    }

    func onlyProcess(_ p: String) {
        filter.processes = [p]
    }

    /// 往查询里追加一个条件（右键菜单用）
    func addQueryTerm(_ term: String) {
        let q = filter.query.trimmingCharacters(in: .whitespaces)
        filter.query = q.isEmpty ? term : q + " " + term
    }

    static func quoteIfNeeded(_ s: String) -> String {
        s.contains(where: { $0.isWhitespace || $0 == "\"" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" : s
    }

    func loadApps() {
        if demo != nil {
            apps = [AppInfo(bundleID: "com.myshop.app", executable: "MyShop", name: "我的商城", isUser: true),
                    AppInfo(bundleID: "com.myshop.app.widget", executable: "MyShopWidget", name: "商城小组件", isUser: true),
                    AppInfo(bundleID: "com.example.notes", executable: "QuickNotes", name: "速记", isUser: true),
                    AppInfo(bundleID: "com.apple.springboard", executable: "SpringBoard", name: "SpringBoard", isUser: false)]
            return
        }
        guard let udid = selectedUDID else { apps = []; return }
        let network = selectedDevice.map { !$0.usb && $0.wifi } ?? false
        appsLoading = true
        appsError = nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let r = AppCatalog.load(udid: udid, network: network)
            Task { @MainActor in
                guard let self, self.selectedUDID == udid else { return }
                self.appsLoading = false
                switch r {
                case .success(let a): self.apps = a
                case .failure(let e): self.appsError = e.localizedDescription
                }
            }
        }
    }

    func importEntries(_ entries: [LogEntry], name: String) {
        appendMarker("📂 导入 \(name)（\(entries.count) 行）")
        if inbox.push(entries) {
            DispatchQueue.main.async { Task { @MainActor in self.drain() } }
        }
        appendMarker("📂 导入结束：\(name)")
    }

    private func tickStats() {
        linesPerSecond = ingestedSinceTick
        ingestedSinceTick = 0
        totalCount = store.count
        shownCount = filtered.count
        if !pendingProcessCounts.isEmpty {
            var pc = processCounts
            for (k, v) in pendingProcessCounts { pc[k, default: 0] += v }
            pendingProcessCounts.removeAll(keepingCapacity: true)
            processCounts = pc
        }
    }
}

final class WeakModel: @unchecked Sendable {
    weak var model: AppModel?
    init(_ m: AppModel) { model = m }
}

/// 极简原子整数（后台过滤任务用来判断是否已过期）
final class AtomicInt: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func load() -> Int { lock.lock(); defer { lock.unlock() }; return value }
    func store(_ v: Int) { lock.lock(); value = v; lock.unlock() }
}
