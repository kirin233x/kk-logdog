import Foundation

/// 日志级别。数值越大越严重，用于 `level:` 的最低级别过滤。
public enum LogLevel: UInt8, CaseIterable, Comparable, Sendable {
    case debug = 0
    case info = 1
    case notice = 2   // os_log 的 Default
    case warning = 3
    case error = 4
    case fault = 5

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    /// 单字母标签，类似 logcat 的 V/D/I/W/E/F
    public var letter: String {
        switch self {
        case .debug: return "D"
        case .info: return "I"
        case .notice: return "N"
        case .warning: return "W"
        case .error: return "E"
        case .fault: return "F"
        }
    }

    public var name: String {
        switch self {
        case .debug: return "Debug"
        case .info: return "Info"
        case .notice: return "Notice"
        case .warning: return "Warning"
        case .error: return "Error"
        case .fault: return "Fault"
        }
    }

    /// 从 idevicesyslog 的 `<Notice>` 之类文本解析，也接受查询语法里的缩写。
    public init?(text: String) {
        switch text.lowercased() {
        case "d", "v", "debug", "verbose": self = .debug
        case "i", "info": self = .info
        case "n", "notice", "default": self = .notice
        case "w", "warn", "warning": self = .warning
        case "e", "err", "error": self = .error
        case "f", "fault", "critical", "crit", "alert", "emergency", "emerg", "a": self = .fault
        default: return nil
        }
    }
}

/// 一条日志。值类型、字段尽量紧凑：百万行级别内存可控。
public struct LogEntry: Sendable {
    public enum Kind: UInt8, Sendable {
        case log
        /// 工具自己插入的标记行：设备断开/重连、清屏等
        case marker
    }

    /// 全局递增序号（清空后也不回退），过滤结果只存序号
    public var seq: Int
    public var kind: Kind
    public var level: LogLevel
    public var pid: Int32
    /// 主机收到这一行的时间（Unix 秒），用于 `age:` 过滤与无微秒格式时补毫秒
    public var hostTime: Double
    /// 展示用时间 "MM-dd HH:mm:ss.SSS"
    public var timeText: String
    public var device: String
    public var process: String
    /// 括号里的镜像名（库/子系统），如 UIKitCore
    public var image: String
    public var message: String

    public init(seq: Int = 0,
                kind: Kind = .log,
                level: LogLevel = .notice,
                pid: Int32 = 0,
                hostTime: Double = 0,
                timeText: String = "",
                device: String = "",
                process: String = "",
                image: String = "",
                message: String) {
        self.seq = seq
        self.kind = kind
        self.level = level
        self.pid = pid
        self.hostTime = hostTime
        self.timeText = timeText
        self.device = device
        self.process = process
        self.image = image
        self.message = message
    }

    public static func marker(_ text: String, at time: Double = Date().timeIntervalSince1970) -> LogEntry {
        LogEntry(kind: .marker, level: .notice, hostTime: time,
                 timeText: TimeFormat.hostText(time), process: "kk-logdog", message: text)
    }
}

/// 快速时间格式化（避免 DateFormatter 的开销）
public enum TimeFormat {
    @inline(__always)
    static func pad2(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }

    @inline(__always)
    static func pad3(_ v: Int) -> String { v < 10 ? "00\(v)" : (v < 100 ? "0\(v)" : "\(v)") }

    /// 主机时间 → "MM-dd HH:mm:ss.SSS"（本地时区）
    public static func hostText(_ t: Double) -> String {
        var secs = time_t(t)
        var tmv = tm()
        localtime_r(&secs, &tmv)
        let ms = Int((t - Double(secs)) * 1000) % 1000
        return "\(pad2(Int(tmv.tm_mon) + 1))-\(pad2(Int(tmv.tm_mday))) \(pad2(Int(tmv.tm_hour))):\(pad2(Int(tmv.tm_min))):\(pad2(Int(tmv.tm_sec))).\(pad3(max(0, ms)))"
    }

    /// 只取毫秒部分（无微秒的旧格式用主机时间补齐）
    public static func millis(_ t: Double) -> Int {
        Int((t - t.rounded(.down)) * 1000) % 1000
    }
}
