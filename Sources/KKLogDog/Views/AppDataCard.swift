import SwiftUI
import AppKit

/// 日志区右下角的「导出 App 数据」进度 / 结果卡片
struct AppDataCardContainer: View {
    @ObservedObject var state: AppDataExport

    var body: some View {
        if let job = state.job {
            AppDataCard(job: job, cancel: { state.cancel() }, dismiss: { state.dismiss() })
                .padding(14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct AppDataCard: View {
    let job: AppDataExport.Job
    let cancel: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                    Text(job.bundleID)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if job.phase != .running {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .help("关闭")
                }
            }

            switch job.phase {
            case .running:
                ProgressView().progressViewStyle(.linear)
                HStack {
                    Text(job.files > 0 ? "已导出 \(job.files) 个文件 · \(size)" : "正在连接设备…")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消", action: cancel).controlSize(.small)
                }
            case .done, .cancelled:
                VStack(alignment: .leading, spacing: 4) {
                    if let m = job.mode {
                        Label(m.title, systemImage: m == .container ? "shippingbox" : "doc.on.doc")
                    }
                    Label("\(job.files) 个文件 · \(size)", systemImage: "folder")
                    if !job.fileErrors.isEmpty {
                        Label("\(job.fileErrors.count) 个文件读取失败（已跳过）", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help(job.fileErrors.prefix(20).joined(separator: "\n"))
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                    } label: {
                        Label("在 Finder 中显示", systemImage: "folder")
                    }
                    .controlSize(.small)
                    .disabled(!FileManager.default.fileExists(atPath: job.destination.path))
                }
            case .failed:
                ScrollView {
                    Text(job.message ?? "导出失败")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 160)
            }
        }
        .padding(14)
        .frame(width: 340)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }

    private var size: String {
        ByteCountFormatter.string(fromByteCount: job.bytes, countStyle: .file)
    }

    private var title: String {
        switch job.phase {
        case .running: return "正在导出「\(job.appName)」的数据"
        case .done: return job.fileErrors.isEmpty ? "「\(job.appName)」导出完成" : "「\(job.appName)」导出完成（部分文件失败）"
        case .failed: return "无法导出「\(job.appName)」"
        case .cancelled: return "已取消导出「\(job.appName)」"
        }
    }

    private var icon: some View {
        let (name, color): (String, Color) = {
            switch job.phase {
            case .running: return ("arrow.down.circle.fill", .blue)
            case .done: return ("checkmark.circle.fill", .green)
            case .failed: return ("xmark.octagon.fill", .red)
            case .cancelled: return ("stop.circle.fill", .gray)
            }
        }()
        return Image(systemName: name)
            .font(.system(size: 22))
            .foregroundStyle(color)
    }
}
