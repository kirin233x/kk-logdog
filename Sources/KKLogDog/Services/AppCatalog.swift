import Foundation
import LogDogCore

/// 设备上安装的 App（用于按包名筛选：包名 → 可执行文件名 = 日志里的进程名）
struct AppInfo: Identifiable, Hashable, Sendable {
    var bundleID: String
    var executable: String
    var name: String
    var isUser: Bool
    var id: String { bundleID }
}

enum AppCatalog {
    /// 阻塞调用，请在后台线程使用。兼容 ideviceinstaller 1.2（子命令）与 1.1（-l -o xml）两种语法。
    static func load(udid: String, network: Bool) -> Result<[AppInfo], Error> {
        guard ToolLocator.find("ideviceinstaller") != nil else {
            return .failure(CatalogError("未找到 ideviceinstaller，仍可按进程名筛选"))
        }
        var base = ["-u", udid]
        if network { base.append("-n") }
        let attrs = ["CFBundleIdentifier", "CFBundleExecutable", "CFBundleDisplayName", "CFBundleName", "ApplicationType"]
            .flatMap { ["-a", $0] }

        // 内置的是 ideviceinstaller 1.2（子命令语法）；只有用户自定义的旧版才需要 1.1 语法
        var attempts: [[String]] = [base + ["list", "--all", "--xml"] + attrs]
        if let p = ToolLocator.find("ideviceinstaller"), !ToolLocator.isBundled(p) {
            attempts.append(base + ["-l", "-o", "xml", "-o", "list_all"])
        }
        var lastError = "ideviceinstaller 执行失败"
        for args in attempts {
            guard let out = ToolLocator.runSync("ideviceinstaller", args, timeout: 30) else { continue }
            if out.status == 0, let apps = parse(out.stdout), !apps.isEmpty {
                return .success(apps)
            }
            // 优先保留第一次（新语法）的错误，后面的兼容尝试往往只会报“参数无效”
            if lastError == "ideviceinstaller 执行失败" {
                let errLine = out.stderr.split(whereSeparator: \.isNewline).map(String.init)
                    .first { DeviceErrors.translate($0) != nil }
                if let e = errLine { lastError = DeviceErrors.translate(e) ?? e }
                else if !out.stderr.isEmpty { lastError = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }
        return .failure(CatalogError(lastError))
    }

    static func parse(_ data: Data) -> [AppInfo]? {
        // 输出前面可能带有非 plist 的提示行，从 "<?xml" 开始截取
        var d = data
        if let r = d.range(of: Data("<?xml".utf8)), r.lowerBound > 0 {
            d = d.subdata(in: r.lowerBound..<d.endIndex)
        }
        guard let arr = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [[String: Any]] else {
            return nil
        }
        var apps: [AppInfo] = []
        for dict in arr {
            guard let bid = dict["CFBundleIdentifier"] as? String else { continue }
            let exe = (dict["CFBundleExecutable"] as? String) ?? bid.split(separator: ".").last.map(String.init) ?? bid
            let name = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) ?? exe
            let type = dict["ApplicationType"] as? String
            apps.append(AppInfo(bundleID: bid, executable: exe, name: name, isUser: type == nil || type == "User"))
        }
        return apps.sorted {
            if $0.isUser != $1.isUser { return $0.isUser }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    struct CatalogError: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
}
