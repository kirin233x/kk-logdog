import SwiftUI
import AppKit
import LogDogCore

@main
struct KKLogDogApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("KK LogDog") {
            ContentView(model: model)
        }
        .defaultSize(width: 1360, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .importExport) {
                Button("导入日志文件…") { FileActions.importLog(model) }
                    .keyboardShortcut("o")
                Button("导出筛选结果…") { FileActions.export(model, onlyFiltered: true) }
                    .keyboardShortcut("s")
                Button("导出全部日志…") { FileActions.export(model, onlyFiltered: false) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button(model.selectedApp.map { "导出「\($0.name)」的 App 数据…" } ?? "导出 App 数据…（先在左侧选择一个应用）") {
                    if let app = model.selectedApp { model.exportAppData(app) }
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(model.selectedApp == nil)
            }
            CommandGroup(replacing: .textEditing) {
                Button("查找…") { model.showFind() }
                    .keyboardShortcut("f")
                Button("查找下一个") { model.findStep(forward: true) }
                    .keyboardShortcut("g")
                Button("查找上一个") { model.findStep(forward: false) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("关闭查找") { model.closeFind() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
            }
            CommandMenu("日志") {
                Button("过滤…") { NotificationCenter.default.post(name: .focusFilter, object: nil) }
                    .keyboardShortcut("l")
                Button("清空") { model.clear() }
                    .keyboardShortcut("k")
                Button(model.isPaused ? "继续显示" : "暂停显示") { model.isPaused.toggle() }
                    .keyboardShortcut("p")
                Button("跳到最新") { model.followTail = true }
                    .keyboardShortcut(.downArrow)
                Divider()
                Button(model.isCapturing ? "停止采集" : "开始采集") { model.isCapturing.toggle() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("重启采集") { model.restartSession() }
                    .keyboardShortcut("r")
                Divider()
                Menu("最低级别") {
                    ForEach(LogLevel.allCases, id: \.self) { l in
                        Button("\(l.name)") { model.filter.minLevel = l }
                            .keyboardShortcut(KeyEquivalent(Character(String(l.rawValue + 1))), modifiers: [.command])
                    }
                }
                Button("重置所有过滤") { model.resetFilters() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            }
        }

        Settings {
            SettingsView(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 用 swift run 直接运行（非 .app）时也能正常显示窗口和菜单
        ToolLocator.clearQuarantineOnBundledTools()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @AppStorage(ToolLocator.customDirKey) private var toolsDir = ""
    @AppStorage("fontSize") private var fontSize = 12.0
    @State private var capacity = 1_000_000

    var body: some View {
        Form {
            Section("libimobiledevice") {
                TextField("自定义工具目录（留空使用内置）", text: $toolsDir, prompt: Text("/opt/homebrew/bin"))
                toolStatus("idevicesyslog", required: true)
                toolStatus("ideviceinfo", required: false)
                toolStatus("ideviceinstaller", required: false)
                toolStatus("afcclient", required: false)
                Text("App 已内置所需工具，无需额外安装。如需使用自己的版本，可在上面填写目录。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("显示") {
                Stepper(value: $fontSize, in: 9...20, step: 0.5) {
                    Text("字号 \(fontSize, specifier: "%.1f")（重开窗口生效）")
                }
                Picker("最多保留日志行数", selection: $capacity) {
                    Text("20 万").tag(200_000)
                    Text("50 万").tag(500_000)
                    Text("100 万").tag(1_000_000)
                    Text("200 万").tag(2_000_000)
                    Text("500 万").tag(5_000_000)
                }
                .onChange(of: capacity) { _, v in model.capacity = v }
                Toggle("断开/重连标记行始终显示", isOn: $model.filter.alwaysShowMarkers)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding()
        .onAppear { capacity = model.capacity }
    }

    private func toolStatus(_ name: String, required: Bool) -> some View {
        let path = ToolLocator.find(name)
        return HStack {
            Image(systemName: path != nil ? "checkmark.circle.fill" : (required ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"))
                .foregroundStyle(path != nil ? .green : (required ? .red : .orange))
            Text(name).font(.system(.body, design: .monospaced))
            Spacer()
            Text(path.map { ToolLocator.isBundled($0) ? "内置" : $0 } ?? "未找到")
                .foregroundStyle(.secondary).font(.caption).lineLimit(1).truncationMode(.middle)
        }
    }
}
