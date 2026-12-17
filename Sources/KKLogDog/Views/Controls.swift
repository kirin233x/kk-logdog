import SwiftUI
import AppKit
import LogDogCore

/// 统一尺寸的彩色图标按钮：淡色底 + 彩色图标，激活时实心
struct TintedIconButton: View {
    let systemImage: String
    let tint: Color
    var active = false
    var size = CGSize(width: 30, height: 28)
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? Color.white : tint)
                .frame(width: size.width, height: size.height)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(active ? tint : tint.opacity(hover ? 0.22 : 0.12))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .animation(.easeOut(duration: 0.12), value: active)
    }
}

/// 过滤栏最左侧的采集开关：采集中显示绿色脉冲点，悬停变成红色「停止」
struct CaptureButton: View {
    @ObservedObject var model: AppModel
    @State private var hover = false

    var body: some View {
        Button {
            model.isCapturing.toggle()
        } label: {
            HStack(spacing: 6) {
                if model.isCapturing && hover {
                    Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold))
                    Text("停止")
                } else if model.isCapturing {
                    StatusDot(color: dotColor, pulsing: model.sessionState == .running)
                    Text(title)
                } else {
                    Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                    Text("开始采集")
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .frame(minWidth: 84)
            .frame(height: 28)
            .background(Capsule().fill(tint.opacity(hover ? 0.2 : 0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(model.isCapturing ? "停止采集（⇧⌘R）" : "开始采集（⇧⌘R）")
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    private var tint: Color {
        if !model.isCapturing { return .accentColor }
        if hover { return .red }
        return dotColor
    }

    private var dotColor: Color {
        switch model.sessionState {
        case .running: return .green
        case .starting, .waiting: return .orange
        case .failed: return .red
        case .stopped: return .gray
        }
    }

    private var title: String {
        switch model.sessionState {
        case .running: return "采集中"
        case .starting: return "连接中"
        case .waiting: return "等待设备"
        case .failed: return "重试中"
        case .stopped: return "已停止"
        }
    }
}

/// 窗口右上角的一组操作按钮（放在同一个工具栏项里，间距一致）
struct ToolbarActions: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            TintedIconButton(systemImage: "trash", tint: .red, help: "清空日志（⌘K）") {
                model.clear()
            }
            TintedIconButton(systemImage: "magnifyingglass", tint: .blue, help: "查找并高亮（⌘F）") {
                model.showFind()
            }
            TintedIconButton(systemImage: "square.and.arrow.up", tint: .teal, help: "导出 / 导入日志") {
                ExportMenu.show(model)
            }
            TintedIconButton(systemImage: "sidebar.right", tint: .purple, active: model.showDetail,
                             help: "显示/隐藏右侧详情（双击日志行也可打开）") {
                model.showDetail.toggle()
            }
        }
        .padding(.horizontal, 4)
    }
}

/// 导出菜单：用 NSMenu 弹出，按钮外观完全自定义
@MainActor
enum ExportMenu {
    static func show(_ model: AppModel) {
        let menu = NSMenu()
        func item(_ title: String, _ icon: String, _ action: @escaping () -> Void) {
            let mi = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            let a = MenuAction(action)
            mi.target = a
            mi.representedObject = a
            mi.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            menu.addItem(mi)
        }
        item("导出筛选结果…", "line.3.horizontal.decrease.circle") { FileActions.export(model, onlyFiltered: true) }
        item("导出全部日志…", "square.and.arrow.up") { FileActions.export(model, onlyFiltered: false) }
        menu.addItem(.separator())
        item("导入日志文件…", "square.and.arrow.down") { FileActions.importLog(model) }
        menu.addItem(.separator())

        // 导出 App 沙盒数据（子菜单列出设备上的 App）
        let sub = NSMenu()
        let apps = model.apps.filter(\.isUser)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if apps.isEmpty {
            let mi = NSMenuItem(title: model.appsLoading ? "正在读取 App 列表…" : (model.appsError ?? "没有读取到 App"),
                                action: nil, keyEquivalent: "")
            mi.isEnabled = false
            sub.addItem(mi)
        }
        for app in apps {
            let mi = NSMenuItem(title: "\(app.name)  —  \(app.bundleID)", action: #selector(MenuAction.run), keyEquivalent: "")
            let a = MenuAction { model.exportAppData(app) }
            mi.target = a
            mi.representedObject = a
            sub.addItem(mi)
        }
        let parent = NSMenuItem(title: "导出 App 数据（沙盒）", action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "externaldrive", accessibilityDescription: nil)
        parent.submenu = sub
        menu.addItem(parent)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}
