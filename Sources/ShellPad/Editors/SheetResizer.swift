import SwiftUI

/// 让 macOS sheet 弹窗可拖拽调整大小（sheet 窗口默认 styleMask 不含 .resizable）
struct SheetResizer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.styleMask.insert(.resizable)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
