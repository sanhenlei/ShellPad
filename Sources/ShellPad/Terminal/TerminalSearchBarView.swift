import AppKit
import SwiftUI

/// 终端右上角悬浮查找栏：支持实时查找、大小写切换、上下导航、匹配计数与 Esc 关闭
struct TerminalSearchBarView: View {
    @ObservedObject var controller: TerminalController

    private var hasMatches: Bool { !controller.searchMatches.isEmpty }
    private var noMatch: Bool { !controller.searchQuery.isEmpty && controller.searchMatches.isEmpty }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(PadStyle.secondary)

            TerminalSearchTextField(
                text: Binding(
                    get: { controller.searchQuery },
                    set: { controller.updateSearchQuery($0) }
                ),
                focusTrigger: controller.searchFocusTrigger,
                onFindNext: { controller.findNextMatch() },
                onFindPrevious: { controller.findPreviousMatch() },
                onClose: { controller.closeSearch() }
            )
            .frame(width: 170, height: 20)

            if !controller.searchStatusText.isEmpty {
                Text(controller.searchStatusText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(noMatch ? PadStyle.error : PadStyle.secondary)
                    .padding(.horizontal, 4)
            }

            Divider()
                .frame(height: 14)

            Button {
                controller.toggleSearchCaseSensitive()
            } label: {
                Text("Aa")
                    .font(.system(size: 11, weight: controller.searchCaseSensitive ? .semibold : .medium, design: .rounded))
                    .foregroundStyle(controller.searchCaseSensitive ? PadStyle.accent : PadStyle.secondary)
                    .frame(width: 24, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(controller.searchCaseSensitive ? PadStyle.accent.opacity(0.14) : PadStyle.subtleSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(
                                controller.searchCaseSensitive ? PadStyle.accent.opacity(0.45) : PadStyle.border.opacity(0.45),
                                lineWidth: 0.75
                            )
                    )
            }
            .buttonStyle(.plain)
            .help("区分大小写")

            PadIconButton(
                icon: "chevron.up",
                label: "查找上一个 (⇧⌘G / ⇧↩)",
                size: 22,
                iconSize: 10
            ) {
                controller.findPreviousMatch()
            }
            .disabled(!hasMatches)
            .opacity(hasMatches ? 1.0 : 0.45)

            PadIconButton(
                icon: "chevron.down",
                label: "查找下一个 (⌘G / ↩)",
                size: 22,
                iconSize: 10
            ) {
                controller.findNextMatch()
            }
            .disabled(!hasMatches)
            .opacity(hasMatches ? 1.0 : 0.45)

            PadIconButton(
                icon: "xmark",
                label: "关闭查找 (Esc)",
                size: 22,
                iconSize: 9.5
            ) {
                controller.closeSearch()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PadStyle.elevatedSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PadStyle.border.opacity(0.6), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 3)
    }
}

/// 包装 NSTextField 以精确处理 ⌘F 自动聚焦选中、Enter/Shift+Enter 查找下一个/上一个、Esc 关闭
private struct TerminalSearchTextField: NSViewRepresentable {
    @Binding var text: String
    let focusTrigger: Int
    let onFindNext: () -> Void
    let onFindPrevious: () -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 12)
        field.placeholderString = "在终端中查找…"
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.stringValue = text
        context.coordinator.lastFocusTrigger = focusTrigger
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            field.selectText(nil)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView, let window = nsView.window else { return }
                window.makeFirstResponder(nsView)
                nsView.selectText(nil)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TerminalSearchTextField
        var lastFocusTrigger: Int = -1

        init(_ parent: TerminalSearchTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onClose()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    parent.onFindPrevious()
                } else {
                    parent.onFindNext()
                }
                return true
            }
            return false
        }
    }
}
