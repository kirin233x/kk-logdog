import AppKit
import SwiftUI
import LogDogCore

enum Theme {
    private static var colorCounter = 0

    /// 深浅色自适应颜色。必须给名字：匿名动态颜色在 CoreText 拷贝属性时会变成 nil 导致崩溃。
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        colorCounter += 1
        return NSColor(name: NSColor.Name("kk.logdog.color.\(colorCounter)")) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    /// 在指定外观下解析出静态颜色（自绘时使用）
    static func resolved(_ c: NSColor, for appearance: NSAppearance) -> NSColor {
        var out = c
        appearance.performAsCurrentDrawingAppearance {
            out = c.usingColorSpace(.sRGB) ?? c
        }
        return out
    }

    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }

    // 日志区背景：深色模式接近终端
    static let logBackground = dynamic(light: hex(0xFBFBFC), dark: hex(0x1B1D23))
    static let headerText = NSColor.secondaryLabelColor
    static let timeColor = dynamic(light: hex(0x8A8F98), dark: hex(0x6E7681))
    static let pidColor = dynamic(light: hex(0xA0A4AB), dark: hex(0x5C6370))
    static let messageColor = dynamic(light: hex(0x24292F), dark: hex(0xD7DAE0))
    static let highlightBG = dynamic(light: hex(0xFFE58F), dark: hex(0x8A6D00, 0.85))
    static let highlightFG = dynamic(light: hex(0x000000), dark: hex(0xFFFFFF))
    // ⌘F 查找高亮（橙色，和过滤高亮的黄色区分）
    static let findBG = dynamic(light: hex(0xFF9F0A, 0.55), dark: hex(0xFF9F0A, 0.6))
    static let findFG = dynamic(light: hex(0x000000), dark: hex(0xFFFFFF))
    static let findMark = dynamic(light: hex(0xFF9F0A), dark: hex(0xFF9F0A))
    static let findCurrentRow = dynamic(light: hex(0xFF9F0A, 0.16), dark: hex(0xFF9F0A, 0.18))
    static let selectionFill = dynamic(light: hex(0x0A84FF, 0.16), dark: hex(0x0A84FF, 0.28))
    static let selectionFillInactive = dynamic(light: hex(0x000000, 0.07), dark: hex(0xFFFFFF, 0.09))
    static let markerBG = dynamic(light: hex(0xE8F0FE), dark: hex(0x22324A))
    static let markerFG = dynamic(light: hex(0x1A56DB), dark: hex(0x8AB4F8))

    private static func makeLevelColor(_ l: LogLevel) -> NSColor {
        switch l {
        case .debug: return dynamic(light: hex(0x8250DF), dark: hex(0xB392F0))
        case .info: return dynamic(light: hex(0x0969DA), dark: hex(0x79B8FF))
        case .notice: return dynamic(light: hex(0x1A7F37), dark: hex(0x85E89D))
        case .warning: return dynamic(light: hex(0x9A6700), dark: hex(0xFFD33D))
        case .error: return dynamic(light: hex(0xCF222E), dark: hex(0xFF7B72))
        case .fault: return dynamic(light: hex(0xFFFFFF), dark: hex(0xFFFFFF))
        }
    }

    /// 级别徽章背景
    private static func makeLevelBadge(_ l: LogLevel) -> NSColor {
        switch l {
        case .debug: return dynamic(light: hex(0x8250DF, 0.12), dark: hex(0xB392F0, 0.16))
        case .info: return dynamic(light: hex(0x0969DA, 0.12), dark: hex(0x79B8FF, 0.16))
        case .notice: return dynamic(light: hex(0x1A7F37, 0.12), dark: hex(0x85E89D, 0.14))
        case .warning: return dynamic(light: hex(0x9A6700, 0.14), dark: hex(0xFFD33D, 0.16))
        case .error: return dynamic(light: hex(0xCF222E, 0.14), dark: hex(0xFF7B72, 0.18))
        case .fault: return dynamic(light: hex(0xCF222E), dark: hex(0xDA3633))
        }
    }

    /// 整行淡淡的底色（仅 warning 以上）
    private static func makeRowTint(_ l: LogLevel) -> NSColor? {
        switch l {
        case .warning: return dynamic(light: hex(0xFFF8C5, 0.55), dark: hex(0xFFD33D, 0.05))
        case .error: return dynamic(light: hex(0xFFEBE9, 0.7), dark: hex(0xFF7B72, 0.08))
        case .fault: return dynamic(light: hex(0xFFD7D5, 0.8), dark: hex(0xDA3633, 0.16))
        default: return nil
        }
    }

    /// 消息文字颜色：错误类整行着色，类似 logcat
    private static func makeMessageColor(_ l: LogLevel) -> NSColor {
        switch l {
        case .error, .fault: return makeLevelColor(.error)
        case .warning: return makeLevelColor(.warning)
        case .debug: return dynamic(light: hex(0x57606A), dark: hex(0x9DA5B4))
        default: return messageColor
        }
    }

    // 预先生成，避免每个单元格都创建新颜色对象
    private static let levelColors = LogLevel.allCases.map(makeLevelColor)
    private static let levelBadges = LogLevel.allCases.map(makeLevelBadge)
    private static let rowTints = LogLevel.allCases.map(makeRowTint)
    private static let messageColors = LogLevel.allCases.map(makeMessageColor)

    static func levelColor(_ l: LogLevel) -> NSColor { levelColors[Int(l.rawValue)] }
    static func levelBadge(_ l: LogLevel) -> NSColor { levelBadges[Int(l.rawValue)] }
    static func rowTint(_ l: LogLevel) -> NSColor? { rowTints[Int(l.rawValue)] }
    static func messageColor(for l: LogLevel) -> NSColor { messageColors[Int(l.rawValue)] }

    // 进程名按哈希取稳定颜色，方便一眼区分
    private static let processPalette: [NSColor] = [
        dynamic(light: hex(0x0550AE), dark: hex(0x79C0FF)),
        dynamic(light: hex(0x8250DF), dark: hex(0xD2A8FF)),
        dynamic(light: hex(0x1A7F37), dark: hex(0x7EE787)),
        dynamic(light: hex(0xBC4C00), dark: hex(0xFFA657)),
        dynamic(light: hex(0xBF3989), dark: hex(0xFF9BCE)),
        dynamic(light: hex(0x0E7490), dark: hex(0x56D4DD)),
        dynamic(light: hex(0x6E7781), dark: hex(0xC9D1D9)),
        dynamic(light: hex(0x7D4E00), dark: hex(0xE3B341)),
    ]

    static func processColor(_ name: String) -> NSColor {
        var h: UInt32 = 2166136261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return processPalette[Int(h % UInt32(processPalette.count))]
    }

    static var fontSize: CGFloat {
        let v = UserDefaults.standard.double(forKey: "fontSize")
        return v > 0 ? CGFloat(v) : 12
    }

    static func mono(_ size: CGFloat = fontSize, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

extension LogLevel {
    var swiftUIColor: Color { Color(nsColor: Theme.levelColor(self == .fault ? .error : self)) }
}
