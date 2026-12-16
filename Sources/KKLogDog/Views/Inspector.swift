import SwiftUI
import AppKit
import LogDogCore

/// 右侧检查器：选中日志的完整内容
struct InspectorView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var find: FindModel

    var body: some View {
        if let e = model.selectedEntry {
            content(e)
        } else {
            ContentUnavailableView {
                Label("未选择日志", systemImage: "text.magnifyingglass")
            } description: {
                Text("在列表中选中一行，这里显示完整内容。")
            }
        }
    }

    private func content(_ e: LogEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题
            HStack(alignment: .center, spacing: 10) {
                LevelBadge(level: e.level, marker: e.kind == .marker, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.kind == .marker ? "事件" : e.process)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(e.kind == .marker ? "KK LogDog" : e.level.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(e.kind == .marker ? Color.secondary : e.level.swiftUIColor)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            // 元数据
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                meta("时间", e.timeText)
                if e.kind == .log {
                    meta("PID", String(e.pid))
                    if !e.image.isEmpty { meta("镜像", e.image) }
                    if !e.device.isEmpty { meta("设备", e.device) }
                }
                meta("序号", "#\(e.seq)")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Divider()

            HStack {
                Text("消息")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                let lines = e.message.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                Text("\(lines) 行 · \(e.message.count) 字符")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    copy(e.message)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("复制消息")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)

            MessageTextView(text: e.message, finder: find.finder, compiled: model.compiled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if e.kind == .log {
                Divider()
                HStack(spacing: 6) {
                    Button("只看此进程") { model.onlyProcess(e.process) }
                    Button("排除") { model.addQueryTerm("-proc=\(AppModel.quoteIfNeeded(e.process))") }
                        .help("排除进程 \(e.process)")
                    Spacer(minLength: 0)
                    Button {
                        copy(LogExporter.textLine(e))
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .help("复制整行（含时间、进程、级别）")
                }
                .lineLimit(1)
                .controlSize(.small)
                .padding(10)
            }
        }
    }

    private func meta(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(v)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

struct LevelBadge: View {
    let level: LogLevel
    var marker = false
    var size: CGFloat = 18

    var body: some View {
        let c = marker ? Color(nsColor: Theme.markerFG) : level.swiftUIColor
        Text(marker ? "◆" : level.letter)
            .font(.system(size: size * 0.5, weight: .bold, design: .monospaced))
            .foregroundStyle(level == .fault && !marker ? Color.white : c)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(level == .fault && !marker ? Color.red : c.opacity(0.15))
            )
    }
}

/// 可选择、可滚动、支持高亮的长文本（NSTextView，大段文本也不卡）
struct MessageTextView: NSViewRepresentable {
    let text: String
    let finder: TextFinder?
    let compiled: CompiledFilter

    final class Coordinator {
        var text: String?
        weak var finder: TextFinder?
        weak var compiled: CompiledFilter?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.textContainerInset = NSSize(width: 10, height: 6)
            tv.isAutomaticLinkDetectionEnabled = false
            tv.usesFindBar = false
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        guard c.text != text || c.finder !== finder || c.compiled !== compiled,
              let tv = scroll.documentView as? NSTextView else { return }
        let textChanged = c.text != text
        c.text = text
        c.finder = finder
        c.compiled = compiled

        let s = NSMutableAttributedString(string: text, attributes: [
            .font: Theme.mono(),
            .foregroundColor: Theme.messageColor,
        ])
        let len = s.length
        for r in compiled.highlightRanges(in: text) where r.location + r.length <= len {
            s.addAttributes([.backgroundColor: Theme.highlightBG, .foregroundColor: Theme.highlightFG], range: r)
        }
        var firstFind: NSRange?
        if let f = finder {
            for r in f.ranges(in: text, limit: 2000) where r.location + r.length <= len {
                s.addAttributes([.backgroundColor: Theme.findBG, .foregroundColor: Theme.findFG], range: r)
                if firstFind == nil { firstFind = r }
            }
        }
        tv.textStorage?.setAttributedString(s)
        if let r = firstFind {
            tv.scrollRangeToVisible(r)
        } else if textChanged {
            tv.scroll(.zero)
        }
    }
}

// MARK: - 底部状态栏

struct StatusBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                StatusDot(color: SessionStateStyle.color(model.sessionState, capturing: model.isCapturing,
                                                         hasDevice: model.selectedDevice != nil))
                Text(stateText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(stateText)
            }
            Spacer(minLength: 8)
            if model.isPaused {
                pill("显示已暂停", icon: "pause.fill", color: .orange) { model.isPaused = false }
                    .help("后台仍在采集，点击继续显示（⌘P）")
            }
            if !model.followTail {
                pill("跳到最新", icon: "arrow.down.to.line", color: .accentColor) { model.followTail = true }
                    .help("滚动到底部并自动跟随（⌘↓）")
            }
            HStack(spacing: 3) {
                Text(model.shownCount.formatted()).monospacedDigit()
                if model.shownCount != model.totalCount {
                    Text("/ \(model.totalCount.formatted())").monospacedDigit().foregroundStyle(.secondary)
                }
                Text("行").foregroundStyle(.secondary)
            }
            Text("\(model.linesPerSecond) 行/秒")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .frame(height: 24)
    }

    private func pill(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 7)
                .frame(height: 17)
                .background(Capsule().fill(color.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }

    private var stateText: String {
        guard let d = model.selectedDevice else {
            return model.selectedUDID == nil ? "等待 iPhone 通过 USB 连接…" : "设备未连接"
        }
        let s = SessionStateStyle.shortText(model.sessionState, capturing: model.isCapturing)
        return "\(d.displayName) · \(s)"
    }
}

// MARK: - 空状态

struct EmptyStateView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.totalCount == 0 {
            noLogs
        } else if model.shownCount == 0 && !model.isFiltering && !model.isPaused {
            ContentUnavailableView {
                Label("没有匹配的日志", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("共 \(model.totalCount.formatted()) 行日志，当前过滤条件下没有结果。")
            } actions: {
                Button("清除所有过滤") { model.resetFilters() }
            }
        }
    }

    @ViewBuilder
    private var noLogs: some View {
        if model.selectedDevice == nil {
            ContentUnavailableView {
                Label("连接你的 iPhone", systemImage: "cable.connector")
            } description: {
                Text("用数据线把 iPhone 连到这台 Mac，解锁手机，\n在弹窗中点「信任」，日志会自动开始滚动。")
            }
        } else if !model.isCapturing {
            ContentUnavailableView {
                Label("采集已停止", systemImage: "stop.circle")
            } actions: {
                Button("开始采集") { model.isCapturing = true }
            }
        } else if case .failed(let msg) = model.sessionState {
            ContentUnavailableView {
                Label("暂时无法读取日志", systemImage: "exclamationmark.triangle")
            } description: {
                Text(msg)
            } actions: {
                Button("重试") { model.restartSession() }
            }
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text(SessionStateStyle.shortText(model.sessionState, capturing: true))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
