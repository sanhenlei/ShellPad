import AppKit
import ShellPadCore
import SwiftUI

/// 工作目录配置弹窗：默认目录 / 自选目录 / 稍后
struct WorkdirSheet: View {
    @ObservedObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "externaldrive.fill.badge.timemachine")
                .font(.system(size: 32))
                .foregroundStyle(.tint)
            Text("资料库工作目录")
                .font(.title3.bold())
            Text("目录下的 commands/ 与 notes/ 作为命令与笔记来源。\n与 ApexTerm 资料库工作台格式互通，可直接共用同一目录。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            VStack(spacing: 10) {
                Button {
                    configure(URL(fileURLWithPath: ShellPadSettings.defaultLibraryWorkdirPath, isDirectory: true))
                } label: {
                    Text("使用默认目录（~/Documents/AetherTerm）")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)

                Button {
                    chooseDirectory()
                } label: {
                    Text("选择目录…")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 24)

            Button("稍后再说") { dismiss() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(width: 420)
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "选择资料库工作目录（建议放在 iCloud Drive 内可多机同步）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        configure(url)
    }

    private func configure(_ url: URL) {
        do {
            try store.configure(workdir: url)
            dismiss()
        } catch {
            // 配置失败保持弹窗打开，用户可重选
            NSAlert(error: error).runModal()
        }
    }
}
