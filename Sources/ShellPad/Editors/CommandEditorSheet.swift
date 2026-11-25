import ShellPadCore
import SwiftUI

/// 命令编辑弹窗（新建/编辑）：标题、分组、命令内容、{{var}} 提示
struct CommandEditorSheet: View {
    @ObservedObject var store: LibraryStore
    let file: LibraryFile?
    var initialGroup: String? = nil
    let onDone: () -> Void

    @State private var title = ""
    @State private var content = ""
    @State private var groupSelection = ""
    @State private var newGroupName = ""
    @State private var errorText: String?

    private enum GroupOption {
        static let none = ""
        static let newGroup = "__new__"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbarArea
            Divider()
            editorArea
                .padding(14)
            Divider()
            footerArea
        }
        .background(PadStyle.surface)
        // 独立窗口呈现，内容随窗口拉伸
        .frame(minWidth: 560, minHeight: 380)
        .onAppear {
            if let file {
                title = file.title
                groupSelection = file.group ?? GroupOption.none
                content = (try? store.read(file)) ?? ""
            } else if let initialGroup {
                groupSelection = initialGroup
            }
        }
    }

    private var toolbarArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PadStyle.accent)
                    TextField("命令标题（即文件名）", text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(PadStyle.border.opacity(0.65), lineWidth: 0.75)
                )

                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PadStyle.secondary)
                    Text("分组")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PadStyle.secondary)
                    Picker("分组", selection: $groupSelection) {
                        Text("未分组").tag(GroupOption.none)
                        ForEach(store.commandGroups, id: \.self) { group in
                            Text(group).tag(group)
                        }
                        Divider()
                        Text("新建分组…").tag(GroupOption.newGroup)
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
            }

            if groupSelection == GroupOption.newGroup {
                HStack(spacing: 7) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PadStyle.accent)
                    TextField("输入新分组名称…", text: $newGroupName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(PadStyle.accent.opacity(0.45), lineWidth: 0.75)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(PadStyle.sidebarSurface)
    }

    private var editorArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.forwardslash.chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PadStyle.secondary)
                    Text("Shell 脚本 / 命令模板")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PadStyle.secondary)
                    Spacer()
                    Text("支持 {{var}} 与 {{date}} 插值")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(PadStyle.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(PadStyle.subtleSurface.opacity(0.7))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(PadStyle.border.opacity(0.45))
                        .frame(height: 0.75)
                }

                TextEditor(text: $content)
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .frame(minHeight: 180, maxHeight: .infinity)
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(PadStyle.border.opacity(0.65), lineWidth: 0.75)
            )

            let variables = CommandTemplate.extractVariables(in: content)
            if !variables.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "curlybraces.square.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(PadStyle.accent)
                    Text("检测到参数：")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PadStyle.secondary)
                    ForEach(variables, id: \.self) { variable in
                        Text("{{\(variable)}}")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(PadStyle.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PadStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
            }
        }
    }

    private var footerArea: some View {
        HStack(spacing: 10) {
            if let errorText {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(PadStyle.error)
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(PadStyle.error)
                    .lineLimit(1)
            } else {
                Text("双击侧栏命令填入终端，按住 ⌥ 双击立即执行")
                    .font(.system(size: 11))
                    .foregroundStyle(PadStyle.tertiary)
            }
            Spacer()
            Button("取消", role: .cancel) { EditorWindow.closeActive() }
                .controlSize(.regular)
            Button(file == nil ? "创建" : "保存", action: save)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(trimmedTitle.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(PadStyle.sidebarSurface)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resolvedGroup() -> String? {
        if groupSelection == GroupOption.newGroup {
            let name = LibraryStore.sanitizedTitle(newGroupName)
            return name.isEmpty ? nil : name
        }
        return groupSelection == GroupOption.none ? nil : groupSelection
    }

    private func save() {
        do {
            let group = resolvedGroup()
            if let file {
                var current = file
                if current.title != trimmedTitle {
                    current = try store.rename(current, toTitle: trimmedTitle)
                }
                if current.group != group {
                    current = try store.move(current, toGroup: group)
                }
                try store.write(current, content: content)
            } else {
                _ = try store.createFile(kind: .command, title: trimmedTitle, group: group, content: content)
            }
            onDone()
            EditorWindow.closeActive()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
