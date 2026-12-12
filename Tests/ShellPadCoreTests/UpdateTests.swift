import XCTest
@testable import ShellPadCore

final class UpdateTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPadUpdateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testVersionAndBuildComparison() {
        // SemVer 比较
        XCTAssertTrue(UpdateVersionComparator.isNewer(remoteVersion: "0.2.0", remoteBuild: "2026112801", thanLocalVersion: "0.1.0", localBuild: "2026112899"))
        XCTAssertTrue(UpdateVersionComparator.isNewer(remoteVersion: "1.0.0", remoteBuild: "1", thanLocalVersion: "0.9.9", localBuild: "9999999999"))
        XCTAssertFalse(UpdateVersionComparator.isNewer(remoteVersion: "0.1.0", remoteBuild: "2026112801", thanLocalVersion: "0.2.0", localBuild: "2026112801"))

        // 同版本号比较 Build（兼容 10 位旧格式 YYYYMMDDNN 与 12 位新格式 YYYYMMDDHHMM）
        XCTAssertTrue(UpdateVersionComparator.isNewer(remoteVersion: "0.1.0", remoteBuild: "202611282115", thanLocalVersion: "0.1.0", localBuild: "2026112801"))
        XCTAssertTrue(UpdateVersionComparator.isNewer(remoteVersion: "0.1.0", remoteBuild: "202611290100", thanLocalVersion: "0.1.0", localBuild: "202611282115"))
        XCTAssertFalse(UpdateVersionComparator.isNewer(remoteVersion: "0.1.0", remoteBuild: "202611282115", thanLocalVersion: "0.1.0", localBuild: "202611282115"))
    }

    func testManifestDecodingAndSHA256Verification() throws {
        let json = """
        {
          "version": "0.2.0",
          "build": "202611282115",
          "sha256": "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
          "dmgURL": "https://github.com/sanhenlei/ShellPad/raw/main/ShellPad.dmg",
          "notes": "支持自动更新",
          "publishedAt": "2026-11-28T13:15:00Z"
        }
        """
        let manifest = try JSONDecoder().decode(UpdateFeedManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.version, "0.2.0")
        XCTAssertEqual(manifest.build, "202611282115")

        let fileURL = tempDir.appendingPathComponent("hello.bin")
        try Data("hello".utf8).write(to: fileURL)

        // "hello" 的标准 SHA-256
        XCTAssertNoThrow(try UpdateInstaller.verifyChecksum(of: fileURL, expectedSHA256: manifest.sha256))
        XCTAssertThrowsError(try UpdateInstaller.verifyChecksum(of: fileURL, expectedSHA256: "0000000000000000")) { error in
            guard case UpdateInstallerError.checksumMismatch = error else {
                return XCTFail("应抛出 checksumMismatch，实际 \(error)")
            }
        }
    }

    func testBuildInstallScriptContainsQuarantineRemovalAndRelaunch() {
        let script = UpdateInstaller.buildInstallScript(
            sourceAppPath: "/tmp/mount/ShellPad.app",
            targetAppPath: "/Applications/ShellPad.app",
            mountPointPath: "/tmp/mount",
            dmgPath: "/tmp/ShellPad.dmg",
            parentPID: 12345
        )
        XCTAssertTrue(script.contains("PID=12345"))
        XCTAssertTrue(script.contains("kill -TERM \"$PID\""))
        XCTAssertTrue(script.contains("kill -KILL \"$PID\""))
        XCTAssertTrue(script.contains("xattr -cr \"$STAGE\""))
        XCTAssertTrue(script.contains("hdiutil detach \"$MOUNT\""))
        XCTAssertTrue(script.contains("open -n \"$TARGET\""))
        XCTAssertTrue(script.contains("rm -rf \"$BACKUP\" 2>/dev/null || true"))
    }
}
