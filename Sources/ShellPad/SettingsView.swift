import AppKit
import ShellPadCore
import SwiftUI

/// 设置窗口：资料库 / 终端 / 文件面板 / 更新
struct SettingsView: View {
    @ObservedObject private var settings = ShellPadSettings.shared
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var updater = AppUpdater.shared

    @State private var githubTokenInput = ""
    @State private var tokenSavedNotice = false

    private let monoFamilies = ["", "Menlo", "Monaco", "Courier New", "Andale Mono"]

    var body: some View {
        TabView {
            Form {
                Section("资料库工作目录") {
                    HStack {
                        Text(library.workdirURL?.path ?? "未配置")
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(library.workdirURL == nil ? .secondary : .primary)
                        Spacer()
                        Button("更改…") { chooseWorkdir() }
                        if library.workdirURL != nil {
                            Button("断开", role: .destructive) { library.disconnect() }
                        }
                    }
                    Text("目录下 commands/ 与 notes/ 作为命令与笔记来源，tunnels/ 存放端口转发配置（不含密码），与 ApexTerm 资料库工作台格式互通。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("资料库", systemImage: "books.vertical") }

            Form {
                Section("终端") {
                    Picker("等宽字体", selection: $settings.terminalFontFamily) {
                        Text("系统等宽（SF Mono）").tag("")
                        ForEach(monoFamilies.dropFirst(), id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    Picker("字号", selection: $settings.terminalFontSize) {
                        ForEach(Array(stride(from: 10.0, through: 18.0, by: 1.0)), id: \.self) { size in
                            Text("\(Int(size)) pt").tag(size)
                        }
                    }
                    Picker("配色主题", selection: $settings.terminalTheme) {
                        ForEach(TerminalTheme.builtIn) { theme in
                            Text(theme.title).tag(theme.key)
                        }
                    }
                    Picker("回滚最大行数", selection: $settings.terminalScrollback) {
                        Text("500 行").tag(500)
                        Text("1000 行").tag(1000)
                        Text("2000 行").tag(2000)
                        Text("5000 行").tag(5000)
                        Text("10000 行").tag(10000)
                    }
                    Text("回滚行数修改后，对重开 Shell 及新建页签生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("终端", systemImage: "terminal") }

            Form {
                Section("文件面板") {
                    Picker("停靠位置", selection: $settings.filePanelPosition) {
                        Text("下方").tag("bottom")
                        Text("上方").tag("top")
                        Text("左侧").tag("left")
                        Text("右侧").tag("right")
                    }
                    Toggle("启动时显示文件面板", isOn: $settings.filePanelVisible)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("文件面板", systemImage: "folder") }

            Form {
                Section("版本检查") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ShellPad v\(updater.currentVersion) (build \(updater.currentBuild))")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            if let date = updater.lastCheckedDate {
                                Text("上次检查：\(date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("立即检查更新") {
                            Task { await updater.checkForUpdates(manual: true) }
                        }
                    }
                    Toggle("启动时自动检查更新", isOn: $settings.autoCheckUpdates)
                }

                Section("更新源") {
                    Picker("更新方式", selection: $settings.updateSourceKind) {
                        ForEach(UpdateSourceKind.allCases) { kind in
                            Text(kind.displayName).tag(kind.rawValue)
                        }
                    }

                    if settings.updateSourceKind == UpdateSourceKind.github.rawValue {
                        TextField("GitHub 仓库 (owner/repo)", text: $settings.updateGithubRepo)
                        TextField("分支", text: $settings.updateGithubBranch)
                        HStack(spacing: 8) {
                            SecureField("GitHub Token（私有仓库必填，公开可留空）", text: $githubTokenInput)
                            Button(tokenSavedNotice ? "已保存" : "保存 Token") {
                                updater.saveGithubToken(githubTokenInput)
                                tokenSavedNotice = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    tokenSavedNotice = false
                                }
                            }
                        }
                        Text("Token 仅保存至本机 Application Support (0600)，不会同步到资料库。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if settings.updateSourceKind == UpdateSourceKind.libraryFolder.rawValue {
                        Text("将从资料库目录的 updates/version.json 与 updates/ShellPad.dmg 读取更新（配合 OneDrive/iCloud 自动同步，免配置 Token）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        TextField("version.json 地址", text: $settings.updateCustomFeedURL)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("更新", systemImage: "arrow.down.circle") }
            .onAppear {
                githubTokenInput = updater.loadGithubToken()
            }
        }
        .frame(width: 500, height: 360)
    }

    private func chooseWorkdir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "选择资料库工作目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try library.configure(workdir: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
