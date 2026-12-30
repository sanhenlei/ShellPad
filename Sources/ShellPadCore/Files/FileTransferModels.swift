import Foundation

/// 传输方向
public enum FileTransferDirection: String, Sendable, Equatable {
    case upload
    case download

    public var label: String {
        switch self {
        case .upload: return "上传"
        case .download: return "下载"
        }
    }
}

/// 传输任务状态
public enum FileTransferState: Sendable, Equatable {
    case queued
    case running
    case completed
    case cancelled
    case failed(String)

    public var isFinished: Bool {
        switch self {
        case .completed, .cancelled, .failed: return true
        case .queued, .running: return false
        }
    }
}

/// 从 `sftp` PTY 输出解析出的单条实时进度
public struct TransferProgressUpdate: Sendable, Equatable {
    public let percent: Double
    public let transferredText: String?
    public let speedText: String?
    public let etaText: String?

    public init(percent: Double, transferredText: String? = nil, speedText: String? = nil, etaText: String? = nil) {
        self.percent = min(max(percent, 0), 100)
        self.transferredText = transferredText
        self.speedText = speedText
        self.etaText = etaText
    }
}

/// 单个文件传输任务快照（供底部进度条展示）
public struct FileTransferTask: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let name: String
    public let direction: FileTransferDirection
    public let hostName: String
    public let localTargetPath: String?
    public var progress: Double
    public var speedText: String?
    public var transferredText: String?
    public var state: FileTransferState

    public init(
        id: UUID = UUID(),
        name: String,
        direction: FileTransferDirection,
        hostName: String,
        localTargetPath: String? = nil,
        progress: Double = 0,
        speedText: String? = nil,
        transferredText: String? = nil,
        state: FileTransferState = .queued
    ) {
        self.id = id
        self.name = name
        self.direction = direction
        self.hostName = hostName
        self.localTargetPath = localTargetPath
        self.progress = progress
        self.speedText = speedText
        self.transferredText = transferredText
        self.state = state
    }
}

/// 文件传输队列调度器（限制最大并发 2 个，避免占满远程 SSH 通道与带宽）
@MainActor
public final class FileTransferManager: ObservableObject {
    public static let shared = FileTransferManager()

    @Published public private(set) var tasks: [FileTransferTask] = []

    public let maxConcurrentTransfers: Int
    private var cancelHandlers: [UUID: (UUID) -> Void] = [:]
    private var pendingOperations: [(taskID: UUID, run: () -> Void)] = []
    private var runningCount = 0

    public init(maxConcurrentTransfers: Int = 2) {
        self.maxConcurrentTransfers = max(1, maxConcurrentTransfers)
    }

    public var activeTasks: [FileTransferTask] {
        tasks.filter { !$0.state.isFinished }
    }

    public var primaryVisibleTask: FileTransferTask? {
        if let running = tasks.first(where: { $0.state == .running }) {
            return running
        }
        return tasks.first { $0.state == .queued }
    }

    @discardableResult
    public func enqueue(
        name: String,
        direction: FileTransferDirection,
        hostName: String,
        localTargetPath: String? = nil,
        operation: @escaping @Sendable (
            _ taskID: UUID,
            _ onProgress: @escaping @Sendable (TransferProgressUpdate) -> Void
        ) async throws -> Void,
        onCancel: @escaping (UUID) -> Void,
        onComplete: (@MainActor (Result<Void, Error>) -> Void)? = nil
    ) -> UUID {
        let id = UUID()
        let task = FileTransferTask(
            id: id,
            name: name,
            direction: direction,
            hostName: hostName,
            localTargetPath: localTargetPath,
            state: .queued
        )
        tasks.append(task)
        cancelHandlers[id] = onCancel

        let runner: () -> Void = { [weak self] in
            guard let self else { return }
            self.updateTask(id: id) { $0.state = .running }
            let progressCallback: @Sendable (TransferProgressUpdate) -> Void = { [weak self] update in
                Task { @MainActor [weak self] in
                    self?.updateTask(id: id) {
                        $0.progress = update.percent / 100.0
                        $0.speedText = update.speedText
                        $0.transferredText = update.transferredText
                    }
                }
            }
            Task { [weak self] in
                do {
                    try await operation(id, progressCallback)
                    await MainActor.run { [weak self] in
                        self?.finishTask(id: id, result: .success(()), onComplete: onComplete)
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.finishTask(id: id, result: .failure(error), onComplete: onComplete)
                    }
                }
            }
        }

        pendingOperations.append((id, runner))
        drainQueue()
        return id
    }

    public func cancel(id: UUID) {
        if let pendingIndex = pendingOperations.firstIndex(where: { $0.taskID == id }) {
            pendingOperations.remove(at: pendingIndex)
            cancelHandlers.removeValue(forKey: id)
            updateTask(id: id) { $0.state = .cancelled }
            trimFinishedHistory()
            return
        }
        if let handler = cancelHandlers[id] {
            handler(id)
        }
        updateTask(id: id) { $0.state = .cancelled }
    }

    public func clearFinished() {
        tasks.removeAll { $0.state.isFinished }
    }

    private func finishTask(
        id: UUID,
        result: Result<Void, Error>,
        onComplete: (@MainActor (Result<Void, Error>) -> Void)?
    ) {
        cancelHandlers.removeValue(forKey: id)
        runningCount = max(0, runningCount - 1)

        if let index = tasks.firstIndex(where: { $0.id == id }) {
            if tasks[index].state == .cancelled {
                // 已经被用户取消
            } else {
                switch result {
                case .success:
                    tasks[index].progress = 1.0
                    tasks[index].speedText = nil
                    tasks[index].state = .completed
                case .failure(let error):
                    if (error as? FilePanelError) == .cancelled {
                        tasks[index].state = .cancelled
                    } else {
                        tasks[index].state = .failed(error.localizedDescription)
                    }
                }
            }
        }

        trimFinishedHistory()
        drainQueue()
        onComplete?(result)
    }

    private func drainQueue() {
        while runningCount < maxConcurrentTransfers, !pendingOperations.isEmpty {
            let next = pendingOperations.removeFirst()
            runningCount += 1
            next.run()
        }
    }

    private func updateTask(id: UUID, _ mutate: (inout FileTransferTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tasks[index])
    }

    private func trimFinishedHistory() {
        let finishedIDs = tasks.filter { $0.state.isFinished }.map(\.id)
        if finishedIDs.count > 10 {
            let dropSet = Set(finishedIDs.prefix(finishedIDs.count - 10))
            tasks.removeAll { dropSet.contains($0.id) }
        }
    }
}
