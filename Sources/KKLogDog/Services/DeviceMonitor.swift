import Foundation
import Darwin

struct DeviceInfo: Identifiable, Hashable {
    var udid: String
    var usb: Bool
    var wifi: Bool
    var name: String?
    var productType: String?
    var productVersion: String?

    var id: String { udid }
    var connected: Bool { usb || wifi }

    /// 用户给手机起的名字；没读到时用机型名
    var displayName: String { name ?? modelName ?? shortUDID }

    /// 市场名称，例如 iPhone16,1 → iPhone 15 Pro
    var modelName: String? { productType.map(DeviceModels.marketingName) }

    var connectionText: String { connected ? (usb ? "USB" : "Wi-Fi") : "离线" }

    var subtitle: String {
        var parts: [String] = []
        if let m = modelName, m != displayName { parts.append(m) }
        if let v = productVersion { parts.append("iOS \(v)") }
        parts.append(connectionText)
        return parts.joined(separator: " · ")
    }

    var shortUDID: String { udid.count > 12 ? String(udid.prefix(8)) + "…" + String(udid.suffix(4)) : udid }
}

/// 直接监听 usbmuxd 的 unix socket，实时得到插拔事件（无需轮询）。
/// 连接失败时（极少见）降级为每 2 秒执行一次 `idevice_id -l`。
final class DeviceMonitor: @unchecked Sendable {
    enum Event: Sendable {
        case attached(udid: String, network: Bool)
        case detached(udid: String, network: Bool)
    }

    /// 在后台线程回调
    var onEvent: (@Sendable (Event) -> Void)?

    private var thread: Thread?
    private var stopped = false
    private var fd: Int32 = -1
    private let lock = NSLock()

    func start() {
        stopped = false
        let t = Thread { [weak self] in self?.runLoop() }
        t.name = "usbmuxd-listener"
        t.qualityOfService = .utility
        thread = t
        t.start()
    }

    func stop() {
        lock.lock()
        stopped = true
        if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR) }
        lock.unlock()
    }

    private func emit(_ e: Event) {
        onEvent?(e)
    }

    private func runLoop() {
        var failures = 0
        while !isStopped {
            if listenOnce() {
                failures = 0
            } else {
                failures += 1
                if failures >= 2 {
                    // usbmuxd socket 不可用，轮询兜底
                    pollOnce()
                }
            }
            Thread.sleep(forTimeInterval: 2)
        }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    // MARK: - usbmuxd 协议

    /// 一次 Listen 会话，socket 断开后返回。返回值表示是否成功建立过连接。
    private func listenOnce() -> Bool {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = "/var/run/usbmuxd"
        _ = withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            path.utf8CString.withUnsafeBytes { src in
                memcpy(buf.baseAddress!, src.baseAddress!, min(buf.count - 1, src.count))
            }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0 else { close(s); return false }
        lock.lock(); fd = s; lock.unlock()
        defer {
            lock.lock(); fd = -1; lock.unlock()
            close(s)
        }

        let req: [String: Any] = [
            "MessageType": "Listen",
            "ClientVersionString": "kk-logdog",
            "ProgName": "kk-logdog",
            "kLibUSBMuxVersion": 3,
        ]
        guard let payload = try? PropertyListSerialization.data(fromPropertyList: req, format: .xml, options: 0),
              send(s, payload, tag: 1)
        else { return false }

        var idToUDID: [Int: (udid: String, network: Bool)] = [:]
        while !isStopped {
            guard let msg = receive(s) else { break }
            guard let type = msg["MessageType"] as? String else { continue }
            switch type {
            case "Attached":
                let props = msg["Properties"] as? [String: Any] ?? [:]
                guard let devID = (msg["DeviceID"] as? Int) ?? (props["DeviceID"] as? Int),
                      var udid = props["SerialNumber"] as? String else { continue }
                if udid.count == 24 { // Apple usbmuxd 返回的 UDID 没有中划线
                    udid.insert("-", at: udid.index(udid.startIndex, offsetBy: 8))
                }
                let network = (props["ConnectionType"] as? String) == "Network"
                idToUDID[devID] = (udid, network)
                emit(.attached(udid: udid, network: network))
            case "Detached":
                if let devID = msg["DeviceID"] as? Int, let d = idToUDID.removeValue(forKey: devID) {
                    emit(.detached(udid: d.udid, network: d.network))
                }
            default:
                break
            }
        }
        // socket 断开：认为所有设备都已断开，重连后会重新收到 Attached
        for d in idToUDID.values { emit(.detached(udid: d.udid, network: d.network)) }
        return true
    }

    private func send(_ s: Int32, _ payload: Data, tag: UInt32) -> Bool {
        var header = [UInt32](repeating: 0, count: 4)
        header[0] = UInt32(16 + payload.count).littleEndian
        header[1] = UInt32(1).littleEndian   // version
        header[2] = UInt32(8).littleEndian   // MESSAGE_PLIST
        header[3] = tag.littleEndian
        var data = header.withUnsafeBytes { Data($0) }
        data.append(payload)
        return data.withUnsafeBytes { buf -> Bool in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(s, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }

    private func readExact(_ s: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var off = 0
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            while off < count {
                let n = Darwin.read(s, buf.baseAddress! + off, count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        return ok ? data : nil
    }

    private func receive(_ s: Int32) -> [String: Any]? {
        guard let h = readExact(s, 16) else { return nil }
        let length = h.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard length >= 16, length < 16 * 1024 * 1024 else { return nil }
        guard let body = readExact(s, length - 16) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: body, format: nil)) as? [String: Any] ?? [:]
    }

    // MARK: - 兜底轮询

    private var polled: Set<String> = []

    private func pollOnce() {
        guard let out = ToolLocator.runSync("idevice_id", ["-l"], timeout: 5), out.status == 0 else { return }
        let now = Set(String(decoding: out.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
        for u in now.subtracting(polled) { emit(.attached(udid: u, network: false)) }
        for u in polled.subtracting(now) { emit(.detached(udid: u, network: false)) }
        polled = now
    }
}

/// 读取设备名、型号、系统版本
enum DeviceInfoLoader {
    /// 阻塞调用，请在后台线程使用
    static func load(udid: String, network: Bool) -> (name: String?, type: String?, version: String?) {
        var args = ["-u", udid]
        if network { args.append("-n") }
        guard let out = ToolLocator.runSync("ideviceinfo", args, timeout: 8), out.status == 0 else {
            return (nil, nil, nil)
        }
        var name: String?, type: String?, version: String?
        for line in String(decoding: out.stdout, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard let r = line.range(of: ": ") else { continue }
            let k = line[line.startIndex..<r.lowerBound]
            let v = String(line[r.upperBound...])
            switch k {
            case "DeviceName": name = v
            case "ProductType": type = v
            case "ProductVersion": version = v
            default: break
            }
        }
        return (name, type, version)
    }
}
