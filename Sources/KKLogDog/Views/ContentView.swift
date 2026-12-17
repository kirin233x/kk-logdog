import SwiftUI
import UniformTypeIdentifiers
import LogDogCore

struct ContentView: View {
    @ObservedObject var model: AppModel
    @FocusState private var queryFocused: Bool
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(model: model)
        } detail: {
            detail
        }
        .frame(minWidth: 960, minHeight: 520)
        .onReceive(NotificationCenter.default.publisher(for: .focusFilter)) { _ in queryFocused = true }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            FilterBar(model: model, queryFocused: $queryFocused)
            FindBarContainer(model: model, find: model.find)
            Divider()
            // 表格始终是同一个视图实例（不能放进 if/else，否则会被重建）
            LogTableView(model: model)
                .overlay { EmptyStateView(model: model) }
                .overlay(alignment: .bottomTrailing) { AppDataCardContainer(state: model.appData) }
            Divider()
            StatusBar(model: model)
        }
        .background(Color(nsColor: Theme.logBackground))
        .inspector(isPresented: $model.showDetail) {
            InspectorView(model: model, find: model.find)
                .inspectorColumnWidth(min: 260, ideal: 340, max: 640)
        }
        .toolbar { toolbar }
        .navigationTitle(model.selectedDevice?.displayName ?? "KK LogDog")
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        guard let d = model.selectedDevice else { return "iOS 实时日志" }
        var parts: [String] = []
        if let m = d.modelName, m != d.displayName { parts.append(m) }
        if let v = d.productVersion { parts.append("iOS \(v)") }
        parts.append(d.connectionText)
        return parts.joined(separator: " · ")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            ToolbarActions(model: model)
        }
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
