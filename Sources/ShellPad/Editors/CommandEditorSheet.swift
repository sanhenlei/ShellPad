import ShellPadCore
import SwiftUI

/// 命令编辑弹窗（新建/编辑）：标题、分组、命令内容、{{var}} 提示
struct CommandEditorSheet: View {
    @ObservedObject var store: LibraryStore
    let file: LibraryFile?
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var content = ""
    @State private var groupSelection = ""
    @State private var newGroupName = ""
    @State private var errorText: String?
    @State private var fullscreen = false
    @State private var windowSize: CGSize = .zero

    private enum GroupOption {
        static let none = ""
        static let newGroup = "__new__"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(file == nil ? "新建命令" : "编辑命令")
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
                    ForEach(store.commandGroups, id: \.self) { group in
                        Text(group).tag(group)
                    }
                    Text("新建分组…").tag(GroupOption.newGroup)
                }
                .frame(width: 170)
            }

            if groupSelection == GroupOption.newGroup {
                TextField("新分组名称", text: $newGroupName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("命令")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $content)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 160)
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.quaternary.opacity(0.3))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(.separator.opacity(0.5))
                    )
                let variables = CommandTemplate.extractVariables(in: content)
                if !variables.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "curlybraces.square")
                            .font(.system(size: 10))
                        Text("变量：" + variables.map { "{{\($0)}}" }.joined(separator: " "))
                            .font(.system(size: 10, design: .monospaced))
                    }
                    .foregroundStyle(.secondary)
                }
            }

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
        // 内容固定尺寸：同 NoteEditorSheet，避免呈现动画逐帧全量重排；铺满按钮切换到父窗口内容区尺寸
        .frame(
            width: fullscreen && windowSize.width > 520 ? windowSize.width : 520,
            height: fullscreen && windowSize.height > 360 ? windowSize.height : 360)
        .frame(minWidth: 520, minHeight: 360)
        .background(SheetResizer(onWindowGeometry: { windowSize = $0 }))

        .onAppear {
            if let file {
                title = file.title
                groupSelection = file.group ?? GroupOption.none
                content = (try? store.read(file)) ?? ""
            }
        }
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
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
