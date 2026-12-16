import Foundation

public enum ExportFormat: String, CaseIterable, Sendable {
    /// 可再次导入本工具的文本格式
    case text
    /// 每行一个 JSON 对象
    case jsonl

    public var fileExtension: String {
        switch self {
        case .text: return "log"
        case .jsonl: return "jsonl"
        }
    }

    public var displayName: String {
        switch self {
        case .text: return "文本 (.log)"
        case .jsonl: return "JSON Lines (.jsonl)"
        }
    }
}

public enum LogExporter {
    /// 单行文本格式：`12-16 10:44:21.123 [57] SpringBoard(FrontBoard) <Notice>: message`
    public static func textLine(_ e: LogEntry) -> String {
        var s = e.timeText
        s += " ["
        s += String(e.pid)
        s += "] "
        s += e.process.isEmpty ? "-" : e.process
        if !e.image.isEmpty { s += "(" + e.image + ")" }
        s += e.kind == .marker ? " <Marker>: " : " <" + e.level.name + ">: "
        s += e.message
        return s
    }

    public static func jsonLine(_ e: LogEntry) -> String {
        var s = "{\"time\":"
        s += quote(e.timeText)
        s += ",\"level\":" + quote(e.kind == .marker ? "Marker" : e.level.name)
        s += ",\"pid\":" + String(e.pid)
        s += ",\"process\":" + quote(e.process)
        s += ",\"image\":" + quote(e.image)
        if !e.device.isEmpty { s += ",\"device\":" + quote(e.device) }
        s += ",\"message\":" + quote(e.message)
        s += "}"
        return s
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        out.reserveCapacity(s.utf8.count + 2)
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 {
                    out += String(format: "\\u%04x", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        out += "\""
        return out
    }

    public static func line(_ e: LogEntry, format: ExportFormat) -> String {
        format == .text ? textLine(e) : jsonLine(e)
    }

    /// 流式写文件，内存占用恒定
    public static func write(seqs: [Int], from store: LogStore, format: ExportFormat, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        var buf = Data()
        buf.reserveCapacity(1 << 20)
        for seq in seqs {
            guard let e = store.entry(seq) else { continue }
            buf.append(contentsOf: line(e, format: format).utf8)
            buf.append(0x0A)
            if buf.count >= 1 << 20 {
                fh.write(buf)
                buf.removeAll(keepingCapacity: true)
            }
        }
        if !buf.isEmpty { fh.write(buf) }
    }

    /// 导入 idevicesyslog 原始输出或本工具导出的文本
    public static func importFile(_ url: URL) throws -> [LogEntry] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let decoder = SyslogStreamDecoder()
        var out: [LogEntry] = []
        let t = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
        for ev in decoder.feed(data, hostTime: t) {
            if case .entries(let es) = ev { out += es }
        }
        out += decoder.finish(hostTime: t)
        return out
    }
}
