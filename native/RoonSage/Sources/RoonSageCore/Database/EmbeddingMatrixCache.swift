import Foundation

/// Keeps the one shared copy of the sound matrix (165-330 MB on a large library).
///
/// Every mix, DJ set and journey used to read all the vectors again. Now the first caller reads them, the others get
/// the same array (copy on write, so sharing costs no memory) and a change in the vectors gives a new signature, which
/// makes the next caller read again. Two callers that arrive at the same time wait for one read. The copy is let go
/// after a quiet spell and when the system runs short of memory.
final class EmbeddingMatrixCache: @unchecked Sendable {

    static let idleSeconds: TimeInterval = 600

    private let lock = NSLock()
    private var entry: (key: String, matrix: EmbeddingMatrix)?
    private var running: (key: String, task: Task<EmbeddingMatrix?, Never>)?
    private var lastUsed = Date()
    private var idleTask: Task<Void, Never>?
    private let idle: TimeInterval
    #if canImport(Darwin)
    private var pressure: (any DispatchSourceMemoryPressure)?
    #endif

    init(idleSeconds: TimeInterval = EmbeddingMatrixCache.idleSeconds) {
        idle = idleSeconds
        #if canImport(Darwin)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in self?.drop() }
        source.activate()
        pressure = source
        #endif
    }

    deinit {
        idleTask?.cancel()
        #if canImport(Darwin)
        pressure?.cancel()
        #endif
    }

    /// Whether a matrix is held right now (for tests and the status page).
    var isHolding: Bool { lock.withLock { entry != nil } }

    func drop() {
        lock.withLock { entry = nil }
    }

    /// The matrix for `key`, from memory when it is the one that is held, else read by `load`.
    func matrix(key: String, load: @escaping @Sendable () async -> EmbeddingMatrix?) async -> EmbeddingMatrix? {
        enum Step { case hit(EmbeddingMatrix), wait(Task<EmbeddingMatrix?, Never>), start(Task<EmbeddingMatrix?, Never>) }
        let step: Step = lock.withLock {
            lastUsed = Date()
            if let entry, entry.key == key { return .hit(entry.matrix) }
            if let running, running.key == key { return .wait(running.task) }
            let task = Task { await load() }
            running = (key, task)
            return .start(task)
        }
        watchIdle()
        switch step {
        case .hit(let matrix):
            return matrix
        case .wait(let task):
            return await task.value
        case .start(let task):
            let loaded = await task.value
            lock.withLock {
                // The matrix that was read can be newer than the signature that was asked for: keep it under its own.
                if let loaded { entry = (loaded.cacheKey, loaded) }
                if running?.key == key { running = nil }
            }
            return loaded
        }
    }

    private func watchIdle() {
        lock.withLock {
            guard idleTask == nil else { return }
            idleTask = Task { [weak self] in await self?.dropWhenIdle() }
        }
    }

    private func dropWhenIdle() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(idle * 1_000_000_000))
            let quiet: Bool = lock.withLock {
                guard Date().timeIntervalSince(lastUsed) >= idle else { return false }
                entry = nil
                idleTask = nil
                return true
            }
            if quiet { return }
        }
    }
}
