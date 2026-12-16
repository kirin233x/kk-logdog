import SwiftUI
import LogDogCore

/// 选中行的完整内容
struct DetailView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let e = model.selectedEntry {
                    Text(e.level.letter)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(e.level.swiftUIColor)
                        .frame(width: 18, height: 18)
                        .background(RoundedRectangle(cornerRadius: 4).fill(e.level.swiftUIColor.opacity(0.15)))
                    meta("时间", e.timeText)
                    meta("进程", e.process)
                    if !e.image.isEmpty { meta("镜像", e.image) }
                    meta("PID", String(e.pid))
                    if !e.device.isEmpty { meta("设备", e.device) }
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(e.message, forType: .string)
                    } label: { Label("复制消息", systemImage: "doc.on.doc") }
                        .controlSize(.small)
                } else {
                    Text("选中一行查看完整内容").foregroundStyle(.secondary).font(.system(size: 12))
                    Spacer()
                }
                Button {
                    model.showDetail = false
                } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("关闭详情")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)
            Divider()
            ScrollView {
                Text(model.selectedEntry?.message ?? "")
                    .font(.system(size: Theme.fontSize, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: Theme.logBackground))
        }
    }

    private func meta(_ k: String, _ v: String) -> some View {
        HStack(spacing: 4) {
            Text(k).foregroundStyle(.secondary)
            Text(v).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).lineLimit(1)
        }
        .font(.system(size: 11.5))
    }
}

struct StatusBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            stateView
            Spacer()
            if model.isPaused {
                Label("显示已暂停（仍在后台采集）", systemImage: "pause.circle.fill")
                    .foregroundStyle(.orange)
            }
            if !model.followTail {
                Button {
                    model.followTail = true
                } label: {
                    Label("跳到最新", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
            stat("显示", model.shownCount)
            stat("总计", model.totalCount)
            Text("\(model.linesPerSecond) 行/秒")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 70, alignment: .trailing)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private func stat(_ k: String, _ v: Int) -> some View {
        HStack(spacing: 3) {
            Text(k).foregroundStyle(.secondary)
            Text(v.formatted()).monospacedDigit()
        }
    }

    @ViewBuilder
    private var stateView: some View {
        HStack(spacing: 6) {
            Circle().fill(stateColor).frame(width: 7, height: 7)
            Text(stateText).lineLimit(1).truncationMode(.tail)
        }
    }

    private var stateColor: Color {
        switch model.sessionState {
        case .running: return .green
        case .starting: return .yellow
        case .waiting: return .orange
        case .failed: return .red
        case .stopped: return .gray
        }
    }

    private var stateText: String {
        let dev = model.selectedDevice?.displayName ?? (model.selectedUDID == nil ? "未选择设备" : "设备")
        switch model.sessionState {
        case .running: return "正在采集 · \(dev)"
        case .starting: return "正在连接 \(dev)…"
        case .waiting(let m): return m
        case .failed(let m): return m
        case .stopped: return model.isCapturing ? (model.selectedUDID == nil ? "等待 iPhone 连接 USB…" : "已停止") : "采集已停止"
        }
    }
}
