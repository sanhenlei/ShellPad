import ShellPadCore
import SwiftUI

/// 终端右侧可调节宽度的笔记预览面板：支持 Markdown 富文本阅读与鼠标任意选词复制
struct NotePreviewPanelView: View {
    @ObservedObject var store: LibraryStore
    let file: LibraryFile
    let onEdit: (LibraryFile) -> Void
    let onClose: () -> Void

    @State private var content: String = ""
    @State private var loadError: String?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: "\(file.url.path)|\(store.contentRevision)") {
            await loadNoteContent()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(.orange)

            Text(file.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(PadStyle.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if let group = file.group {
                Text(group)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(PadStyle.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(PadStyle.subtleSurface, in: Capsule())
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            PadIconButton(icon: "pencil", label: "编辑笔记", size: 22, iconSize: 10.5) {
                onEdit(file)
            }

            PadIconButton(icon: "xmark", label: "关闭笔记预览", size: 22, iconSize: 10) {
                onClose()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(PadStyle.elevatedSurface)
    }

    @ViewBuilder
    private var contentArea: some View {
        if let loadError {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 20))
                    .foregroundStyle(PadStyle.secondary)
                Text("无法读取笔记：\(loadError)")
                    .font(.caption)
                    .foregroundStyle(PadStyle.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            NoteMarkdownPreviewView(
                markdown: content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "*暂无内容*" : content,
                documentID: file.url.path
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loadNoteContent() async {
        let targetURL = file.url
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try String(contentsOf: targetURL, encoding: .utf8))
            } catch {
                return .failure(error)
            }
        }.value

        guard !Task.isCancelled else { return }
        switch result {
        case .success(let text):
            loadError = nil
            content = text
        case .failure(let error):
            loadError = error.localizedDescription
        }
    }
}
