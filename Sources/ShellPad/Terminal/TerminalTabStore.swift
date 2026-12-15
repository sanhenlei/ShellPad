import Combine
import ShellPadCore
import SwiftTerm
import SwiftUI

/// 终端分屏方向（在当前页签内拆分出上/下/左/右子窗格）
public enum TerminalSplitDirection: String, CaseIterable, Identifiable, Sendable {
    case top = "上方"
    case bottom = "下方"
    case left = "左侧"
    case right = "右侧"

    public var id: String { rawValue }

    public var isHorizontal: Bool {
        self == .left || self == .right
    }

    public var placesSecondaryFirst: Bool {
        self == .top || self == .left
    }

    public var iconName: String {
        switch self {
        case .top: return "rectangle.tophalf.inset.filled"
        case .bottom: return "rectangle.bottomhalf.inset.filled"
        case .left: return "rectangle.leadinghalf.inset.filled"
        case .right: return "rectangle.trailinghalf.inset.filled"
        }
    }
}

/// 一个终端标签页：支持单窗格或拆分为两个独立 shell 会话窗格。
/// 切换标签时终端 NSView 离开视图层级，但被 controller 强持有，
/// shell 进程与输出解析持续运行，切回时视图原样复用。
@MainActor
final class TerminalTab: Identifiable, ObservableObject {
    let id = UUID()
    @Published private(set) var primaryController: TerminalController
    @Published private(set) var secondaryController: TerminalController?
    @Published private(set) var splitDirection: TerminalSplitDirection?
    /// 当前激活的子窗格是否为主窗格（false 表示激活的是拆分子窗格）
    @Published var isPrimaryFocused: Bool = true

    private var primaryCancellable: AnyCancellable?
    private var secondaryCancellable: AnyCancellable?

    /// 当前标签页内处于焦点的终端控制器（命令注入、cd、重开 shell 均作用于此控制器）
    var controller: TerminalController {
        if !isPrimaryFocused, let secondary = secondaryController {
            return secondary
        }
        return primaryController
    }

    /// 是否处于分屏状态
    var isSplit: Bool {
        secondaryController != nil && splitDirection != nil
    }

    init(initialWorkingDirectory: String? = nil, remoteHost: TunnelHostProfile? = nil) {
        self.primaryController = TerminalController(
            initialWorkingDirectory: initialWorkingDirectory,
            remoteHost: remoteHost
        )
        bindPrimary()
    }

    private func bindPrimary() {
        primaryController.onActivated = { [weak self] in
            guard let self, !self.isPrimaryFocused else { return }
            self.isPrimaryFocused = true
        }
        primaryCancellable = primaryController.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private func bindSecondary(_ secondary: TerminalController) {
        secondary.onActivated = { [weak self] in
            guard let self, self.isPrimaryFocused else { return }
            self.isPrimaryFocused = false
        }
        secondaryCancellable = secondary.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// 在当前页签内按指定方向拆分出一个新的终端窗格（默认继承当前焦点会话的工作目录）
    @discardableResult
    func split(direction: TerminalSplitDirection, workingDirectory: String? = nil) -> TerminalController {
        let inheritedDir = workingDirectory ?? controller.resolvedWorkingDirectory
        if let existing = secondaryController {
            // 已存在分屏时：若切换方向则直接调整方向并聚焦副窗格
            splitDirection = direction
            isPrimaryFocused = false
            return existing
        }
        let secondary = TerminalController(
            initialWorkingDirectory: inheritedDir,
            remoteHost: controller.remoteHost
        )
        secondaryController = secondary
        splitDirection = direction
        isPrimaryFocused = false
        bindSecondary(secondary)
        return secondary
    }

    /// 关闭其中一个分屏窗格（保留另一个作为主窗格）
    func closeSplitPane(isPrimary: Bool) {
        guard let secondary = secondaryController else { return }
        if isPrimary {
            primaryController.shutdownSession()
            primaryCancellable = nil
            secondaryCancellable = nil
            primaryController = secondary
            secondaryController = nil
            splitDirection = nil
            isPrimaryFocused = true
            bindPrimary()
        } else {
            closeSecondaryPane()
        }
    }

    /// 关闭拆分子窗格
    func closeSecondaryPane() {
        secondaryController?.shutdownSession()
        secondaryCancellable = nil
        secondaryController = nil
        splitDirection = nil
        isPrimaryFocused = true
    }

    /// 关闭整个标签页所持有的全部 shell 会话
    func shutdownAllSessions() {
        primaryController.shutdownSession()
        secondaryController?.shutdownSession()
        primaryCancellable = nil
        secondaryCancellable = nil
        secondaryController = nil
        splitDirection = nil
    }
}

/// 终端标签页集合：管理多终端生命周期、复制会话、分屏与激活状态
@MainActor
final class TerminalTabStore: ObservableObject {
    /// 全局唯一实例：AppDelegate 的 shellpad:// URL 事件要在 App 结构体之外路由到同一份页签存储
    static let shared = TerminalTabStore()
    @Published private(set) var tabs: [TerminalTab] = []
    @Published var activeTabID: UUID?
    /// 当只剩最后一个标签且用户触发 ⌘W 时置为 true，由主窗口弹出退出确认提示
    @Published var showQuitConfirmation: Bool = false

    /// 至少保留一个标签页
    var activeTab: TerminalTab? {
        get { tabs.first { $0.id == activeTabID } ?? tabs.first }
        set { activeTabID = newValue?.id }
    }

    init() {
        newTab()
    }

    /// 新建本机终端标签（shell 立即启动，可提前建好备用）
    @discardableResult
    func newTab(initialWorkingDirectory: String? = nil) -> TerminalTab {
        let tab = TerminalTab(initialWorkingDirectory: initialWorkingDirectory)
        tabs.append(tab)
        activeTab = tab
        return tab
    }

    /// 新建远程 SSH 服务器终端标签并激活
    @discardableResult
    func newRemoteTab(host: TunnelHostProfile) -> TerminalTab {
        let tab = TerminalTab(remoteHost: host)
        tabs.append(tab)
        activeTab = tab
        return tab
    }

    /// 处理外部传入的一个或多个目标目录（如 `open -a ShellPad "$@"` 或 `shellpad://`）：
    /// - `hasExistingWindow == true`（已有打开的窗口）：一律为每个目录新建标签页；
    /// - `hasExistingWindow == false`（冷启动尚无窗口）：若当前仅有冷启动自动创建的唯一未启动默认本地页签，
    ///   首个目录直接复用该页签（避免冷启动多出一个家目录空页签），其余目录依次新建标签页。
    func openExternalDirectories(_ directories: [String], hasExistingWindow: Bool) {
        guard !directories.isEmpty else { return }
        var remaining = directories[...]
        if !hasExistingWindow,
           tabs.count == 1,
           let firstTab = tabs.first,
           !firstTab.isSplit,
           !firstTab.primaryController.isRemote,
           firstTab.primaryController.terminalView == nil,
           let firstDir = remaining.popFirst() {
            firstTab.primaryController.initialWorkingDirectory = firstDir
            firstTab.primaryController.currentDirectory = firstDir
            activeTab = firstTab
        }
        for dir in remaining {
            newTab(initialWorkingDirectory: dir)
        }
    }

    /// 复制会话：紧挨源标签右侧新建一个继承相同工作目录（或远程主机）的会话页签并激活
    @discardableResult
    func duplicate(_ sourceTab: TerminalTab) -> TerminalTab {
        let duplicated: TerminalTab
        if let remoteHost = sourceTab.controller.remoteHost {
            duplicated = TerminalTab(remoteHost: remoteHost)
        } else {
            let dir = sourceTab.controller.resolvedWorkingDirectory
            duplicated = TerminalTab(initialWorkingDirectory: dir)
        }
        if let index = tabs.firstIndex(where: { $0.id == sourceTab.id }) {
            tabs.insert(duplicated, at: index + 1)
        } else {
            tabs.append(duplicated)
        }
        activeTab = duplicated
        return duplicated
    }

    /// 在指定标签内拆分窗口（上/下/左/右）
    func split(_ tab: TerminalTab, direction: TerminalSplitDirection) {
        activeTab = tab
        tab.split(direction: direction)
        objectWillChange.send()
    }

    func select(_ id: UUID) {
        activeTabID = id
    }

    /// 关闭指定标签：终止 shell、释放视图，并激活相邻标签（若关闭最后一个则自动新建空标签）
    func close(_ tab: TerminalTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.shutdownAllSessions()
        tabs.remove(at: index)
        if tabs.isEmpty {
            newTab()
        } else if activeTabID == tab.id || activeTab == nil {
            activeTab = tabs[min(index, tabs.count - 1)]
        }
    }

    /// 关闭除指定标签以外的所有其他标签
    func closeOthers(keeping target: TerminalTab) {
        for tab in tabs where tab.id != target.id {
            tab.shutdownAllSessions()
        }
        tabs.removeAll { $0.id != target.id }
        activeTab = target
    }

    /// ⌘W 行为：
    /// - 若当前标签处于分屏状态且焦点在拆分子窗格，优先关闭该分屏子窗格；
    /// - 若有多个标签页，关闭当前激活标签页；
    /// - 若只剩最后一个单窗格标签页，弹出是否退出程序的确认提示。
    func handleCloseCommand() {
        guard let current = activeTab else { return }
        if current.isSplit && !current.isPrimaryFocused {
            current.closeSecondaryPane()
            objectWillChange.send()
            return
        }
        if tabs.count > 1 {
            close(current)
        } else {
            showQuitConfirmation = true
        }
    }
}
