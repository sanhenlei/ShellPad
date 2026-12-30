import AppKit
import ShellPadCore
import SwiftUI

/// 双击文件打开的快速文本编辑器（支持本地与远程 SFTP ≤ 2MB 小文件）
struct QuickEditorSheet: View {
    let entry: FileEntry
    var remoteBackend: RemoteSFTPBackend? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var content = ""
    @State private var originalContent = ""
    @State private var isTextFile = true
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var errorText: String?

    private var isRemote: Bool { remoteBackend != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: isRemote ? "network" : "pencil.and.list.clipboard")
                    .foregroundStyle(PadStyle.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(isRemote ? "\(remoteBackend?.host.name ?? "") · \(entry.path)" : entry.path)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if !isRemote {
                    Button("在 Finder 显示") {
                        NSWorkspace.shared.selectFile(entry.path, inFileViewerRootedAtPath: URL(fileURLWithPath: entry.path).deletingLastPathComponent().path)
                    }
                    .controlSize(.small)
                    Button("默认应用打开") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
            .overlay(alignment: .bottom) { Divider() }

            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在从远程服务器读取文件…")
                        .font(.callout)
                        .foregroundStyle(PadStyle.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isTextFile {
                TextEditor(text: $content)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.badge.ellipsis")
                        .font(.system(size: 30))
                        .foregroundStyle(PadStyle.secondary)
                    Text(isRemote ? "二进制文件、超过 2MB 或读取失败，请下载后本地打开" : "二进制文件或超过 2MB，请用默认应用打开")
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
                        .lineLimit(2)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .disabled(isSaving)
                Button(isSaving ? "保存中…" : "保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isLoading || isSaving || !isTextFile || content == originalContent)
            }
            .padding(12)
        }
        .frame(width: 640, height: 480)
        .onAppear(perform: load)
    }

    private func load() {
        if let remoteBackend {
            isLoading = true
            errorText = nil
            Task {
                do {
                    let text = try await remoteBackend.readTextFile(atPath: entry.path)
                    content = text
                    originalContent = text
                    isTextFile = true
                } catch {
                    isTextFile = false
                    errorText = error.localizedDescription
                }
                isLoading = false
            }
            return
        }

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
        if let remoteBackend {
            isSaving = true
            errorText = nil
            let textToSave = content
            Task {
                do {
                    try await remoteBackend.writeTextFile(textToSave, toPath: entry.path)
                    originalContent = textToSave
                    dismiss()
                } catch {
                    errorText = error.localizedDescription
                }
                isSaving = false
            }
            return
        }

        do {
            try Data(content.utf8).write(to: URL(fileURLWithPath: entry.path), options: .atomic)
            originalContent = content
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
