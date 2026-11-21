import AppKit
import ShellPadCore
import SwiftUI

/// 双击文件打开的快速文本编辑器（小文件）
struct QuickEditorSheet: View {
    let entry: FileEntry

    @Environment(\.dismiss) private var dismiss
    @State private var content = ""
    @State private var originalContent = ""
    @State private var isTextFile = true
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "pencil.and.list.clipboard")
                    .foregroundStyle(PadStyle.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(entry.path)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("在 Finder 显示") {
                    NSWorkspace.shared.selectFile(entry.path, inFileViewerRootedAtPath: URL(fileURLWithPath: entry.path).deletingLastPathComponent().path)
                }
                .controlSize(.small)
                Button("默认应用打开") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
                }
                .controlSize(.small)
            }
            .padding(12)
            .overlay(alignment: .bottom) { Divider() }

            if isTextFile {
                TextEditor(text: $content)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.badge.ellipsis")
                        .font(.system(size: 30))
                        .foregroundStyle(PadStyle.secondary)
                    Text("二进制文件或超过 2MB，请用默认应用打开")
                        .font(.callout)
                        .foregroundStyle(PadStyle.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack {
                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isTextFile || content == originalContent)
            }
            .padding(12)
        }
        .frame(width: 640, height: 480)
        .onAppear(perform: load)
    }

    private func load() {
        guard LocalFileBackend.shared.isTextFile(atPath: entry.path) else {
            isTextFile = false
            return
        }
        do {
            let text = try String(contentsOf: URL(fileURLWithPath: entry.path), encoding: .utf8)
            content = text
            originalContent = text
        } catch {
            isTextFile = false
            errorText = error.localizedDescription
        }
    }

    private func save() {
        do {
            try Data(content.utf8).write(to: URL(fileURLWithPath: entry.path), options: .atomic)
            originalContent = content
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
