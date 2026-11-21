import ShellPadCore
import SwiftTerm
import SwiftUI

/// 一个终端标签页：持有独立的 TerminalController（独立 shell 会话）。
/// 切换标签时终端 NSView 离开视图层级，但被 controller 强持有，
/// shell 进程与输出解析持续运行，切回时视图原样复用。
@MainActor
final class TerminalTab: Identifiable, ObservableObject {
    let id = UUID()
    let controller = TerminalController()

    init() {}
}

/// 终端标签页集合：管理多终端生命周期与激活状态
@MainActor
final class TerminalTabStore: ObservableObject {
    @Published private(set) var tabs: [TerminalTab] = []
    @Published var activeTabID: UUID?

    /// 至少保留一个标签页
    var activeTab: TerminalTab? {
        get { tabs.first { $0.id == activeTabID } ?? tabs.first }
        set { activeTabID = newValue?.id }
    }

    init() {
        newTab()
    }

    /// 新建终端标签（shell 立即启动，可提前建好备用）
    @discardableResult
    func newTab() -> TerminalTab {
        let tab = TerminalTab()
        tabs.append(tab)
        activeTab = tab
        return tab
    }

    func select(_ id: UUID) {
        activeTabID = id
    }

    /// 关闭标签：终止 shell、释放视图，并激活相邻标签
    func close(_ tab: TerminalTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.controller.shutdownSession()
        tabs.remove(at: index)
        if tabs.isEmpty {
            newTab()
        } else if activeTabID == tab.id || activeTab == nil {
            activeTab = tabs[min(index, tabs.count - 1)]
        }
    }
}
