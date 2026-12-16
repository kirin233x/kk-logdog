import SwiftUI
import LogDogCore

struct FilterBar: View {
    @ObservedObject var model: AppModel
    @FocusState.Binding var queryFocused: Bool
    @State private var showProcessPicker = false
    @State private var showHelp = false

    var body: some View {
        HStack(spacing: 8) {
            queryField
            levelMenu
            processButton
            toggles
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var queryField: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(model.filterError == nil ? Color.secondary : Color.red)
            TextField("过滤：关键字  proc:App  -proc:xx  pid:123  level:e  msg~正则  /正则/  age:5m", text: $model.filter.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .focused($queryFocused)
                .onSubmit { model.refilter() }
            if model.isFiltering {
                ProgressView().controlSize(.small)
            }
            if let err = model.filterError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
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
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.8))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(model.filterError != nil ? Color.red.opacity(0.7)
                              : (queryFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.12)),
                              lineWidth: 1)
        )
    }

    private var levelMenu: some View {
        Menu {
            ForEach(LogLevel.allCases, id: \.self) { l in
                Button {
                    model.filter.minLevel = l
                } label: {
                    if model.filter.minLevel == l {
                        Label("\(l.letter)  \(l.name) 及以上", systemImage: "checkmark")
                    } else {
                        Text("\(l.letter)  \(l.name) 及以上")
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(model.filter.minLevel.swiftUIColor).frame(width: 8, height: 8)
                Text(model.filter.minLevel == .debug ? "全部级别" : "≥ \(model.filter.minLevel.name)")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("最低日志级别")
    }

    private var processButton: some View {
        Button {
            showProcessPicker.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "app.badge")
                Text(processTitle).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(model.filter.processes.isEmpty ? Color.primary.opacity(0.06) : Color.accentColor.opacity(0.18))
            )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 220)
        .help("按 App 包名 / 进程筛选")
        .popover(isPresented: $showProcessPicker, arrowEdge: .bottom) {
            ProcessPicker(model: model)
        }
    }

    private var processTitle: String {
        let ps = model.filter.processes
        if ps.isEmpty { return "全部进程" }
        if ps.count == 1, let p = ps.first {
            if let app = model.apps.first(where: { $0.executable == p }) { return app.name }
            return p
        }
        return "\(ps.count) 个进程"
    }

    private var toggles: some View {
        HStack(spacing: 2) {
            ToggleChip(isOn: $model.filter.caseSensitive, label: "Aa", help: "区分大小写")
            ToggleChip(isOn: $model.filter.regexMode, label: ".*", help: "关键字按正则匹配")
        }
    }
}

struct ToggleChip: View {
    @Binding var isOn: Bool
    let label: String
    let help: String

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(label)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .frame(width: 28, height: 22)
                .foregroundStyle(isOn ? Color.white : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 5).fill(isOn ? Color.accentColor : Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .help(help)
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
            Text("查询语法").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { r in
                    GridRow {
                        Text(r.0).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.accentColor)
                        Text(r.1).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Text("不同字段之间为 AND。右键日志行可快速添加过滤条件。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 440)
    }
}
