import MarkdownUI
import ShellPadCore
import SwiftUI

/// 笔记编辑弹窗（新建/编辑）：三态 编辑 / 分屏 / 预览
struct NoteEditorSheet: View {
    @ObservedObject var store: LibraryStore
    let file: LibraryFile?
    var initialGroup: String? = nil
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var content = ""
    @State private var groupSelection = ""
    @State private var newGroupName = ""
    @State private var mode: DisplayMode = .split
    @State private var errorText: String?

    enum DisplayMode: String, CaseIterable, Identifiable {
        case edit = "编辑"
        case split = "分屏"
        case preview = "预览"
        var id: String { rawValue }
    }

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
        // 独立窗口呈现，内容随窗口拉伸（最小尺寸约束窗口 sizeToContent）
        .frame(minWidth: 780, minHeight: 520)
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

    // MARK: - 顶部工具栏

    private var toolbarArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                // 标题输入区（带图标与胶囊边框）
                HStack(spacing: 7) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange.opacity(0.85))
                    TextField("笔记标题（即文件名）", text: $title)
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

                // 分组选择器
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PadStyle.secondary)
                    Text("分组")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PadStyle.secondary)
                    Picker("分组", selection: $groupSelection) {
                        Text("未分组").tag(GroupOption.none)
                        ForEach(store.noteGroups, id: \.self) { group in
                            Text(group).tag(group)
                        }
                        Divider()
                        Text("新建分组…").tag(GroupOption.newGroup)
                    }
                    .labelsHidden()
                    .frame(width: 125)
                }

                // 视图模式切换
                Picker("显示", selection: $mode) {
                    ForEach(DisplayMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 156)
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

    // MARK: - 主体编辑与预览区

    @ViewBuilder
    private var editorArea: some View {
        switch mode {
        case .edit:
            editorPane(showHeader: false)
        case .split:
            HStack(spacing: 12) {
                editorPane(showHeader: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                previewPane(showHeader: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .preview:
            previewPane(showHeader: false)
        }
    }

    private func paneHeader(icon: String, title: String, trailing: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(PadStyle.secondary)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PadStyle.secondary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(PadStyle.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(PadStyle.subtleSurface.opacity(0.7))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(PadStyle.border.opacity(0.45))
                .frame(height: 0.75)
        }
    }

    private func editorPane(showHeader: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showHeader {
                paneHeader(icon: "square.and.pencil", title: "Markdown 源码", trailing: "\(content.count) 字符")
            }
            TextEditor(text: $content)
                .font(.system(size: 12.5, design: .monospaced))
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    }

    private func previewPane(showHeader: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showHeader {
                paneHeader(icon: "eye", title: "实时预览")
            }
            ScrollView {
                Markdown(content.isEmpty ? "*暂无内容*" : content)
                    .markdownTheme(.notePreview)
                    .markdownCodeSyntaxHighlighter(NoteCodeHighlighter())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PadStyle.border.opacity(0.65), lineWidth: 0.75)
        )
    }

    // MARK: - 底部操作栏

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
                Text("支持 GitHub 风格 Markdown 与代码块语法高亮")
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
                _ = try store.createFile(kind: .note, title: trimmedTitle, group: group, content: content.isEmpty ? "# 新笔记\n" : content)
            }
            onDone()
            EditorWindow.closeActive()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
