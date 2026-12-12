import CryptoKit
import Foundation

public enum UpdateInstallerError: LocalizedError, Equatable {
    case checksumMismatch(expected: String, actual: String)
    case dmgMountFailed(String)
    case appNotFoundInDMG
    case codeSignatureInvalid(String)
    case targetNotWritable(String)

    public var errorDescription: String? {
        switch self {
        case .checksumMismatch(let expected, let actual):
            return "安装包 SHA-256 校验失败（预期 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）"
        case .dmgMountFailed(let detail):
            return "挂载 DMG 失败：\(detail)"
        case .appNotFoundInDMG:
            return "DMG 镜像中未找到 ShellPad.app"
        case .codeSignatureInvalid(let detail):
            return "安装包签名校验失败：\(detail)"
        case .targetNotWritable(let path):
            return "目标安装目录无写入权限：\(path)"
        }
    }
}

/// 个人开发者无公证自更新安装器：
/// 校验 SHA-256 → 挂载 DMG → 校验 ad-hoc 签名 → 脱机脚本等待退出、清除隔离属性、替换并重启
public enum UpdateInstaller {
    /// 计算文件 SHA-256（小写十六进制）
    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 校验 DMG 的 SHA-256（若提供）
    public static func verifyChecksum(of fileURL: URL, expectedSHA256: String?) throws {
        guard let expected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !expected.isEmpty else {
            return
        }
        let actual = try sha256Hex(of: fileURL)
        guard actual == expected else {
            throw UpdateInstallerError.checksumMismatch(expected: expected, actual: actual)
        }
    }

    /// 挂载 DMG 并定位内部的 `ShellPad.app`，返回挂载点与 `.app` 路径
    public static func mountDMGAndLocateApp(dmgURL: URL, appName: String = AppInfo.name) throws -> (mountPoint: URL, appURL: URL) {
        let mountDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-update-mount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            try? FileManager.default.removeItem(at: mountDir)
            throw UpdateInstallerError.dmgMountFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let candidate = mountDir.appendingPathComponent("\(appName).app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: candidate.path) else {
            detachDMG(mountPoint: mountDir)
            throw UpdateInstallerError.appNotFoundInDMG
        }

        try verifyCodeSignature(of: candidate)
        return (mountDir, candidate)
    }

    /// 校验 `.app` 的磁盘签名（ad-hoc 签名同样适用）
    public static func verifyCodeSignature(of appURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["--verify", "--deep", "--strict", appURL.path]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw UpdateInstallerError.codeSignatureInvalid(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// 卸载已挂载的 DMG
    public static func detachDMG(mountPoint: URL) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["detach", mountPoint.path, "-quiet"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
        try? FileManager.default.removeItem(at: mountPoint)
    }

    /// 生成独立后台安装脚本（等待旧进程退出 → 备份旧版 → 拷贝新版 → 清 quarantine → 卸载 DMG → 启动新版）
    public static func buildInstallScript(
        sourceAppPath: String,
        targetAppPath: String,
        mountPointPath: String,
        dmgPath: String?,
        parentPID: Int32
    ) -> String {
        let qSource = shellQuote(sourceAppPath)
        let qTarget = shellQuote(targetAppPath)
        let qMount = shellQuote(mountPointPath)
        let qBackup = shellQuote(targetAppPath + ".backup.app")
        let qStage = shellQuote(targetAppPath + ".staging.app")
        let qDMG = dmgPath.map(shellQuote) ?? "''"

        return """
        #!/bin/sh
        set -eu
        PID=\(parentPID)
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 60 ]; do
          sleep 0.25
          i=$((i + 1))
        done
        if kill -0 "$PID" 2>/dev/null; then
          kill -TERM "$PID" 2>/dev/null || true
          j=0
          while kill -0 "$PID" 2>/dev/null && [ "$j" -lt 6 ]; do
            sleep 0.25
            j=$((j + 1))
          done
          if kill -0 "$PID" 2>/dev/null; then
            kill -KILL "$PID" 2>/dev/null || true
            sleep 0.25
          fi
        fi

        TARGET=\(qTarget)
        BACKUP=\(qBackup)
        STAGE=\(qStage)
        SOURCE=\(qSource)
        MOUNT=\(qMount)
        DMG=\(qDMG)

        rm -rf "$STAGE"
        cp -R "$SOURCE" "$STAGE"
        xattr -cr "$STAGE" 2>/dev/null || true

        if [ -d "$TARGET" ]; then
          rm -rf "$BACKUP"
          mv "$TARGET" "$BACKUP"
        fi
        mv "$STAGE" "$TARGET"
        rm -rf "$BACKUP" 2>/dev/null || true

        hdiutil detach "$MOUNT" -quiet 2>/dev/null || true
        rmdir "$MOUNT" 2>/dev/null || true
        if [ -n "$DMG" ] && [ -f "$DMG" ]; then
          rm -f "$DMG" 2>/dev/null || true
        fi

        open -n "$TARGET"
        """
    }

    /// 写入并异步执行安装脚本（调用方随后应退出主应用）
    public static func launchDetachedInstaller(
        sourceAppURL: URL,
        targetAppURL: URL,
        mountPoint: URL,
        dmgURL: URL?,
        parentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) throws {
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw UpdateInstallerError.targetNotWritable(parentDir.path)
        }

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-install-\(UUID().uuidString).sh")
        let script = buildInstallScript(
            sourceAppPath: sourceAppURL.path,
            targetAppPath: targetAppURL.path,
            mountPointPath: mountPoint.path,
            dmgPath: dmgURL?.path,
            parentPID: parentPID
        )
        try Data(script.utf8).write(to: scriptURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "\(shellQuote(scriptURL.path)); rm -f \(shellQuote(scriptURL.path))"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
