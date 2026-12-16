import Foundation
import LogDogCore

/// 演示模式：不连设备也能生成逼真的模拟日志（`KKLogDog --demo` 或环境变量 KKLOGDOG_DEMO=1）
final class DemoFeeder: @unchecked Sendable {
    static var isEnabled: Bool {
        CommandLine.arguments.contains("--demo") || ProcessInfo.processInfo.environment["KKLOGDOG_DEMO"] != nil
    }

    private let queue = DispatchQueue(label: "kk.logdog.demo")
    private var timer: DispatchSourceTimer?
    private var n = 0
    var onEntries: (@Sendable ([LogEntry]) -> Void)?
    /// 每秒行数
    var rate = 400

    private let procs: [(String, String, Int32)] = [
        ("MyShop", "CFNetwork", 2301), ("MyShop", "", 2301), ("MyShop", "UIKitCore", 2301),
        ("SpringBoard", "FrontBoard", 57), ("backboardd", "", 66), ("locationd", "CoreLocation", 91),
        ("kernel", "", 0), ("mediaserverd", "AudioToolbox", 120), ("QuickNotes", "", 3310),
        ("bluetoothd", "", 88), ("runningboardd", "RunningBoard", 45), ("MyShopWidget", "WidgetKit", 2420),
    ]

    private let messages: [(LogLevel, String)] = [
        (.notice, "Task <8F2C1A9E-71B4-4B6E-9C1F-2D3E4F5A6B7C>.<%d> finished with error [-1001] Error Domain=NSURLErrorDomain Code=-1001 \"请求超时。\""),
        (.info, "[Network] GET https://api.myshop.com/v2/products?page=%d status=200 cost=128ms"),
        (.debug, "viewDidAppear: ProductDetailViewController id=%d"),
        (.notice, "登录成功 user_id=%d token=eyJhbGciOiJIUzI1NiJ9…"),
        (.error, "Failed to decode JSON: keyNotFound(CodingKeys(stringValue: \"price\")) at index %d"),
        (.warning, "Memory warning received, purging image cache (%d MB)"),
        (.notice, "Scene update: com.myshop.app foreground=1 seq=%d"),
        (.info, "Received push notification payload:\n{\n  \"aps\": { \"alert\": \"您有新的订单\", \"badge\": %d },\n  \"orderId\": \"A20261216\"\n}"),
        (.fault, "Assertion failed: (count >= 0), function updateBadge, file BadgeManager.swift, line %d."),
        (.debug, "CoreLocation: didUpdateLocations lat=31.2304 lng=121.4737 acc=%dm"),
        (.notice, "HID event: touch phase=ended x=201 y=%d"),
    ]

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.2, repeating: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        var batch: [LogEntry] = []
        let count = max(1, rate / 20 + Int.random(in: -3...3))
        let now = Date().timeIntervalSince1970
        for _ in 0..<count {
            n += 1
            let p = procs[(n * 7 + Int.random(in: 0..<3)) % procs.count]
            let m = messages[Int.random(in: 0..<messages.count)]
            let msg = m.1.replacingOccurrences(of: "%d", with: String(Int.random(in: 1...9999)))
            batch.append(LogEntry(level: m.0, pid: p.2, hostTime: now, timeText: TimeFormat.hostText(now),
                                  process: p.0, image: p.1, message: msg))
        }
        onEntries?(batch)
    }
}
