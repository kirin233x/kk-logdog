import AppKit
import SwiftUI
import LogDogCore

/// 基于 NSTableView 的日志列表：
/// - 行视图复用 + 固定行高，只渲染可见行，百万行滚动依旧流畅
/// - 追加时只调用 noteNumberOfRowsChanged，不重建
/// - 用户向上滚动时自动停止跟随，滚回底部恢复
struct LogTableView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = LogNSTableView()
        table.coordinator = c
        table.style = .plain
        table.usesAutomaticRowHeights = false
        table.rowHeight = ceil(Theme.fontSize * 1.55)
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.backgroundColor = Theme.logBackground
        table.gridStyleMask = []
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        // 列宽由 Coordinator.fitLastColumn 统一管理（系统的自动调整会和它叠加，导致消息列被挤窄）
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.focusRingType = .none
        table.selectionHighlightStyle = .regular
        table.autosaveName = "LogTable.v2"
        table.autosaveTableColumns = true

        for col in Column.allCases {
            let tc = NSTableColumn(identifier: col.id)
            tc.title = col.title
            tc.width = col.width
            tc.minWidth = col.minWidth
            if col == .message { tc.maxWidth = 100_000; tc.resizingMask = [.autoresizingMask, .userResizingMask] }
            tc.headerCell.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            tc.isHidden = UserDefaults.standard.bool(forKey: "hideColumn." + col.rawValue)
            table.addTableColumn(tc)
        }
        table.headerView?.menu = c.makeHeaderMenu(table)

        table.dataSource = c
        table.delegate = c
        table.target = c
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))

        let menu = NSMenu()
        menu.delegate = c
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.logBackground
        scroll.contentView.postsBoundsChangedNotifications = true

        c.table = table
        c.scroll = scroll
        c.observeScrolling()
        model.onTableChange = { [weak c] ch in c?.apply(ch) }
        DispatchQueue.main.async {
            // 消息列铺满剩余宽度，窗口/检查器变化时跟着伸缩，不出现横向滚动
            c.fitLastColumn(table, to: scroll.contentView.bounds.width)
            c.apply(.reload)
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let c = context.coordinator
        if c.lastFollowTail != model.followTail {
            c.lastFollowTail = model.followTail
            if model.followTail { c.scrollToBottom() }
        }
        // 过滤条件变化时重绘可见行（高亮）
        if c.lastCompiled !== model.compiled {
            c.lastCompiled = model.compiled
            c.table?.reloadData(forRowIndexes: c.visibleRows(), columnIndexes: IndexSet(integersIn: 0..<(c.table?.numberOfColumns ?? 0)))
        }
    }

    enum Column: String, CaseIterable {
        case time, level, pid, process, message

        var id: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }
        var title: String {
            switch self {
            case .time: return "时间"
            case .level: return "级别"
            case .pid: return "PID"
            case .process: return "进程"
            case .message: return "消息"
            }
        }
        var width: CGFloat {
            switch self {
            case .time: return 140
            case .level: return 34
            case .pid: return 52
            case .process: return 170
            case .message: return 420
            }
        }
        var minWidth: CGFloat {
            switch self {
            case .level: return 26
            case .message: return 200
            default: return 40
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        let model: AppModel
        weak var table: NSTableView?
        weak var scroll: NSScrollView?
        var lastFollowTail = true
        var lastCompiled: CompiledFilter?
        private var programmaticScroll = false

        init(model: AppModel) {
            self.model = model
            self.lastCompiled = model.compiled
        }

        // MARK: 数据源

        func numberOfRows(in tableView: NSTableView) -> Int { model.filtered.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("row")
            let rv = (tableView.makeView(withIdentifier: id, owner: nil) as? LogRowView) ?? {
                let v = LogRowView()
                v.identifier = id
                return v
            }()
            configure(rv, row: row)
            return rv
        }

        /// 行底色 + 查找标记
        func configure(_ rv: LogRowView, row: Int) {
            guard row >= 0 && row < model.filtered.count else { return }
            let seq = model.filtered[row]
            let e = model.store.entry(seq)
            let find = model.find
            let isCurrent = find.finder != nil && find.currentSeq == seq
            rv.findState = isCurrent ? .current : (find.isMatch(seq) ? .match : .none)
            rv.tint = isCurrent ? Theme.findCurrentRow
                : e.flatMap { $0.kind == .marker ? Theme.markerBG : Theme.rowTint($0.level) }
        }

        func refreshRowViews() {
            table?.enumerateAvailableRowViews { rv, row in
                if let rv = rv as? LogRowView { self.configure(rv, row: row) }
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let e = model.entry(atRow: row) else { return nil }

            guard let colID = tableColumn?.identifier, let col = Column(rawValue: colID.rawValue) else { return nil }
            if e.kind == .marker {
                // 标记行（断开/重连等）：时间列 + 消息列醒目显示，其它列留空
                let cell = (tableView.makeView(withIdentifier: colID, owner: nil) as? TextCell) ?? TextCell(id: colID)
                let label = cell.label
                label.toolTip = nil
                switch col {
                case .time:
                    label.font = Theme.mono()
                    label.textColor = Theme.markerFG
                    label.stringValue = e.timeText
                case .message:
                    label.attributedStringValue = NSAttributedString(string: e.message, attributes: [
                        .font: NSFont.systemFont(ofSize: Theme.fontSize, weight: .semibold),
                        .foregroundColor: Theme.markerFG,
                    ])
                case .level:
                    label.font = NSFont.systemFont(ofSize: Theme.fontSize, weight: .bold)
                    label.textColor = Theme.markerFG
                    label.alignment = .center
                    label.stringValue = "◆"
                default:
                    label.stringValue = ""
                }
                return cell
            }

            if col == .level {
                let id = NSUserInterfaceItemIdentifier("levelCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? LevelCell) ?? LevelCell(id: id)
                cell.level = e.level
                return cell
            }

            let cell = (tableView.makeView(withIdentifier: colID, owner: nil) as? TextCell) ?? TextCell(id: colID)
            let label = cell.label
            switch col {
            case .time:
                label.font = Theme.mono()
                label.textColor = Theme.timeColor
                label.stringValue = e.timeText
            case .pid:
                label.font = Theme.mono()
                label.textColor = Theme.pidColor
                label.alignment = .right
                label.stringValue = String(e.pid)
            case .process:
                label.attributedStringValue = processString(e)
                label.toolTip = e.image.isEmpty ? e.process : "\(e.process)（\(e.image)）"
            case .message:
                label.attributedStringValue = messageString(e)
            case .level:
                break
            }
            return cell
        }

        /// 进程名用固定配色，括号里的镜像名弱化显示
        private func processString(_ e: LogEntry) -> NSAttributedString {
            let s = NSMutableAttributedString(string: e.process, attributes: [
                .font: Theme.mono(weight: .medium),
                .foregroundColor: Theme.processColor(e.process),
            ])
            if !e.image.isEmpty {
                s.append(NSAttributedString(string: "(\(e.image))", attributes: [
                    .font: Theme.mono(),
                    .foregroundColor: Theme.pidColor,
                ]))
            }
            if let f = model.find.finder {
                let text = s.string
                for r in f.ranges(in: text, limit: 8) where r.location + r.length <= s.length {
                    s.addAttributes([.backgroundColor: Theme.findBG, .foregroundColor: Theme.findFG], range: r)
                }
            }
            return s
        }

        private func messageString(_ e: LogEntry) -> NSAttributedString {
            var text = e.message
            var multiline = false
            if let nl = text.firstIndex(of: "\n") {
                text = String(text[..<nl])
                multiline = true
            }
            // 超长单行截断显示（完整内容看详情面板）
            if text.utf16.count > 2000 {
                text = String(text.prefix(2000)) + "…"
            }
            let s = NSMutableAttributedString(string: text, attributes: [
                .font: Theme.mono(),
                .foregroundColor: Theme.messageColor(for: e.level),
            ])
            for r in model.compiled.highlightRanges(in: text) where r.location + r.length <= s.length {
                s.addAttributes([.backgroundColor: Theme.highlightBG, .foregroundColor: Theme.highlightFG], range: r)
            }
            if let f = model.find.finder {
                for r in f.ranges(in: text, limit: 64) where r.location + r.length <= s.length {
                    s.addAttributes([.backgroundColor: Theme.findBG, .foregroundColor: Theme.findFG], range: r)
                }
            }
            if multiline {
                let lines = e.message.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } + 1
                s.append(NSAttributedString(string: "  ⏎ \(lines) 行", attributes: [
                    .font: NSFont.systemFont(ofSize: Theme.fontSize - 1.5, weight: .medium),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]))
            }
            return s
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let t = table else { return }
            let row = t.selectedRow
            let seq = row >= 0 && row < model.filtered.count ? model.filtered[row] : nil
            if model.selectedSeq != seq { model.selectedSeq = seq }
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            if let rv = rowView as? LogRowView { configure(rv, row: row) }
        }

        @objc func doubleClicked(_ sender: Any?) {
            model.showDetail = true
        }

        // MARK: 更新

        func apply(_ change: TableChange) {
            guard let t = table else { return }
            switch change {
            case .appended:
                t.noteNumberOfRowsChanged()
                if model.followTail { scrollToBottom() }
            case .reload:
                t.reloadData()
                restoreSelection()
                if model.followTail { scrollToBottom() } else if let s = model.selectedSeq, let r = model.row(forSeq: s) {
                    t.scrollRowToVisible(r)
                }
            case .redrawVisible:
                redrawVisible()
            case .reveal(let seq):
                guard let r = model.row(forSeq: seq) else { return }
                programmaticScroll = true
                t.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
                scrollToCenter(row: r)
                programmaticScroll = false
                lastFollowTail = model.followTail
                redrawVisible()
            case .trimmedHead(let n):
                guard let clip = scroll?.contentView else { t.reloadData(); return }
                let y = clip.bounds.origin.y
                t.reloadData()
                restoreSelection()
                if model.followTail {
                    scrollToBottom()
                } else {
                    // 保持视野不跳动
                    programmaticScroll = true
                    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(0, y - CGFloat(n) * t.rowHeight)))
                    scroll?.reflectScrolledClipView(clip)
                    programmaticScroll = false
                }
            }
        }

        private func restoreSelection() {
            guard let t = table else { return }
            if let s = model.selectedSeq, let r = model.row(forSeq: s) {
                t.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            } else {
                t.deselectAll(nil)
            }
        }

        func redrawVisible() {
            guard let t = table else { return }
            let rows = visibleRows()
            if !rows.isEmpty {
                t.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<t.numberOfColumns))
            }
            refreshRowViews()
        }

        /// 把某一行滚到视野中间（已经完整可见时不动）
        func scrollToCenter(row: Int) {
            guard let t = table, let clip = scroll?.contentView else { return }
            let rect = t.rect(ofRow: row)
            let visible = clip.documentVisibleRect
            if visible.contains(rect) { return }
            let y = max(0, min(rect.midY - visible.height / 2, t.bounds.height - visible.height))
            clip.scroll(to: NSPoint(x: visible.origin.x, y: y))
            scroll?.reflectScrolledClipView(clip)
        }

        func scrollToBottom() {
            guard let t = table, t.numberOfRows > 0 else { return }
            programmaticScroll = true
            t.scrollRowToVisible(t.numberOfRows - 1)
            programmaticScroll = false
        }

        func visibleRows() -> IndexSet {
            guard let t = table else { return [] }
            let r = t.rows(in: t.visibleRect)
            return IndexSet(integersIn: r.location..<(r.location + r.length))
        }

        func observeScrolling() {
            guard let scroll else { return }
            // 用户手动滚动（触控板/滚轮/拖动滚动条）时判断是否在底部
            let names: [Notification.Name] = [NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification]
            for n in names {
                NotificationCenter.default.addObserver(self, selector: #selector(userScrolled), name: n, object: scroll)
            }
            // 可见宽度变化（窗口缩放、侧边栏/检查器开合）时让消息列铺满，不出现横向滚动
            scroll.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(clipResized),
                                                   name: NSView.frameDidChangeNotification, object: scroll.contentView)
        }

        private var lastClipWidth: CGFloat = 0

        @objc private func clipResized() {
            guard let t = table, let clip = scroll?.contentView else { return }
            let w = clip.bounds.width
            guard abs(w - lastClipWidth) >= 1 else { return }
            lastClipWidth = w
            fitLastColumn(t, to: w)
            // 布局稳定后再校正一次
            DispatchQueue.main.async { [weak self, weak t] in
                guard let self, let t, let clip = self.scroll?.contentView else { return }
                self.fitLastColumn(t, to: clip.bounds.width)
            }
        }

        /// 用户拖动其它列宽时，消息列补齐剩余宽度
        func tableViewColumnDidResize(_ notification: Notification) {
            guard let t = table, let clip = scroll?.contentView,
                  let col = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
                  col !== t.tableColumns.last(where: { !$0.isHidden }) else { return }
            fitLastColumn(t, to: clip.bounds.width)
        }

        func refit() {
            guard let t = table, let clip = scroll?.contentView else { return }
            fitLastColumn(t, to: clip.bounds.width)
        }

        func fitLastColumn(_ t: NSTableView, to width: CGFloat) {
            guard width > 50,
                  let last = t.tableColumns.last(where: { !$0.isHidden }) else { return }
            let others = t.tableColumns.filter { !$0.isHidden && $0 !== last }
            let used = others.reduce(0) { $0 + $1.width }
            let spacing = t.intercellSpacing.width * CGFloat(others.count + 1)
            let target = max(last.minWidth, floor(width - used - spacing))
            if abs(last.width - target) >= 1 { last.width = target }
        }

        @objc private func userScrolled() {
            guard !programmaticScroll, let scroll, let doc = scroll.documentView else { return }
            let clip = scroll.contentView
            let atBottom = clip.bounds.maxY >= doc.frame.height - (table?.rowHeight ?? 18) * 1.5
            if model.followTail != atBottom {
                model.followTail = atBottom
                lastFollowTail = atBottom
            }
        }

        // MARK: 复制

        func selectedEntries() -> [LogEntry] {
            guard let t = table else { return [] }
            return t.selectedRowIndexes.compactMap { model.entry(atRow: $0) }
        }

        func copySelection(messageOnly: Bool = false) {
            let es = selectedEntries()
            guard !es.isEmpty else { return }
            let text = es.map { messageOnly ? $0.message : LogExporter.textLine($0) }.joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        // MARK: 右键菜单

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let t = table else { return }
            let row = t.clickedRow
            guard let e = model.entry(atRow: row) else { return }
            if !t.selectedRowIndexes.contains(row) {
                t.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }

            func item(_ title: String, _ action: @escaping () -> Void) {
                let mi = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
                let a = MenuAction(action)
                mi.target = a
                mi.representedObject = a
                menu.addItem(mi)
            }

            item("复制行") { [weak self] in self?.copySelection() }
            item("复制消息") { [weak self] in self?.copySelection(messageOnly: true) }
            menu.addItem(.separator())
            guard e.kind == .log else { return }
            let p = e.process
            let q = AppModel.quoteIfNeeded(p)
            item("只看进程「\(p)」") { [weak self] in self?.model.onlyProcess(p) }
            item("排除进程「\(p)」") { [weak self] in self?.model.addQueryTerm("-proc=\(q)") }
            item("只看 PID \(e.pid)") { [weak self] in self?.model.addQueryTerm("pid:\(e.pid)") }
            item("排除 PID \(e.pid)") { [weak self] in self?.model.addQueryTerm("-pid:\(e.pid)") }
            if !e.image.isEmpty {
                let img = AppModel.quoteIfNeeded(e.image)
                item("排除镜像「\(e.image)」") { [weak self] in self?.model.addQueryTerm("-image=\(img)") }
            }
            item("级别 ≥ \(e.level.name)") { [weak self] in self?.model.filter.minLevel = e.level }
            menu.addItem(.separator())
            item("在检查器中显示") { [weak self] in self?.model.showDetail = true }
        }

        func makeHeaderMenu(_ table: NSTableView) -> NSMenu {
            let menu = NSMenu()
            for col in Column.allCases where col != .message {
                let mi = NSMenuItem(title: col.title, action: #selector(MenuAction.run), keyEquivalent: "")
                let a = MenuAction { [weak table] in
                    guard let tc = table?.tableColumn(withIdentifier: col.id) else { return }
                    tc.isHidden.toggle()
                    UserDefaults.standard.set(tc.isHidden, forKey: "hideColumn." + col.rawValue)
                    (table as? LogNSTableView)?.coordinator?.refit()
                }
                mi.target = a
                mi.representedObject = a
                menu.addItem(mi)
            }
            menu.delegate = HeaderMenuDelegate.shared
            HeaderMenuDelegate.shared.table = table
            return menu
        }
    }
}

/// 让 NSMenuItem 可以绑定闭包
final class MenuAction: NSObject {
    let action: () -> Void
    init(_ a: @escaping () -> Void) { action = a }
    @objc func run() { action() }
}

/// 表头右键菜单：显示列的勾选状态
final class HeaderMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = HeaderMenuDelegate()
    weak var table: NSTableView?

    func menuNeedsUpdate(_ menu: NSMenu) {
        for (i, col) in LogTableView.Column.allCases.filter({ $0 != .message }).enumerated() where i < menu.items.count {
            menu.items[i].state = (table?.tableColumn(withIdentifier: col.id)?.isHidden ?? false) ? .off : .on
        }
    }
}

/// 支持 ⌘C 复制选中行
final class LogNSTableView: NSTableView {
    weak var coordinator: LogTableView.Coordinator?

    @objc func copy(_ sender: Any?) {
        coordinator?.copySelection()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return selectedRow >= 0 }
        return super.validateUserInterfaceItem(item)
    }
}

/// 自定义行：按级别绘制淡底色、柔和的选中色、查找命中标记
final class LogRowView: NSTableRowView {
    enum FindState { case none, match, current }

    var tint: NSColor? { didSet { if tint != oldValue { needsDisplay = true } } }
    var findState: FindState = .none { didSet { if findState != oldValue { needsDisplay = true } } }

    override func drawBackground(in dirtyRect: NSRect) {
        if let tint {
            tint.setFill()
            bounds.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let c = isEmphasized ? Theme.selectionFill : Theme.selectionFillInactive
        Theme.resolved(c, for: effectiveAppearance).setFill()
        bounds.fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard findState != .none else { return }
        let c = Theme.resolved(Theme.findMark, for: effectiveAppearance)
        (findState == .current ? c : c.withAlphaComponent(0.55)).setFill()
        let w: CGFloat = findState == .current ? 4 : 3
        NSBezierPath(roundedRect: NSRect(x: 0, y: 1, width: w, height: bounds.height - 2), xRadius: 1.5, yRadius: 1.5).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// 单行文本单元格（无 Auto Layout，手动布局，开销最低）
final class TextCell: NSView {
    let label: NSTextField

    init(id: NSUserInterfaceItemIdentifier) {
        label = NSTextField(labelWithString: "")
        super.init(frame: .zero)
        identifier = id
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.maximumNumberOfLines = 1
        label.drawsBackground = false
        label.isBordered = false
        label.isEditable = false
        label.isSelectable = false
        label.allowsDefaultTighteningForTruncation = false
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        layoutLabel()
    }

    override func layout() {
        super.layout()
        layoutLabel()
    }

    /// 单行高度只算一次（intrinsicContentSize 对长文本开销大）
    static var lineHeight: CGFloat = ceil(NSLayoutManager().defaultLineHeight(for: Theme.mono())) + 2

    private func layoutLabel() {
        let h = Self.lineHeight
        label.frame = NSRect(x: 0, y: floor((bounds.height - h) / 2), width: bounds.width, height: h)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        label.alignment = .natural
        label.toolTip = nil
    }
}

/// 级别徽章
final class LevelCell: NSView {
    static let font = NSFont.monospacedSystemFont(ofSize: Theme.fontSize - 1, weight: .bold)
    var level: LogLevel = .notice { didSet { if level != oldValue { needsDisplay = true } } }

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let size: CGFloat = min(bounds.height - 4, 18)
        let r = NSRect(x: floor((bounds.width - size) / 2), y: floor((bounds.height - size) / 2), width: size, height: size)
        let ap = effectiveAppearance
        Theme.resolved(Theme.levelBadge(level), for: ap).setFill()
        NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: Theme.resolved(Theme.levelColor(level), for: ap),
        ]
        let s = level.letter as NSString
        let ts = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: r.midX - ts.width / 2, y: r.midY - ts.height / 2), withAttributes: attrs)
    }
}
