import Foundation

/// 更新源类型
public enum UpdateSourceKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case github = "github"
    case libraryFolder = "libraryFolder"
    case customURL = "customURL"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .github: return "GitHub 仓库"
        case .libraryFolder: return "资料库同步目录"
        case .customURL: return "自定义 JSON 地址"
        }
    }
}

/// 远端/本地更新清单（`version.json`）
public struct UpdateFeedManifest: Codable, Equatable, Sendable {
    public let version: String
    public let build: String
    public let sha256: String?
    public let dmgURL: String
    public let notes: String?
    public let publishedAt: String?

    public init(
        version: String,
        build: String,
        sha256: String? = nil,
        dmgURL: String,
        notes: String? = nil,
        publishedAt: String? = nil
    ) {
        self.version = version
        self.build = build
        self.sha256 = sha256
        self.dmgURL = dmgURL
        self.notes = notes
        self.publishedAt = publishedAt
    }
}

/// 版本号与 Build 号比较器（兼容 `YYYYMMDDNN` 10位旧格式与 `YYYYMMDDHHMM` 12位新格式）
public enum UpdateVersionComparator {
    /// 判断远端版本是否严格高于本地当前版本
    public static func isNewer(
        remoteVersion: String,
        remoteBuild: String,
        thanLocalVersion localVersion: String,
        localBuild: String
    ) -> Bool {
        let verOrder = compareDotSeparatedNumbers(remoteVersion, localVersion)
        if verOrder != .orderedSame {
            return verOrder == .orderedDescending
        }
        return compareBuilds(remoteBuild, localBuild) == .orderedDescending
    }

    /// 比较点分版本号（如 `0.2.0` vs `0.1.9`）
    public static func compareDotSeparatedNumbers(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let cleanL = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let cleanR = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let partsL = cleanL.split(separator: ".").map { Int($0) ?? 0 }
        let partsR = cleanR.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(partsL.count, partsR.count)
        for i in 0..<count {
            let a = i < partsL.count ? partsL[i] : 0
            let b = i < partsR.count ? partsR[i] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        return .orderedSame
    }

    /// 比较 Build 号：优先按前 8 位日期 `YYYYMMDD` 比较，再比较同日序号/时分
    public static func compareBuilds(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty || !b.isEmpty else { return .orderedSame }
        if a == b { return .orderedSame }

        let parsedA = parseBuild(a)
        let parsedB = parseBuild(b)
        if let pa = parsedA, let pb = parsedB {
            if pa.date != pb.date {
                return pa.date < pb.date ? .orderedAscending : .orderedDescending
            }
            if pa.seq != pb.seq {
                return pa.seq < pb.seq ? .orderedAscending : .orderedDescending
            }
            return .orderedSame
        }

        let intA = UInt64(a) ?? 0
        let intB = UInt64(b) ?? 0
        if intA < intB { return .orderedAscending }
        if intA > intB { return .orderedDescending }
        return .orderedSame
    }

    private static func parseBuild(_ raw: String) -> (date: Int, seq: Int)? {
        guard raw.count >= 10, raw.allSatisfy(\.isNumber) else { return nil }
        let datePrefix = String(raw.prefix(8))
        let seqSuffix = String(raw.dropFirst(8))
        guard let date = Int(datePrefix), let seq = Int(seqSuffix) else { return nil }
        return (date, seq)
    }
}
