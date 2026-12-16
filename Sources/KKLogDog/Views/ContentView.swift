import SwiftUI
import UniformTypeIdentifiers
import LogDogCore

struct ContentView: View {
    @ObservedObject var model: AppModel
    @FocusState private var queryFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            FilterBar(model: model, queryFocused: $queryFocused)
            Divider()
            // 表格始终是同一个视图实例（不能放进 if/else，否则切换详情时会重建表格）
            VSplitView {
                LogTableView(model: model)
                    .frame(minHeight: 160)
                if model.showDetail && model.selectedSeq != nil {
                    DetailView(model: model)
                        .frame(minHeight: 90, idealHeight: 170)
                }
            }
            Divider()
            StatusBar(model: model)
        }
        .frame(minWidth: 900, minHeight: 480)
        .toolbar { toolbar }
        .navigationTitle(model.selectedDevice?.displayName ?? "KK LogDog")
        .navigationSubtitle(model.selectedDevice?.subtitle ?? "iOS 实时日志")
        .onReceive(NotificationCenter.default.publisher(for: .focusFilter)) { _ in queryFocused = true }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            devicePicker
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.isCapturing.toggle()
            } label: {
                Label(model.isCapturing ? "停止采集" : "开始采集",
                      systemImage: model.isCapturing ? "stop.circle" : "record.circle")
            }
            .help(model.isCapturing ? "停止采集（断开 idevicesyslog）" : "开始采集")

            Button {
                model.isPaused.toggle()
            } label: {
                Label(model.isPaused ? "继续显示" : "暂停显示",
                      systemImage: model.isPaused ? "play.fill" : "pause.fill")
            }
            .help("暂停刷新界面，后台继续采集（⌘P）")

            Toggle(isOn: $model.followTail) {
                Label("自动滚动", systemImage: "arrow.down.to.line")
            }
            .help("自动滚动到最新日志（⌘↓）")

            Button {
                model.clear()
            } label: {
                Label("清空", systemImage: "trash")
            }
            .help("清空日志（⌘K）")

            Button {
                model.showDetail.toggle()
            } label: {
                Label("详情", systemImage: "rectangle.bottomhalf.inset.filled")
            }
            .help("显示/隐藏详情面板")

            Menu {
                Button("导入日志文件…") { FileActions.importLog(model) }
                Divider()
                Button("导出筛选结果…") { FileActions.export(model, onlyFiltered: true) }
                Button("导出全部日志…") { FileActions.export(model, onlyFiltered: false) }
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            .help("导出 / 导入")
        }
    }

    private var devicePicker: some View {
        Menu {
            if model.devices.isEmpty {
                Text("未检测到设备，请用 USB 连接 iPhone")
            }
            ForEach(model.devices) { d in
                Button {
                    model.selectedUDID = d.udid
                } label: {
                    if d.udid == model.selectedUDID {
                        Label("\(d.displayName)  —  \(d.subtitle)", systemImage: "checkmark")
                    } else {
                        Text("\(d.displayName)  —  \(d.subtitle)")
                    }
                }
            }
            if model.selectedUDID != nil {
                Divider()
                Button("重启采集") { model.restartSession() }
                Button("重新读取 App 列表") { model.loadApps() }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.selectedDevice?.connected == true ? "iphone" : "iphone.slash")
                Text(model.selectedDevice?.displayName ?? "选择设备")
            }
        }
        .help("选择设备")
    }
}

extension Notification.Name {
    static let focusFilter = Notification.Name("kk.focusFilter")
}

@MainActor
enum FileActions {
    static func export(_ model: AppModel, onlyFiltered: Bool) {
        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let devName = model.selectedDevice?.displayName ?? "ios"
        panel.nameFieldStringValue = "\(devName)-\(df.string(from: Date())).log"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for f in ExportFormat.allCases { popup.addItem(withTitle: f.displayName) }
        let label = NSTextField(labelWithString: "格式：")
        let stack = NSStackView(views: [label, popup])
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = stack
        let handler = FormatChangeHandler(panel: panel)
        popup.target = handler
        popup.action = #selector(FormatChangeHandler.changed(_:))

        let response = withExtendedLifetime(handler) { panel.runModal() }
        guard response == .OK, let url = panel.url else { return }
        let format = ExportFormat.allCases[max(0, popup.indexOfSelectedItem)]
        let snapshot = model.store
        let seqs = onlyFiltered ? model.filtered : Array(snapshot.seqRange)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try LogExporter.write(seqs: seqs, from: snapshot, format: format, to: url)
                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                DispatchQueue.main.async {
                    let a = NSAlert(error: error)
                    a.runModal()
                }
            }
        }
    }

    static func importLog(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .log, .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let entries = try LogExporter.importFile(url)
                Task { @MainActor in model.importEntries(entries, name: url.lastPathComponent) }
            } catch {
                DispatchQueue.main.async { NSAlert(error: error).runModal() }
            }
        }
    }
}

/// 导出格式切换时同步修改文件扩展名
final class FormatChangeHandler: NSObject {
    weak var panel: NSSavePanel?
    init(panel: NSSavePanel) { self.panel = panel }

    @objc func changed(_ sender: NSPopUpButton) {
        guard let panel else { return }
        let f = ExportFormat.allCases[max(0, sender.indexOfSelectedItem)]
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + "." + f.fileExtension
    }
}
