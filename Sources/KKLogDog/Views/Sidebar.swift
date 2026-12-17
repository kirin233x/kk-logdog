import SwiftUI
import LogDogCore

/// 左侧边栏：设备卡片 + 应用 / 进程列表（点选即筛选，⌘ 点选多选）
struct Sidebar: View {
    @ObservedObject var model: AppModel
    @State private var search = ""
    @State private var showDevices = false
    @State private var showAllProcesses = false

    private static let allTag = "\u{1}all"

    var body: some View {
        VStack(spacing: 0) {
            deviceCard
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 8)
            List(selection: selection) {
                Label {
                    HStack {
                        Text("全部日志")
                        Spacer()
                        CountBadge(count: model.totalCount)
                    }
                } icon: {
                    Image(systemName: "text.alignleft")
                }
                .tag(Self.allTag)

                Section {
                    appRows
                } header: {
                    HStack {
                        Text("应用")
                        Spacer()
                        if model.appsLoading {
                            ProgressView().controlSize(.mini)
                        } else if model.selectedUDID != nil {
                            Button {
                                model.loadApps()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless)
                            .help("重新读取设备上的 App 列表")
                        }
                    }
                }

                Section("进程") {
                    processRows
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                sidebarSearch
            }
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
    }

    // MARK: 选择

    /// List 的多选和 filter.processes 之间的桥：「全部日志」= 不按进程筛选
    private var selection: Binding<Set<String>> {
        Binding {
            model.filter.processes.isEmpty ? [Self.allTag] : model.filter.processes
        } set: { new in
            var procs = new
            procs.remove(Self.allTag)
            if new == [Self.allTag] { procs = [] }
            if procs != model.filter.processes { model.filter.processes = procs }
        }
    }

    // MARK: 设备

    private var deviceCard: some View {
        Button {
            showDevices.toggle()
        } label: {
            DeviceCard(device: model.selectedDevice, state: model.sessionState,
                       capturing: model.isCapturing, hasMultiple: model.devices.count > 1)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showDevices, arrowEdge: .trailing) {
            DeviceList(model: model) { showDevices = false }
        }
        .help(model.selectedDevice.map { "\($0.displayName)\n\($0.udid)" } ?? "选择设备")
    }

    // MARK: 应用

    private var filteredApps: [AppInfo] {
        let q = search.lowercased()
        let counts = model.processCounts
        return model.apps
            .filter { $0.isUser }
            .filter {
                q.isEmpty || $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
                    || $0.executable.lowercased().contains(q)
            }
            .sorted {
                let a = counts[$0.executable] ?? 0, b = counts[$1.executable] ?? 0
                if (a > 0) != (b > 0) { return a > 0 }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    @ViewBuilder
    private var appRows: some View {
        let apps = filteredApps
        if apps.isEmpty {
            if model.appsLoading {
                Text("正在读取…").foregroundStyle(.secondary).font(.callout)
            } else if let err = model.appsError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectionDisabled()
            } else if model.selectedUDID == nil {
                Text("连接设备后显示").foregroundStyle(.secondary).font(.callout).selectionDisabled()
            } else if !search.isEmpty {
                Text("没有匹配的应用").foregroundStyle(.secondary).font(.callout).selectionDisabled()
            }
        }
        ForEach(apps) { app in
            HStack(spacing: 8) {
                AppAvatar(name: app.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).lineLimit(1)
                    Text(app.bundleID)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                CountBadge(count: model.processCounts[app.executable] ?? 0)
            }
            .padding(.vertical, 1)
            .tag(app.executable)
            .help("\(app.name)\n\(app.bundleID)\n进程：\(app.executable)")
            .contextMenu {
                Button("导出 App 数据（沙盒）…") { model.exportAppData(app) }
                Divider()
                Button("复制包名") { copy(app.bundleID) }
                Button("复制进程名") { copy(app.executable) }
            }
        }
    }

    // MARK: 进程

    struct ProcItem: Hashable {
        var name: String
        var count: Int
    }

    private var processItems: [ProcItem] {
        let q = search.lowercased()
        let appExes = Set(model.apps.filter(\.isUser).map(\.executable))
        var items = model.processCounts
            .filter { !appExes.contains($0.key) && (q.isEmpty || $0.key.lowercased().contains(q)) }
            .map { ProcItem(name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        // 已选中但还没有日志的进程也要显示，方便取消
        for p in model.filter.processes where model.processCounts[p] == nil && !appExes.contains(p) {
            items.insert(ProcItem(name: p, count: 0), at: 0)
        }
        return items
    }

    @ViewBuilder
    private var processRows: some View {
        let items = processItems
        let limit = showAllProcesses || !search.isEmpty ? items.count : 40
        if items.isEmpty {
            Text(search.isEmpty ? "还没有日志" : "没有匹配的进程")
                .foregroundStyle(.secondary).font(.callout).selectionDisabled()
        }
        ForEach(Array(items.prefix(limit)), id: \.name) { item in
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(nsColor: Theme.processColor(item.name)))
                    .frame(width: 7, height: 7)
                    .padding(.horizontal, 6)
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                CountBadge(count: item.count)
            }
            .tag(item.name)
            .contextMenu {
                Button("复制进程名") { copy(item.name) }
                Button("排除此进程") { model.addQueryTerm("-proc=\(AppModel.quoteIfNeeded(item.name))") }
            }
        }
        if items.count > limit {
            Button("显示全部 \(items.count) 个进程…") { showAllProcesses = true }
                .buttonStyle(.link)
                .font(.callout)
                .selectionDisabled()
        }
    }

    private var sidebarSearch: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索应用或进程", text: $search)
                .textFieldStyle(.plain)
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
        .padding(10)
        .background(.bar)
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - 设备卡片

struct DeviceCard: View {
    let device: DeviceInfo?
    let state: SyslogSession.State
    let capturing: Bool
    let hasMultiple: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.98),
                                                  Color(red: 0.55, green: 0.33, blue: 0.95)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: device.map { DeviceModels.symbol($0.productType) } ?? "iphone.slash")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)
            .opacity(device?.connected == false ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(device?.displayName ?? "未连接设备")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let d = device, let line = modelLine(d) {
                    Text(line)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                HStack(spacing: 5) {
                    StatusDot(color: stateColor, pulsing: state == .running && capturing)
                    Text(stateText)
                        .font(.system(size: 11))
                        .foregroundStyle(stateColor == .red ? Color.red : Color.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        )
        .contentShape(Rectangle())
    }

    /// 第二行只放机型和系统版本（连接方式放在状态行），避免窄侧边栏里被截断
    private func modelLine(_ d: DeviceInfo) -> String? {
        var parts: [String] = []
        if let m = d.modelName, m != d.displayName { parts.append(m) }
        if let v = d.productVersion { parts.append("iOS \(v)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var stateColor: Color { SessionStateStyle.color(state, capturing: capturing, hasDevice: device != nil) }

    private var stateText: String {
        guard let d = device else { return "请用数据线连接 iPhone" }
        let s = SessionStateStyle.shortText(state, capturing: capturing)
        return state == .running && capturing ? "\(s) · \(d.connectionText)" : s
    }
}

enum SessionStateStyle {
    static func color(_ s: SyslogSession.State, capturing: Bool, hasDevice: Bool) -> Color {
        guard hasDevice else { return .gray }
        if !capturing { return .gray }
        switch s {
        case .running: return .green
        case .starting: return .yellow
        case .waiting: return .orange
        case .failed: return .red
        case .stopped: return .gray
        }
    }

    static func shortText(_ s: SyslogSession.State, capturing: Bool) -> String {
        if !capturing { return "已停止采集" }
        switch s {
        case .running: return "正在采集"
        case .starting: return "正在连接…"
        case .waiting(let m): return m
        case .failed(let m): return m
        case .stopped: return "已停止"
        }
    }
}

struct StatusDot: View {
    let color: Color
    var pulsing = false
    @State private var on = false

    var body: some View {
        ZStack {
            if pulsing {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: 11, height: 11)
                    .scaleEffect(on ? 1 : 0.5)
                    .opacity(on ? 0 : 1)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: on)
            }
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .frame(width: 11, height: 11)
        .onAppear { on = true }
    }
}

/// 设备列表弹窗
struct DeviceList: View {
    @ObservedObject var model: AppModel
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("设备")
                .font(.headline)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)
            if model.devices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("未检测到设备").foregroundStyle(.secondary)
                    Text("用数据线连接 iPhone，解锁后在手机上点「信任此电脑」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
            ForEach(model.devices) { d in
                Button {
                    model.selectedUDID = d.udid
                    dismiss()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: DeviceModels.symbol(d.productType))
                            .font(.system(size: 18))
                            .frame(width: 24)
                            .foregroundStyle(d.connected ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.displayName).font(.system(size: 13, weight: .medium))
                            Text(d.subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                            Text(d.udid).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        if d.udid == model.selectedUDID {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if model.selectedUDID != nil {
                Divider().padding(.vertical, 4)
                HStack {
                    Button("重启采集") { model.restartSession(); dismiss() }
                    Button("重新读取 App 列表") { model.loadApps(); dismiss() }
                }
                .controlSize(.small)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                .padding(.top, 4)
            }
        }
        .frame(width: 340)
    }
}

/// App 首字头像（读取真实图标需要额外的设备服务，这里用稳定配色的首字）
struct AppAvatar: View {
    let name: String

    var body: some View {
        let c = Color(nsColor: Theme.processColor(name))
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(LinearGradient(colors: [c.opacity(0.95), c.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .frame(width: 20, height: 20)
            .overlay(
                Text((name.first.map { String($0) } ?? "?").uppercased())
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            )
    }
}

struct CountBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(Self.short(count))
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
        }
    }

    static func short(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 10_000 { return String(format: "%.0fK", Double(n) / 1_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}
