import Foundation

/// 应用设置：UserDefaults 持久化（自用直发版，无沙盒书签需求）
@MainActor
public final class ShellPadSettings: ObservableObject {
    public static let shared = ShellPadSettings()

    private enum Keys {
        static let libraryWorkdirPath = "shellpad.library.workdirPath"
        static let filePanelPosition = "shellpad.filesPanelPosition"
        static let terminalFontSize = "shellpad.terminal.fontSize"
        static let terminalFontFamily = "shellpad.terminal.fontFamily"
        static let terminalTheme = "shellpad.terminal.theme"
        static let terminalScrollback = "shellpad.terminal.scrollback"
        static let filePanelLastPath = "shellpad.filePanel.lastPath"
        static let filePanelVisible = "shellpad.filePanel.visible"
        static let filePanelBookmarks = "shellpad.filePanel.bookmarks"
        static let filePanelRemoteBookmarks = "shellpad.filePanel.remoteBookmarks"
        static let favoriteDirectoryPaths = "shellpad.favoriteDirectories.paths"
        static let favoriteDirectoriesCollapsed = "shellpad.favoriteDirectories.collapsed"
        static let sidebarWidth = "shellpad.sidebar.width"
        static let notePreviewWidth = "shellpad.notePreview.width"
        static let autoCheckUpdates = "shellpad.update.autoCheck"
        static let updateLastCheckTimestamp = "shellpad.update.lastCheckTimestamp"
        static let sshAntiIdleEnabled = "shellpad.ssh.antiIdleEnabled"
        static let sshAntiIdleIntervalSeconds = "shellpad.ssh.antiIdleIntervalSeconds"
        static let aiProviderMode = "shellpad.ai.providerMode"
        static let aiAPIBaseURL = "shellpad.ai.apiBaseURL"
        static let aiModelName = "shellpad.ai.modelName"
        static let aiCLICommand = "shellpad.ai.cliCommand"
    }

    private let defaults: UserDefaults

    /// 资料库工作目录（与 ApexTerm 资料库工作台同格式，可共用同一目录）
    @Published public var libraryWorkdirPath: String {
        didSet { defaults.set(libraryWorkdirPath, forKey: Keys.libraryWorkdirPath) }
    }

    /// 文件面板停靠位置：top / bottom / left / right
    @Published public var filePanelPosition: String {
        didSet { defaults.set(filePanelPosition, forKey: Keys.filePanelPosition) }
    }

    /// 终端等宽字体族（空 = 系统等宽 SF Mono）
    @Published public var terminalFontFamily: String {
        didSet { defaults.set(terminalFontFamily, forKey: Keys.terminalFontFamily) }
    }

    /// 终端字号
    @Published public var terminalFontSize: Double {
        didSet { defaults.set(terminalFontSize, forKey: Keys.terminalFontSize) }
    }

    /// 终端配色主题名
    @Published public var terminalTheme: String {
        didSet { defaults.set(terminalTheme, forKey: Keys.terminalTheme) }
    }

    /// 终端回滚最大行数（重开 Shell 后生效）
    @Published public var terminalScrollback: Int {
        didSet {
            let clamped = min(max(terminalScrollback, Self.scrollbackRange.lowerBound), Self.scrollbackRange.upperBound)
            if clamped != terminalScrollback { terminalScrollback = clamped }
            defaults.set(terminalScrollback, forKey: Keys.terminalScrollback)
        }
    }

    /// 回滚行数可调范围
    public static let scrollbackRange: ClosedRange<Int> = 100...10000

    /// 文件面板记住的上次浏览路径
    @Published public var filePanelLastPath: String {
        didSet { defaults.set(filePanelLastPath, forKey: Keys.filePanelLastPath) }
    }

    /// 文件面板是否显示
    @Published public var filePanelVisible: Bool {
        didSet { defaults.set(filePanelVisible, forKey: Keys.filePanelVisible) }
    }

    /// 文件面板书签路径列表（本地）
    @Published public var filePanelBookmarks: [String] {
        didSet {
            if let data = try? JSONEncoder().encode(filePanelBookmarks) {
                defaults.set(data, forKey: Keys.filePanelBookmarks)
            }
        }
    }

    /// 文件面板远程书签（按 host UUID 字符串隔离存储）
    @Published public var filePanelRemoteBookmarks: [String: [String]] {
        didSet {
            if let data = try? JSONEncoder().encode(filePanelRemoteBookmarks) {
                defaults.set(data, forKey: Keys.filePanelRemoteBookmarks)
            }
        }
    }

    /// 常用目录（路径页签）一级目录路径列表（有序，本机独立存储）
    @Published public var favoriteDirectoryPaths: [String] {
        didSet {
            if let data = try? JSONEncoder().encode(favoriteDirectoryPaths) {
                defaults.set(data, forKey: Keys.favoriteDirectoryPaths)
            }
        }
    }

    /// 常用目录中处于折叠状态的一级目录路径
    @Published public var favoriteDirectoriesCollapsed: [String] {
        didSet {
            if let data = try? JSONEncoder().encode(favoriteDirectoriesCollapsed) {
                defaults.set(data, forKey: Keys.favoriteDirectoriesCollapsed)
            }
        }
    }

    /// 资料库侧栏固定宽度（打开/关闭文件面板不影响它，右侧工作区自动伸缩）
    @Published public var sidebarWidth: Double {
        didSet {
            let clamped = min(max(sidebarWidth, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
            if clamped != sidebarWidth { sidebarWidth = clamped }
            defaults.set(sidebarWidth, forKey: Keys.sidebarWidth)
        }
    }

    /// 侧栏宽度可调范围
    public static let sidebarWidthRange: ClosedRange<Double> = 200...520

    /// 右侧笔记预览面板宽度
    @Published public var notePreviewWidth: Double {
        didSet {
            let clamped = min(max(notePreviewWidth, Self.notePreviewWidthRange.lowerBound), Self.notePreviewWidthRange.upperBound)
            if clamped != notePreviewWidth { notePreviewWidth = clamped }
            defaults.set(notePreviewWidth, forKey: Keys.notePreviewWidth)
        }
    }

    /// 右侧笔记预览面板宽度可调范围
    public static let notePreviewWidthRange: ClosedRange<Double> = 260...800

    /// 启动时自动检查更新
    @Published public var autoCheckUpdates: Bool {
        didSet { defaults.set(autoCheckUpdates, forKey: Keys.autoCheckUpdates) }
    }

    /// 上次检查更新时间戳（秒）
    @Published public var updateLastCheckTimestamp: Double {
        didSet { defaults.set(updateLastCheckTimestamp, forKey: Keys.updateLastCheckTimestamp) }
    }

    /// 远程 SSH 防空闲断开（定期发送空字节 NUL，避免远端 Shell TMOUT 断连）
    @Published public var sshAntiIdleEnabled: Bool {
        didSet { defaults.set(sshAntiIdleEnabled, forKey: Keys.sshAntiIdleEnabled) }
    }

    /// 远程 SSH 防空闲发送间隔（秒）
    @Published public var sshAntiIdleIntervalSeconds: Int {
        didSet {
            let clamped = min(max(sshAntiIdleIntervalSeconds, Self.sshAntiIdleRange.lowerBound), Self.sshAntiIdleRange.upperBound)
            if clamped != sshAntiIdleIntervalSeconds { sshAntiIdleIntervalSeconds = clamped }
            defaults.set(sshAntiIdleIntervalSeconds, forKey: Keys.sshAntiIdleIntervalSeconds)
        }
    }

    public static let sshAntiIdleRange: ClosedRange<Int> = 15...300

    /// AI 提交信息生成模式：openai（OpenAI 兼容 HTTP 接口）/ cli（自定义本地 CLI 命令）
    @Published public var aiProviderMode: String {
        didSet { defaults.set(aiProviderMode, forKey: Keys.aiProviderMode) }
    }

    /// OpenAI 兼容接口 Base URL（如 https://api-inference.modelscope.cn/v1）
    @Published public var aiAPIBaseURL: String {
        didSet { defaults.set(aiAPIBaseURL, forKey: Keys.aiAPIBaseURL) }
    }

    /// OpenAI 兼容接口模型名
    @Published public var aiModelName: String {
        didSet { defaults.set(aiModelName, forKey: Keys.aiModelName) }
    }

    /// 自定义本地 CLI 命令（diff 通过 stdin 传入，stdout 作为提交信息）
    @Published public var aiCLICommand: String {
        didSet { defaults.set(aiCLICommand, forKey: Keys.aiCLICommand) }
    }

    /// 默认工作目录：与 ApexTerm 资料库工作台一致（~/Documents/AetherTerm）
    public static var defaultLibraryWorkdirPath: String {
        NSString(string: NSHomeDirectory())
            .appendingPathComponent("Documents/AetherTerm")
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        libraryWorkdirPath = defaults.string(forKey: Keys.libraryWorkdirPath) ?? ""
        filePanelPosition = defaults.string(forKey: Keys.filePanelPosition) ?? "bottom"
        terminalFontFamily = defaults.string(forKey: Keys.terminalFontFamily) ?? ""
        let storedSize = defaults.double(forKey: Keys.terminalFontSize)
        terminalFontSize = storedSize > 0 ? storedSize : AppInfo.defaultTerminalFontSize
        terminalTheme = defaults.string(forKey: Keys.terminalTheme) ?? "default"
        let storedScrollback = defaults.integer(forKey: Keys.terminalScrollback)
        terminalScrollback = Self.scrollbackRange.contains(storedScrollback) ? storedScrollback : 2000
        filePanelLastPath = defaults.string(forKey: Keys.filePanelLastPath) ?? ""
        filePanelVisible = defaults.bool(forKey: Keys.filePanelVisible)
        if let data = defaults.data(forKey: Keys.filePanelBookmarks),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            filePanelBookmarks = list
        } else {
            filePanelBookmarks = []
        }
        if let data = defaults.data(forKey: Keys.filePanelRemoteBookmarks),
           let map = try? JSONDecoder().decode([String: [String]].self, from: data) {
            filePanelRemoteBookmarks = map
        } else {
            filePanelRemoteBookmarks = [:]
        }
        if let data = defaults.data(forKey: Keys.favoriteDirectoryPaths),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            favoriteDirectoryPaths = list
        } else {
            favoriteDirectoryPaths = []
        }
        if let data = defaults.data(forKey: Keys.favoriteDirectoriesCollapsed),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            favoriteDirectoriesCollapsed = list
        } else {
            favoriteDirectoriesCollapsed = []
        }
        let storedSidebarWidth = defaults.double(forKey: Keys.sidebarWidth)
        sidebarWidth = Self.sidebarWidthRange.contains(storedSidebarWidth) ? storedSidebarWidth : 252
        let storedNotePreviewWidth = defaults.double(forKey: Keys.notePreviewWidth)
        notePreviewWidth = Self.notePreviewWidthRange.contains(storedNotePreviewWidth) ? storedNotePreviewWidth : 400
        autoCheckUpdates = defaults.object(forKey: Keys.autoCheckUpdates) == nil ? true : defaults.bool(forKey: Keys.autoCheckUpdates)
        updateLastCheckTimestamp = defaults.double(forKey: Keys.updateLastCheckTimestamp)
        sshAntiIdleEnabled = defaults.object(forKey: Keys.sshAntiIdleEnabled) == nil ? true : defaults.bool(forKey: Keys.sshAntiIdleEnabled)
        let storedAntiIdleInterval = defaults.integer(forKey: Keys.sshAntiIdleIntervalSeconds)
        sshAntiIdleIntervalSeconds = Self.sshAntiIdleRange.contains(storedAntiIdleInterval) ? storedAntiIdleInterval : 45
        aiProviderMode = defaults.string(forKey: Keys.aiProviderMode) ?? "openai"
        aiAPIBaseURL = defaults.string(forKey: Keys.aiAPIBaseURL) ?? ""
        aiModelName = defaults.string(forKey: Keys.aiModelName) ?? ""
        aiCLICommand = defaults.string(forKey: Keys.aiCLICommand) ?? ""
    }
}
