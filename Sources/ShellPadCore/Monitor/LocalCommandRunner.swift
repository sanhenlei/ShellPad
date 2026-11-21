import Foundation

/// 本地命令执行器：`/bin/sh -c` + `Process()`，监控中心的采集通道
/// （取自 ApexTerm LocalTerminalSession.executeCommand 的本地执行语义）
public final class LocalCommandRunner: Sendable {
    public init() {}

    /// 执行命令并返回 stdout（附加 stderr），输出按 UTF-8 解码
    public func execute(_ command: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-c", command]
                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                // 先读完管道再等退出，避免子进程因管道写满而阻塞
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                let errData = stderr.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()

                var output = String(data: outData, encoding: .utf8) ?? ""
                if let errText = String(data: errData, encoding: .utf8), !errText.isEmpty {
                    output += output.isEmpty ? errText : "\n" + errText
                }
                continuation.resume(returning: output)
            }
        }
    }
}
