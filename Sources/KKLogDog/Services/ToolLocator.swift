import Foundation

/// 查找 libimobiledevice 命令行工具。
/// 优先级：设置里自定义的目录 > App 内置（Contents/Helpers）> Homebrew/MacPorts/PATH。
/// GUI 进程拿不到 shell 的 PATH，所以显式搜索常见目录。
enum ToolLocator {
    static let customDirKey = "toolsDirectory"

    /// App 内置工具目录：KKLogDog.app/Contents/Helpers
    static let bundledDir: String = Bundle.main.bundleURL
        .appendingPathComponent("Contents/Helpers", isDirectory: true).path

    static var searchDirs: [String] {
        var dirs: [String] = []
        if let custom = UserDefaults.standard.string(forKey: customDirKey), !custom.isEmpty {
            dirs.append((custom as NSString).expandingTildeInPath)
        }
        dirs.append(bundledDir)
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs += path.split(separator: ":").map(String.init)
        }
        return dirs
    }

    static func find(_ name: String) -> String? {
        let fm = FileManager.default
        for d in searchDirs {
            let p = (d as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static func isBundled(_ path: String) -> Bool { path.hasPrefix(bundledDir + "/") }

    /// 从网上下载的 DMG 里拷出来的 App 带有隔离属性，内置工具可能被系统拦截；启动时去掉（失败无妨）
    static func clearQuarantineOnBundledTools() {
        let fm = FileManager.default
        let frameworks = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks").path
        for dir in [bundledDir, frameworks] {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items {
                let p = (dir as NSString).appendingPathComponent(item)
                removexattr(p, "com.apple.quarantine", 0)
            }
        }
    }

    struct Output {
        var status: Int32
        var stdout: Data
        var stderr: String
    }

    /// 运行一个短命令并收集输出（带超时，阻塞调用线程）
    static func runSync(_ name: String, _ args: [String], timeout: TimeInterval = 15) -> Output? {
        guard let path = find(name) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        // stderr 放到另一个线程读，避免任一管道写满导致死锁
        final class Box: @unchecked Sendable { var data = Data() }
        let errBox = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        timer.cancel()
        return Output(status: p.terminationStatus, stdout: o, stderr: String(decoding: errBox.data, as: UTF8.self))
    }

    static func run(_ name: String, _ args: [String], timeout: TimeInterval = 15) async -> Output? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: runSync(name, args, timeout: timeout))
            }
        }
    }
}
