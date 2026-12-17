import Foundation
import AppKit
import LogDogCore

/// 「导出 App 数据」的状态（同一时间只进行一个导出）
@MainActor
final class AppDataExport: ObservableObject {
    enum Phase: Equatable { case running, done, failed, cancelled }

    struct Job {
        var appName: String
        var bundleID: String
        var destination: URL
        var phase: Phase = .running
        var files = 0
        var bytes: Int64 = 0
        var mode: ContainerExporter.Mode?
        var message: String?
        var fileErrors: [String] = []
    }

    @Published var job: Job?
    var exporter: ContainerExporter?

    var isRunning: Bool { job?.phase == .running }

    func cancel() { exporter?.cancel() }

    func dismiss() {
        guard !isRunning else { return }
        job = nil
    }
}

extension AppModel {
    /// 侧边栏里恰好选中一个用户 App 时返回它（菜单栏「导出 App 数据」用）
    var selectedApp: AppInfo? {
        guard filter.processes.count == 1, let p = filter.processes.first else { return nil }
        return apps.first { $0.executable == p }
    }

    func exportAppData(_ app: AppInfo) {
        let state = appData
        if state.isRunning {
            NSSound.beep()
            return
        }
        guard let device = selectedDevice, device.connected else {
            alert("设备未连接", "请先用数据线连接 iPhone 再导出 App 数据。")
            return
        }

        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        panel.title = "导出 App 数据"
        panel.message = "把「\(app.name)」（\(app.bundleID)）的沙盒数据导出到一个新文件夹"
        panel.prompt = "导出"
        panel.nameFieldLabel = "文件夹名："
        panel.nameFieldStringValue = "\(app.name)-\(df.string(from: Date()))"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // 已存在（用户在保存面板里确认了替换）：先移到废纸篓，afcclient 需要目标不存在
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                alert("无法替换已有文件夹", error.localizedDescription)
                return
            }
        }

        let ex = ContainerExporter(udid: device.udid, network: !device.usb && device.wifi,
                                   bundleID: app.bundleID, destination: url)
        state.exporter = ex
        state.job = AppDataExport.Job(appName: app.name, bundleID: app.bundleID, destination: url)

        ex.onProgress = { files, bytes in
            Task { @MainActor in
                guard state.exporter === ex, state.job?.phase == .running else { return }
                state.job?.files = files
                state.job?.bytes = bytes
            }
        }
        ex.onFinish = { o in
            Task { @MainActor in
                guard state.exporter === ex, var job = state.job else { return }
                state.exporter = nil
                job.files = o.files
                job.bytes = o.bytes
                job.mode = o.mode
                job.fileErrors = o.fileErrors
                if o.cancelled {
                    job.phase = .cancelled
                } else if let f = o.fatal {
                    job.phase = .failed
                    job.message = f
                } else {
                    job.phase = .done
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                state.job = job
            }
        }
        ex.start()
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    /// 截图用：演示模式下展示一个已完成的导出卡片
    func showDemoAppDataResult() {
        appData.job = AppDataExport.Job(appName: "我的商城", bundleID: "com.myshop.app",
                                        destination: URL(fileURLWithPath: NSHomeDirectory() + "/Desktop/我的商城-20261217"),
                                        phase: .done, files: 128, bytes: 5_612_032, mode: .container,
                                        message: nil, fileErrors: [])
    }
}
