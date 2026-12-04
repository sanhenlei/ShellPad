import AppKit
import Foundation
import ShellPadCore

/// 应用自动更新管理器（从 GitHub 开源仓库 sanhenlei/ShellPad 检查与下载更新）
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    private static let feedURL = URL(string: "https://raw.githubusercontent.com/sanhenlei/ShellPad/main/version.json")!

    enum UpdateState: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateFeedManifest)
        case downloading(progress: Double)
        case installing
        case error(String)
    }

    @Published private(set) var state: UpdateState = .idle
    @Published var isSheetPresented = false

    private let settings = ShellPadSettings.shared
    private var hasPerformedLaunchCheck = false

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }

    var currentBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
    }

    var lastCheckedDate: Date? {
        settings.updateLastCheckTimestamp > 0
            ? Date(timeIntervalSince1970: settings.updateLastCheckTimestamp)
            : nil
    }

    // MARK: - 检查更新

    /// 启动时静默检查（仅在开启自动检查且距上次检查超过 4 小时时触发，发现新版本才弹窗）
    func checkOnLaunchIfNeeded() {
        guard !hasPerformedLaunchCheck else { return }
        hasPerformedLaunchCheck = true
        guard settings.autoCheckUpdates else { return }

        let now = Date().timeIntervalSince1970
        let fourHours: TimeInterval = 4 * 3600
        guard now - settings.updateLastCheckTimestamp >= fourHours else { return }

        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await checkForUpdates(manual: false)
        }
    }

    /// 检查更新（`manual == true` 时立即打开更新窗口展示结果）
    func checkForUpdates(manual: Bool) async {
        if manual {
            isSheetPresented = true
        }
        if case .checking = state { return }
        if case .downloading = state { return }
        if case .installing = state { return }

        state = .checking

        do {
            let manifest = try await fetchManifest()
            settings.updateLastCheckTimestamp = Date().timeIntervalSince1970

            let newer = UpdateVersionComparator.isNewer(
                remoteVersion: manifest.version,
                remoteBuild: manifest.build,
                thanLocalVersion: currentVersion,
                localBuild: currentBuild
            )
            if newer {
                state = .available(manifest)
                isSheetPresented = true
            } else {
                state = .upToDate
            }
        } catch {
            if manual {
                state = .error(error.localizedDescription)
            } else {
                state = .idle
            }
        }
    }

    // MARK: - 下载与安装

    func downloadAndInstall(_ manifest: UpdateFeedManifest) async {
        state = .downloading(progress: 0)
        var tempDMGURL: URL?

        do {
            let dmgURL = try await obtainDMG(for: manifest)
            tempDMGURL = dmgURL

            state = .installing
            let (mounted, targetURL): ((mountPoint: URL, appURL: URL), URL) = try await Task.detached(priority: .userInitiated) {
                try UpdateInstaller.verifyChecksum(of: dmgURL, expectedSHA256: manifest.sha256)
                let mounted = try UpdateInstaller.mountDMGAndLocateApp(dmgURL: dmgURL)

                let targetURL: URL
                let currentBundle = Bundle.main.bundleURL
                if currentBundle.path.hasSuffix(".app"),
                   FileManager.default.isWritableFile(atPath: currentBundle.deletingLastPathComponent().path) {
                    targetURL = currentBundle
                } else {
                    targetURL = URL(fileURLWithPath: "/Applications/\(AppInfo.name).app", isDirectory: true)
                }
                return (mounted, targetURL)
            }.value

            try UpdateInstaller.launchDetachedInstaller(
                sourceAppURL: mounted.appURL,
                targetAppURL: targetURL,
                mountPoint: mounted.mountPoint,
                dmgURL: dmgURL
            )

            prepareAndTerminateForUpdate()
        } catch {
            if let tempDMGURL {
                try? FileManager.default.removeItem(at: tempDMGURL)
            }
            state = .error(error.localizedDescription)
        }
    }

    /// 退出前先收起更新弹窗与所有窗口，避免 modal sheet 阻塞 NSApp.terminate(nil)，并在短超时后兜底退出
    private func prepareAndTerminateForUpdate() {
        isSheetPresented = false
        for window in NSApp.windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            }
            window.orderOut(nil)
        }

        SSHTunnelManager.shared.stopAll()
        for tab in TerminalTabStore.shared.tabs {
            tab.shutdownAllSessions()
        }

        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            exit(0)
        }
    }

    // MARK: - 更新源读取

    private func fetchManifest() async throws -> UpdateFeedManifest {
        let request = URLRequest(url: Self.feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdaterError.message("拉取更新清单失败（HTTP \(http.statusCode)）")
        }
        return try JSONDecoder().decode(UpdateFeedManifest.self, from: data)
    }

    private func obtainDMG(for manifest: UpdateFeedManifest) async throws -> URL {
        let tempDMG = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPad-update-\(UUID().uuidString).dmg")

        guard let url = URL(string: manifest.dmgURL) else {
            throw UpdaterError.message("无效的 DMG 下载地址：\(manifest.dmgURL)")
        }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdaterError.message("下载安装包失败（HTTP \(http.statusCode)）")
        }

        let expectedLength = response.expectedContentLength
        FileManager.default.createFile(atPath: tempDMG.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempDMG)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var received: Int64 = 0

        for try await byte in bytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if expectedLength > 0 {
                    state = .downloading(progress: min(1.0, Double(received) / Double(expectedLength)))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
        }
        state = .downloading(progress: 1.0)
        return tempDMG
    }

    private enum UpdaterError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            if case .message(let text) = self { return text }
            return nil
        }
    }
}
