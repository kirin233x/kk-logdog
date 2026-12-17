import Foundation
import LogDogCore

/// 导出 App 沙盒数据（类似 `ios-deploy --download`），用内置的 afcclient 走 house_arrest 服务：
/// 1. 先请求完整容器（VendContainer：Documents / Library / tmp）——只有开发签名（get-task-allow）的包允许；
/// 2. 失败再请求 Documents（VendDocuments）——需要 App 开启了「文件共享」UIFileSharingEnabled；
/// 3. 都不行就报错（Ad-hoc / TestFlight / App Store 包通常属于这种情况）。
final class ContainerExporter: @unchecked Sendable {
    enum Mode: Sendable {
        case container, documents

        var flag: String { self == .container ? "--container" : "--documents" }
        var title: String { self == .container ? "完整沙盒（Documents / Library / tmp）" : "仅 Documents（文件共享）" }
    }

    struct Outcome: Sendable {
        var mode: Mode?
        var files = 0
        var bytes: Int64 = 0
        /// 单个文件失败（不影响其它文件）
        var fileErrors: [String] = []
        /// 整体失败的原因；nil 表示已导出（可能部分失败）
        var fatal: String?
        var cancelled = false
    }

    let udid: String
    let network: Bool
    let bundleID: String
    let destination: URL

    /// 后台线程回调
    var onProgress: (@Sendable (_ files: Int, _ bytes: Int64) -> Void)?
    var onFinish: (@Sendable (Outcome) -> Void)?

    private let lock = NSLock()
    private var process: Process?
    private var cancelledFlag = false

    init(udid: String, network: Bool, bundleID: String, destination: URL) {
        self.udid = udid
        self.network = network
        self.bundleID = bundleID
        self.destination = destination
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async { self.run() }
    }

    func cancel() {
        lock.lock()
        cancelledFlag = true
        process?.terminate()
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelledFlag
    }

    // MARK: -

    private func run() {
        guard let tool = ToolLocator.find("afcclient") else {
            finish(Outcome(fatal: "未找到 afcclient（App 内置工具缺失，请重新下载安装最新版本）"))
            return
        }
        var attemptErrors: [String] = []
        for mode in [Mode.container, .documents] {
            if isCancelled { break }
            var args = ["-u", udid]
            if network { args.append("-n") }
            // "--" 之后是 afcclient 的子命令，避免 "-rf" 被当成 afcclient 自己的选项
            args += [mode.flag, bundleID, "--", "get", "-rf", "/", destination.path]
            let r = execute(tool, args)

            if isCancelled {
                var o = count()
                o.mode = mode
                o.cancelled = true
                finish(o)
                return
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                var o = count()
                o.mode = mode
                o.fileErrors = r.stdout
                    .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                    .map(String.init)
                    .filter { $0.hasPrefix("Error:") }
                finish(o)
                return
            }
            attemptErrors.append(Self.errorText(stdout: r.stdout, stderr: r.stderr, status: r.status))
        }
        if isCancelled {
            finish(Outcome(cancelled: true))
            return
        }
        finish(Outcome(fatal: Self.explain(attemptErrors, bundleID: bundleID)))
    }

    private func finish(_ o: Outcome) {
        onFinish?(o)
    }

    private struct Run {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    /// 运行 afcclient；期间每 0.5 秒统计一次已导出的文件数
    private func execute(_ tool: String, _ args: [String]) -> Run {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice

        let outBox = DataBox(), errBox = DataBox()
        let group = DispatchGroup()
        for (pipe, box) in [(out, outBox), (err, errBox)] {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
        }

        lock.lock()
        if cancelledFlag {
            lock.unlock()
            return Run(status: -1, stdout: "", stderr: "")
        }
        do {
            try p.run()
        } catch {
            lock.unlock()
            return Run(status: -1, stdout: "", stderr: "ERROR: 无法启动 afcclient：\(error.localizedDescription)")
        }
        process = p
        lock.unlock()

        while p.isRunning {
            Thread.sleep(forTimeInterval: 0.5)
            if FileManager.default.fileExists(atPath: destination.path) {
                let c = count()
                onProgress?(c.files, c.bytes)
            }
        }
        p.waitUntilExit()
        group.wait()
        lock.lock(); process = nil; lock.unlock()
        return Run(status: p.terminationStatus,
                   stdout: String(decoding: outBox.data, as: UTF8.self),
                   stderr: String(decoding: errBox.data, as: UTF8.self))
    }

    private func count() -> Outcome {
        var o = Outcome()
        guard let e = FileManager.default.enumerator(at: destination,
                                                     includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return o }
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
            o.files += 1
            o.bytes += Int64(v.fileSize ?? 0)
        }
        return o
    }

    // MARK: - 错误说明

    static func errorText(stdout: String, stderr: String, status: Int32) -> String {
        let lines = (stderr + "\n" + stdout)
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // 第一行是真正的错误，后面常常是对它的解释
        if let l = lines.first(where: { $0.hasPrefix("ERROR") || $0.hasPrefix("Error") || $0.hasPrefix("Could not") || $0.hasPrefix("No device") }) {
            return l
        }
        return lines.first ?? "afcclient 退出码 \(status)"
    }

    static func explain(_ errors: [String], bundleID: String) -> String {
        let joined = errors.joined(separator: "\n")
        // 设备层面的问题（未信任、锁屏、断开）：给出对应提示
        if let l = errors.first(where: { $0.contains("lockdownd") || $0.contains("No device") || $0.contains("not found") }),
           let hint = DeviceErrors.translate(l) {
            return hint + "\n\n原始错误：" + l
        }
        if joined.contains("LookupFailed") || joined.contains("ERROR: ") {
            return """
            这个 App 不支持导出沙盒数据：
            • 不是开发签名（Ad-hoc / TestFlight / App Store 包没有 get-task-allow），无法读取完整沙盒；
            • 也没有开启「文件共享」（Info.plist 中的 UIFileSharingEnabled），无法读取 Documents。

            如需导出，可用 Development 证书打包，或在 Info.plist 里打开 UIFileSharingEnabled。

            原始错误：\(errors.joined(separator: " / "))
            """
        }
        return "导出失败（\(bundleID)）：\(errors.joined(separator: " / "))"
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
