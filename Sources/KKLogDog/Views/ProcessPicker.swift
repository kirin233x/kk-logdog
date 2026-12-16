import SwiftUI
import LogDogCore

/// 按 App 包名或日志中出现过的进程筛选（可多选）
struct ProcessPicker: View {
    @ObservedObject var model: AppModel
    @State private var search = ""
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text("App 包名").tag(0)
                    Text("日志中的进程").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
                if !model.filter.processes.isEmpty {
                    Button("清除选择") { model.filter.processes = [] }
                        .controlSize(.small)
                }
            }
            .padding(10)

            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tab == 0 ? "搜索名称或包名" : "搜索进程", text: $search)
                    .textFieldStyle(.plain)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Divider()

            if tab == 0 { appList } else { processList }
        }
        .frame(width: 420, height: 460)
        .onAppear {
            if model.apps.isEmpty && !model.appsLoading { model.loadApps() }
        }
    }

    private var appList: some View {
        Group {
            if model.appsLoading {
                VStack { Spacer(); ProgressView("正在读取 App 列表…"); Spacer() }
            } else if model.apps.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Text(model.appsError ?? (model.selectedUDID == nil ? "未连接设备" : "没有读取到 App"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("重新读取") { model.loadApps() }
                    Spacer()
                }
            } else {
                let q = search.lowercased()
                let list = model.apps.filter {
                    q.isEmpty || $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
                        || $0.executable.lowercased().contains(q)
                }
                List(list) { app in
                    row(selected: model.filter.processes.contains(app.executable),
                        title: app.name,
                        subtitle: app.bundleID + (app.executable != app.name ? "  ·  \(app.executable)" : ""),
                        badge: app.isUser ? nil : "系统",
                        count: model.processCounts[app.executable]) {
                        select(app.executable)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var processList: some View {
        let q = search.lowercased()
        let items = model.processCounts
            .filter { q.isEmpty || $0.key.lowercased().contains(q) }
            .sorted { $0.value > $1.value }
        let selectedMissing = model.filter.processes.filter { model.processCounts[$0] == nil }.sorted()
        return Group {
            if items.isEmpty && selectedMissing.isEmpty {
                VStack { Spacer(); Text("还没有日志").foregroundStyle(.secondary); Spacer() }
            } else {
                List {
                    ForEach(selectedMissing, id: \.self) { p in
                        row(selected: true, title: p, subtitle: nil, badge: nil, count: 0) { select(p) }
                    }
                    ForEach(items, id: \.key) { kv in
                        row(selected: model.filter.processes.contains(kv.key), title: kv.key, subtitle: nil,
                            badge: nil, count: kv.value) { select(kv.key) }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    /// 单击：只选这一个；⌘ 单击：多选切换
    private func select(_ p: String) {
        if NSEvent.modifierFlags.contains(.command) {
            model.toggleProcess(p)
        } else if model.filter.processes == [p] {
            model.filter.processes = []
        } else {
            model.onlyProcess(p)
        }
    }

    private func row(selected: Bool, title: String, subtitle: String?, badge: String?, count: Int?,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        if let badge {
                            Text(badge).font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.18)))
                        }
                    }
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if let count, count > 0 {
                    Text("\(count)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}
