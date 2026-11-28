import ShellPadCore
import SwiftUI

/// 应用更新检查与下载安装弹窗
struct UpdateSheet: View {
    @ObservedObject private var updater = AppUpdater.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(PadStyle.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ShellPad 软件更新")
                        .font(.headline)
                    Text("当前版本：v\(updater.currentVersion) (build \(updater.currentBuild))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                }
                Spacer()
                PadIconButton(icon: "xmark", label: "关闭", size: 24, iconSize: 10) {
                    updater.isSheetPresented = false
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            contentView
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            footerButtons
        }
        .padding(20)
        .frame(width: 460)
        .background(PadStyle.surface)
    }

    @ViewBuilder
    private var contentView: some View {
        switch updater.state {
        case .idle, .checking:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在检查新版本…")
                    .font(.callout)
                    .foregroundStyle(PadStyle.secondary)
            }
            .padding(.vertical, 12)

        case .upToDate:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(PadStyle.success)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前已是最新版本")
                        .font(.system(size: 13, weight: .semibold))
                    Text("无需更新，所有功能均为最新状态。")
                        .font(.caption)
                        .foregroundStyle(PadStyle.secondary)
                }
            }
            .padding(.vertical, 10)

        case .available(let manifest):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("发现新版本 v\(manifest.version)")
                        .font(.system(size: 14, weight: .semibold))
                    Text("build \(manifest.build)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(PadStyle.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PadStyle.accent.opacity(0.12), in: Capsule())
                }

                if let notes = manifest.notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ScrollView {
                        Text(notes)
                            .font(.system(size: 12))
                            .foregroundStyle(PadStyle.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxHeight: 140)
                    .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                Text("安装过程会自动校验签名与清除 macOS 隔离属性，完成后自动重启。")
                    .font(.caption2)
                    .foregroundStyle(PadStyle.secondary)
            }

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("正在下载更新包…")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                }
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
            }
            .padding(.vertical, 10)

        case .installing:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在校验安装包并准备重启更新…")
                    .font(.callout)
                    .foregroundStyle(PadStyle.secondary)
            }
            .padding(.vertical, 12)

        case .error(let message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(PadStyle.error)
                    .font(.system(size: 15))
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(PadStyle.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PadStyle.error.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        HStack {
            if let date = updater.lastCheckedDate {
                Text("上次检查：\(date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(PadStyle.tertiary)
            }
            Spacer()

            switch updater.state {
            case .available(let manifest):
                Button("稍后提醒") {
                    updater.isSheetPresented = false
                }
                Button("下载并安装重启") {
                    Task {
                        await updater.downloadAndInstall(manifest)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .error, .upToDate:
                if case .error = updater.state {
                    Button("打开设置…") {
                        updater.isSheetPresented = false
                        openSettings()
                    }
                }
                Button("重新检查") {
                    Task { await updater.checkForUpdates(manual: true) }
                }
                Button("关闭") {
                    updater.isSheetPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .downloading, .installing:
                Button("取消") {
                    updater.isSheetPresented = false
                }
                .disabled(true)

            case .idle, .checking:
                Button("关闭") {
                    updater.isSheetPresented = false
                }
            }
        }
    }
}
