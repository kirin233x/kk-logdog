import SwiftUI
import LogDogCore

/// 顶部过滤栏：查询 + 已选进程 + 级别 + 选项
struct FilterBar: View {
    @ObservedObject var model: AppModel
    @FocusState.Binding var queryFocused: Bool
    @State private var showHelp = false

    var body: some View {
        HStack(spacing: 8) {
            CaptureButton(model: model)
            TintedIconButton(systemImage: model.isPaused ? "play.fill" : "pause.fill", tint: .orange,
                             active: model.isPaused,
                             help: model.isPaused ? "继续刷新显示（⌘P）" : "暂停刷新显示，后台继续采集（⌘P）") {
                model.isPaused.toggle()
            }
            Divider().frame(height: 18).padding(.horizontal, 2)
            queryField
            processChips
            LevelPicker(level: $model.filter.minLevel)
            HStack(spacing: 3) {
                ToggleChip(isOn: $model.filter.caseSensitive, label: "Aa", help: "区分大小写")
                ToggleChip(isOn: $model.filter.regexMode, label: ".*", help: "关键字按正则表达式匹配")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var queryField: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.filterError == nil ? Color.secondary : Color.red)
            TextField("过滤：关键字  proc:App  -proc:xx  level:e  /正则/", text: $model.filter.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .focused($queryFocused)
                .onSubmit { model.refilter() }
                .onExitCommand { queryFocused = false }
            if model.isFiltering {
                ProgressView().controlSize(.small)
            }
            if let err = model.filterError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(err)
            }
            if !model.filter.query.isEmpty {
                Button {
                    model.filter.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("清除过滤")
            }
            Button {
                showHelp.toggle()
            } label: {
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("查询语法")
            .popover(isPresented: $showHelp, arrowEdge: .bottom) { QueryHelpView() }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(model.filterError != nil ? Color.red.opacity(0.7)
                              : (queryFocused ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.1)),
                              lineWidth: queryFocused ? 1.5 : 1)
        )
        .animation(.easeOut(duration: 0.12), value: queryFocused)
    }

    @ViewBuilder
    private var processChips: some View {
        let ps = model.filter.processes.sorted()
        if !ps.isEmpty {
            HStack(spacing: 4) {
                ForEach(ps.prefix(2), id: \.self) { p in
                    chip(title: model.apps.first(where: { $0.executable == p })?.name ?? p, color: Theme.processColor(p)) {
                        model.filter.processes.remove(p)
                    }
                    .help(p)
                }
                if ps.count > 2 {
                    chip(title: "+\(ps.count - 2)", color: .secondaryLabelColor) {
                        model.filter.processes = []
                    }
                    .help(ps.dropFirst(2).joined(separator: "\n") + "\n\n点击清除全部进程筛选")
                }
            }
            .fixedSize()
        }
    }

    private func chip(title: String, color: NSColor, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Circle().fill(Color(nsColor: color)).frame(width: 6, height: 6)
                Text(title).lineLimit(1).frame(maxWidth: 120)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.25)))
        }
        .buttonStyle(.plain)
    }
}

/// 最低级别：分段选择（选中 W 表示显示 Warning 及以上）
struct LevelPicker: View {
    @Binding var level: LogLevel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LogLevel.allCases, id: \.self) { l in
                let selected = l == level
                Button {
                    level = l
                } label: {
                    Text(l == .debug ? "全部" : l.letter)
                        .font(.system(size: 11.5, weight: selected ? .bold : .medium, design: l == .debug ? .default : .monospaced))
                        .foregroundStyle(selected ? (l == .debug ? Color.primary : l.swiftUIColor) : Color.secondary)
                        .frame(minWidth: l == .debug ? 36 : 24)
                        .frame(height: 24)
                        .padding(.horizontal, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                                .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1, y: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l == .debug ? "显示全部级别" : "显示 \(l.name) 及以上")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
        .fixedSize()
    }
}

struct ToggleChip: View {
    @Binding var isOn: Bool
    let label: String
    let help: String
    @State private var hover = false

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .frame(width: 30, height: 28)
                .foregroundStyle(isOn ? Color.white : Color.indigo)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isOn ? Color.indigo : Color.indigo.opacity(hover ? 0.2 : 0.1)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

struct QueryHelpView: View {
    private let rows: [(String, String)] = [
        ("network error", "消息/进程包含全部关键字（AND）"),
        ("\"load failed\"", "短语"),
        ("/err(or)?\\s+\\d+/", "正则（任意字段）"),
        ("proc:MyApp", "进程名包含；多个 proc: 之间为 OR"),
        ("proc=MyApp", "进程名完全等于"),
        ("proc~^My", "进程名正则"),
        ("msg:  msg~", "只匹配消息"),
        ("image:CFNetwork", "镜像/库（括号里的部分）"),
        ("pid:1234", "PID"),
        ("level:w   level=e", "≥ Warning / 只看 Error"),
        ("age:5m", "最近 5 分钟（s/m/h/d）"),
        ("-proc:kernel  -xxx", "排除，任意条件前加 -"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("过滤语法").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { r in
                    GridRow {
                        Text(r.0).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.accentColor)
                        Text(r.1).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Text("不同字段之间为 AND。右键日志行可快速添加条件。\n⌘F 是查找（只高亮定位、不隐藏其它行），⌘L 聚焦这里的过滤。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 440)
    }
}

// MARK: - 查找栏（⌘F）

/// 只在查找可见时插入，单独观察 FindModel
struct FindBarContainer: View {
    let model: AppModel
    @ObservedObject var find: FindModel

    var body: some View {
        if find.visible {
            VStack(spacing: 0) {
                Divider()
                FindBar(model: model, find: find)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct FindBar: View {
    let model: AppModel
    @ObservedObject var find: FindModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(find.error == nil ? Color.secondary : Color.red)
                TextField("查找（回车下一个，⇧回车上一个）", text: $find.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .focused($focused)
                    .onSubmit {
                        model.findStep(forward: !NSEvent.modifierFlags.contains(.shift))
                        focused = true
                    }
                    .onExitCommand { model.closeFind() }
                if find.searching {
                    ProgressView().controlSize(.small)
                }
                Text(countText)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(find.error != nil || (find.count == 0 && !find.query.isEmpty && !find.searching)
                                     ? Color.red : Color.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.7))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(focused ? Color.orange.opacity(0.8) : Color.primary.opacity(0.1), lineWidth: focused ? 1.5 : 1)
            )

            HStack(spacing: 3) {
                ToggleChip(isOn: $find.caseSensitive, label: "Aa", help: "区分大小写")
                ToggleChip(isOn: $find.regex, label: ".*", help: "正则表达式")
            }

            HStack(spacing: 0) {
                navButton("chevron.up", help: "上一个（⇧⌘G）") { model.findStep(forward: false) }
                navButton("chevron.down", help: "下一个（⌘G）") { model.findStep(forward: true) }
            }
            .foregroundStyle(Color.orange)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.12)))
            .disabled(find.count == 0)

            TintedIconButton(systemImage: "xmark", tint: .gray, size: CGSize(width: 28, height: 28),
                             help: "关闭查找（Esc）") {
                model.closeFind()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.06))
        .onAppear { focus() }
        .onChange(of: find.focusRequest) { focus() }
    }

    private var countText: String {
        if let e = find.error { return e }
        if find.query.isEmpty { return "" }
        if find.searching && find.count == 0 { return "查找中…" }
        if find.count == 0 { return "无结果" }
        if let i = find.currentIndex { return "\(i + 1) / \(find.count)" }
        return "\(find.count) 个结果"
    }

    private func focus() {
        focused = true
        // 再次 ⌘F 时全选已有内容，直接输入即可替换
        DispatchQueue.main.async {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }

    private func navButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
