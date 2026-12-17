import Foundation

/// 把 libimobiledevice 工具的 stderr 翻译成可操作的中文提示
public enum DeviceErrors {
    public static func lockdownHint(_ code: Int) -> String {
        switch code {
        case -4, -20, -21, -29, -31: return "配对信息无效：请在 iPhone 上点「信任此电脑」，必要时重新插拔数据线"
        case -5: return "与设备建立加密连接失败（SSL）"
        case -7: return "设备响应超时，请重新插拔数据线"
        case -8: return "与 usbmuxd 通信失败，请重新插拔数据线"
        case -17: return "设备已锁定：请解锁 iPhone"
        case -18: return "已在 iPhone 上拒绝信任此电脑：请在 设置 → 通用 → 传输或还原 → 还原位置与隐私 后重新信任"
        case -19: return "请在 iPhone 上点「信任此电脑」并输入锁屏密码"
        case -36: return "Wi-Fi 连接不允许配对，请先用数据线连接并信任"
        default: return "无法连接设备 lockdownd（错误 \(code)）"
        }
    }

    /// 返回 nil 表示不是需要展示的错误
    public static func translate(_ line: String) -> String? {
        let l = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if l.isEmpty { return nil }
        if l.hasPrefix("Waiting for device") { return nil }
        if let r = l.range(of: "Could not connect to lockdownd: ") {
            let code = Int(l[r.upperBound...].trimmingCharacters(in: .whitespaces)) ?? 0
            return lockdownHint(code)
        }
        if l.contains("passcode protected") { return "设备已锁定：请解锁 iPhone 以继续" }
        if l.contains("Could not start") && l.contains("service") {
            if l.contains("Password protected") || l.contains("(-17)") { return "设备已锁定：请解锁 iPhone" }
            return "无法启动设备上的日志服务：\(l.replacingOccurrences(of: "ERROR: ", with: ""))"
        }
        if l.hasPrefix("Could not start logger") {
            return "无法启动设备日志服务（请确认 iPhone 已解锁并信任此电脑）"
        }
        if l.hasPrefix("No device found") { return "找不到设备，请检查数据线连接" }
        if l.hasPrefix("Device with udid") && l.contains("not found") { return "找不到设备，请检查数据线连接" }
        if l.hasPrefix("ERROR") || l.contains("rror") || l.hasPrefix("Could not") {
            return l
        }
        return nil
    }
}
