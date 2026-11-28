import AppKit
import Foundation
import ShellPadCore

/// 应用自动更新管理器（支持 GitHub 仓库含私有 Token、资料库同步目录、自定义 JSON 三种源）
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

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

    // MARK: - 本机 GitHub Token 存储（0600，不进资料库）

    private static var tokenFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("ShellPad", isDirectory: true)
            .appendingPathComponent("updater_token")
    }

    func loadGithubToken() -> String {
        (try? String(contentsOf: Self.tokenFileURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func saveGithubToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = Self.tokenFileURL
        let fm = FileManager.default
        if trimmed.isEmpty {
            try? fm.removeItem(at: url)
            return
        }
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try? Data(trimmed.utf8).write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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

            try UpdateInstaller.launchDetachedInstaller(
                sourceAppURL: mounted.appURL,
                targetAppURL: targetURL,
                mountPoint: mounted.mountPoint,
                dmgURL: dmgURL
            )

            // 清理所有后台进程和终端会话后退出，交由脱机脚本替换并拉起新版本
            SSHTunnelManager.shared.stopAll()
            for tab in TerminalTabStore.shared.tabs {
                tab.shutdownAllSessions()
            }
            NSApp.terminate(nil)
        } catch {
            if let tempDMGURL {
                try? FileManager.default.removeItem(at: tempDMGURL)
            }
            state = .error(error.localizedDescription)
        }
    }

    // MARK: - 更新源读取

    private var activeSourceKind: UpdateSourceKind {
        UpdateSourceKind(rawValue: settings.updateSourceKind) ?? .github
    }

    private func fetchManifest() async throws -> UpdateFeedManifest {
        switch activeSourceKind {
        case .libraryFolder:
            guard let workdir = LibraryStore.shared.workdirURL else {
                throw UpdaterError.message("尚未配置资料库工作目录，无法读取 updates/version.json")
            }
            let fileURL = workdir.appendingPathComponent("updates/version.json")
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw UpdaterError.message("资料库目录中未找到 updates/version.json（可通过 build_local.sh --publish-library 生成）")
            }
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode(UpdateFeedManifest.self, from: data)

        case .github:
            let repo = settings.updateGithubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
            let branch = settings.updateGithubBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !repo.isEmpty, !branch.isEmpty else {
                throw UpdaterError.message("GitHub 仓库或分支配置不能为空")
            }
            let token = loadGithubToken()
            let request: URLRequest
            if !token.isEmpty {
                guard let apiURL = URL(string: "https://api.github.com/repos/\(repo)/contents/version.json?ref=\(branch)") else {
                    throw UpdaterError.message("GitHub 仓库地址无效：\(repo)")
                }
                var req = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                req.setValue("application/vnd.github.raw", forHTTPHeaderField: "Accept")
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
                request = req
            } else {
                guard let rawURL = URL(string: "https://raw.githubusercontent.com/\(repo)/\(branch)/version.json") else {
                    throw UpdaterError.message("GitHub 仓库地址无效：\(repo)")
                }
                request = URLRequest(url: rawURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            }

            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if http.statusCode == 404 {
                    throw UpdaterError.message("未找到更新清单 (404)。若为私有仓库，请在「设置 → 更新」填写 GitHub Token，或改用「资料库同步目录」。")
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw UpdaterError.message("GitHub Token 鉴权失败 (HTTP \(http.statusCode))，请检查 Token 权限")
                }
                throw UpdaterError.message("拉取更新清单失败（HTTP \(http.statusCode)）")
            }
            return try JSONDecoder().decode(UpdateFeedManifest.self, from: data)

        case .customURL:
            let raw = settings.updateCustomFeedURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw), url.scheme?.hasPrefix("http") == true else {
                throw UpdaterError.message("请在「设置 → 更新」填写有效的 http/https version.json 地址")
            }
            let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw UpdaterError.message("拉取更新清单失败（HTTP \(http.statusCode)）")
            }
            return try JSONDecoder().decode(UpdateFeedManifest.self, from: data)
        }
    }

    private func obtainDMG(for manifest: UpdateFeedManifest) async throws -> URL {
        let tempDMG = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPad-update-\(UUID().uuidString).dmg")

        if activeSourceKind == .libraryFolder {
            guard let workdir = LibraryStore.shared.workdirURL else {
                throw UpdaterError.message("尚未配置资料库工作目录")
            }
            let localDMG = workdir.appendingPathComponent("updates/ShellPad.dmg")
            guard FileManager.default.fileExists(atPath: localDMG.path) else {
                throw UpdaterError.message("资料库目录中未找到 updates/ShellPad.dmg")
            }
            try FileManager.default.copyItem(at: localDMG, to: tempDMG)
            state = .downloading(progress: 1.0)
            return tempDMG
        }

        let request: URLRequest
        if activeSourceKind == .github {
            let repo = settings.updateGithubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
            let branch = settings.updateGithubBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = loadGithubToken()
            if !token.isEmpty {
                let filename = URL(string: manifest.dmgURL)?.lastPathComponent ?? "ShellPad.dmg"
                guard let apiURL = URL(string: "https://api.github.com/repos/\(repo)/contents/\(filename)?ref=\(branch)") else {
                    throw UpdaterError.message("无法构建 GitHub 下载地址")
                }
                var req = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
                req.setValue("application/vnd.github.raw", forHTTPHeaderField: "Accept")
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
                request = req
            } else {
                guard let url = URL(string: manifest.dmgURL) else {
                    throw UpdaterError.message("无效的 DMG 下载地址：\(manifest.dmgURL)")
                }
                request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
            }
        } else {
            guard let url = URL(string: manifest.dmgURL) else {
                throw UpdaterError.message("无效的 DMG 下载地址：\(manifest.dmgURL)")
            }
            request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        }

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
