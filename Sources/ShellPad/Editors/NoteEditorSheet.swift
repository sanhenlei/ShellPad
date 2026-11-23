import MarkdownUI
import ShellPadCore
import SwiftUI

/// 笔记编辑弹窗（新建/编辑）：三态 编辑 / 分屏 / 预览
struct NoteEditorSheet: View {
    @ObservedObject var store: LibraryStore
    let file: LibraryFile?
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var content = ""
    @State private var groupSelection = ""
    @State private var newGroupName = ""
    @State private var mode: DisplayMode = .split
    @State private var errorText: String?
    @State private var fullscreen = false
    @State private var windowSize: CGSize = .zero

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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(file == nil ? "新建笔记" : "编辑笔记")
                    .font(.headline)
                Spacer()
                PadIconButton(
                    icon: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    label: fullscreen ? "还原尺寸" : "铺满主窗口",
                    size: 20,
                    iconSize: 10
                ) {
                    withAnimation(.easeInOut(duration: 0.2)) { fullscreen.toggle() }
                }
            }

            HStack(spacing: 10) {
                TextField("标题（即文件名）", text: $title)
                    .textFieldStyle(.roundedBorder)
                Picker("分组", selection: $groupSelection) {
                    Text("未分组").tag(GroupOption.none)
                    ForEach(store.noteGroups, id: \.self) { group in
                        Text(group).tag(group)
                    }
                    Text("新建分组…").tag(GroupOption.newGroup)
                }
                .frame(width: 150)
                Picker("显示", selection: $mode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
            }

            if groupSelection == GroupOption.newGroup {
                TextField("新分组名称", text: $newGroupName)
                    .textFieldStyle(.roundedBorder)
            }

            editorArea

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                Button(file == nil ? "创建" : "保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedTitle.isEmpty)
            }
        }
        .padding(20)
        // 内容固定尺寸：sheet 呈现动画逐帧变宽时不再全量重排全文（曾因此 2FPS 卡死）
        // 铺满按钮切换到父窗口内容区尺寸（仅在其大于默认尺寸时生效）
        .frame(
            width: fullscreen && windowSize.width > 720 ? windowSize.width : 720,
            height: fullscreen && windowSize.height > 480 ? windowSize.height : 480)
        .frame(minWidth: 720, minHeight: 480)
        .background(SheetResizer(onWindowGeometry: { windowSize = $0 }))
        .onAppear {
            if let file {
                title = file.title
                groupSelection = file.group ?? GroupOption.none
                content = (try? store.read(file)) ?? ""
            }
        }
    }

    @ViewBuilder
    private var editorArea: some View {
        switch mode {
        case .edit:
            markdownTextEditor
        case .split:
            HStack(spacing: 8) {
                markdownTextEditor
                Divider()
                ScrollView {
                    markdownPreview(content)
                }
            }
        case .preview:
            ScrollView {
                markdownPreview(content)
            }
        }
    }

    /// 预览：自定义主题（代码块限高/复制按钮）+ 轻量语法高亮
    private func markdownPreview(_ markdown: String) -> some View {
        Markdown(markdown)
            .markdownTheme(.notePreview)
            .markdownCodeSyntaxHighlighter(NoteCodeHighlighter())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
    }

    private var markdownTextEditor: some View {
        TextEditor(text: $content)
            .font(.system(size: 12, design: .monospaced))
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(.quaternary.opacity(0.3))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(.separator.opacity(0.5))
            )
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
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
