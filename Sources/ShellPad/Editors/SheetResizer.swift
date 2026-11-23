import SwiftUI

/// 让 macOS sheet 弹窗支持窗口几何回调 + 插入 .resizable（sheet 默认 styleMask 不含 .resizable，
/// 但实测 sheet 边缘拖拽 resize 手势区域极窄基本不可用，真正调整大小靠"铺满"按钮切换内容尺寸）
struct SheetResizer: NSViewRepresentable {
    /// 父窗口内容区尺寸回调（供"铺满主窗口"使用）
    var onWindowGeometry: ((CGSize) -> Void)? = nil

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(onWindowGeometry: onWindowGeometry)
        DispatchQueue.main.async {
            view.window?.styleMask.insert(.resizable)
        }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onWindowGeometry = onWindowGeometry
    }

    final class ProbeView: NSView {
        var onWindowGeometry: ((CGSize) -> Void)?
        private var lastReported: CGSize = .zero

        init(onWindowGeometry: ((CGSize) -> Void)?) {
            self.onWindowGeometry = onWindowGeometry
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("unsupported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { report() }
        }

        override func layout() {
            super.layout()
            report()
        }

        private func report() {
            guard let onWindowGeometry, let window else { return }
            // sheet 的 window 是弹窗自身，铺满尺寸应取父主窗口的内容区
            let host = window.sheetParent ?? window
            let size = host.contentRect(forFrameRect: host.frame).size
            guard size != lastReported else { return }
            lastReported = size
            // 异步派发，避免在视图更新期同步改 SwiftUI 状态
            DispatchQueue.main.async { onWindowGeometry(size) }
        }
    }
}
