import Foundation

/// 本机独占的隧道密码凭据存储。
/// 刻意不存储在资料库工作目录中，避免 OneDrive / iCloud 等云盘目录同步明文密码；
/// 同时避免使用 Keychain（ad-hoc 签名的本地构建每次重编都会触发钥匙串授权弹窗）。
@MainActor
public final class TunnelSecretStore {
    public static let shared = TunnelSecretStore()

    public let fileURL: URL
    private let fileManager = FileManager.default
    private var persistedSecrets: [UUID: String] = [:]
    private var sessionSecrets: [UUID: String] = [:]

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            let dir = appSupport.appendingPathComponent("ShellPad", isDirectory: true)
            self.fileURL = dir.appendingPathComponent("tunnel_secrets.json")
        }
        load()
    }

    /// 读取指定服务器的有效密码（优先本机持久化密码，回退当次进程内存密码）
    public func secret(for hostId: UUID) -> String? {
        if let saved = persistedSecrets[hostId], !saved.isEmpty {
            return saved
        }
        if let session = sessionSecrets[hostId], !session.isEmpty {
            return session
        }
        return nil
    }

    /// 是否已在本机磁盘记住密码
    public func hasPersistedSecret(for hostId: UUID) -> Bool {
        guard let saved = persistedSecrets[hostId] else { return false }
        return !saved.isEmpty
    }

    /// 保存或更新服务器密码；`persist` 为 false 时仅留在当次应用运行内存中
    public func setSecret(_ secret: String?, for hostId: UUID, persist: Bool) {
        let clean = secret ?? ""
        if clean.isEmpty {
            removeSecret(for: hostId)
            return
        }
        if persist {
            persistedSecrets[hostId] = clean
            sessionSecrets.removeValue(forKey: hostId)
            save()
        } else {
            sessionSecrets[hostId] = clean
            if persistedSecrets.removeValue(forKey: hostId) != nil {
                save()
            }
        }
    }

    /// 删除指定服务器的密码（磁盘 + 内存）
    public func removeSecret(for hostId: UUID) {
        sessionSecrets.removeValue(forKey: hostId)
        if persistedSecrets.removeValue(forKey: hostId) != nil {
            save()
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            persistedSecrets = [:]
            return
        }
        var mapped: [UUID: String] = [:]
        for (key, value) in raw {
            if let uuid = UUID(uuidString: key), !value.isEmpty {
                mapped[uuid] = value
            }
        }
        persistedSecrets = mapped
    }

    private func save() {
        let dir = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let raw = Dictionary(uniqueKeysWithValues: persistedSecrets.map { ($0.key.uuidString, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(raw) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
