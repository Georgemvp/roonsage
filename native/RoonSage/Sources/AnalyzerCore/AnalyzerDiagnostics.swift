import AudioAnalysis
import Foundation
#if canImport(os)
import os
#endif
// MARK: - Public Telemetry & Diagnostics Models

public enum DiagnosticSeverity: String, Codable, Sendable, Comparable, CaseIterable {
    case info
    case warning
    case error
    case critical

    private var rank: Int {
        switch self {
        case .info:     return 0
        case .warning:  return 1
        case .error:    return 2
        case .critical: return 3
        }
    }

    public static func < (lhs: DiagnosticSeverity, rhs: DiagnosticSeverity) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct DiagnosticEvent: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let timestamp: String
    public let severity: DiagnosticSeverity
    public let category: String
    public let kind: String
    public let message: String
    public let durationMs: Double?
    public let metadata: [String: String]?

    public init(id: UUID = UUID(),
                timestamp: String,
                severity: DiagnosticSeverity,
                category: String,
                kind: String,
                message: String,
                durationMs: Double? = nil,
                metadata: [String: String]? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.severity = severity
        self.category = category
        self.kind = kind
        self.message = message
        self.durationMs = durationMs
        self.metadata = metadata
    }
}

public struct OperationStats: Codable, Sendable, Identifiable, Equatable {
    public var id: String { key }
    public let key: String
    public let category: String
    public let operation: String
    public let count: Int
    public let errorCount: Int
    public let slowCount: Int
    public let avgMs: Double
    public let p50Ms: Double
    public let p95Ms: Double
    public let maxMs: Double

    public init(key: String, category: String, operation: String, count: Int,
                errorCount: Int, slowCount: Int, avgMs: Double, p50Ms: Double,
                p95Ms: Double, maxMs: Double) {
        self.key = key
        self.category = category
        self.operation = operation
        self.count = count
        self.errorCount = errorCount
        self.slowCount = slowCount
        self.avgMs = avgMs
        self.p50Ms = p50Ms
        self.p95Ms = p95Ms
        self.maxMs = maxMs
    }
}

public struct ErrorCluster: Codable, Sendable, Identifiable, Equatable {
    public var id: String { fingerprint }
    public let fingerprint: String
    public let category: String
    public let kind: String
    public let count: Int
    public let recent5mCount: Int
    public let firstSeen: String
    public let lastSeen: String
    public let sampleMessage: String
}

public struct DiagnosticAlert: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let severity: DiagnosticSeverity
    public let code: String
    public let title: String
    public let detail: String
    public let suggestion: String
    public let count: Int
    public let lastSeen: String
}

public struct ResourceSample: Codable, Sendable, Equatable {
    public let timestamp: String
    public let memoryMB: Int
    public let walBytes: Int64
    public let cacheBytes: Int
    public let activeWorkers: Int
}

public struct DiagnosticsMetrics: Codable, Sendable, Equatable {
    public let memoryMB: Int
    public let peakMemoryMB: Int
    public let walSizeBytes: Int64
    public let databaseSizeBytes: Int64
    public let httpCacheEntries: Int
    public let httpCacheBytes: Int
    public let httpCacheHitRate: Double
    public let httpCacheCoalesced: Int
    public let uiHitchCount: Int
    public let maxUiHitchMs: Double
    public let totalHttpRequests: Int
    public let httpErrorCount: Int
    public let slowOperationCount: Int
    public let totalErrorEvents: Int

    public init(memoryMB: Int, peakMemoryMB: Int, walSizeBytes: Int64, databaseSizeBytes: Int64,
                httpCacheEntries: Int, httpCacheBytes: Int, httpCacheHitRate: Double, httpCacheCoalesced: Int,
                uiHitchCount: Int, maxUiHitchMs: Double, totalHttpRequests: Int, httpErrorCount: Int,
                slowOperationCount: Int, totalErrorEvents: Int) {
        self.memoryMB = memoryMB
        self.peakMemoryMB = peakMemoryMB
        self.walSizeBytes = walSizeBytes
        self.databaseSizeBytes = databaseSizeBytes
        self.httpCacheEntries = httpCacheEntries
        self.httpCacheBytes = httpCacheBytes
        self.httpCacheHitRate = httpCacheHitRate
        self.httpCacheCoalesced = httpCacheCoalesced
        self.uiHitchCount = uiHitchCount
        self.maxUiHitchMs = maxUiHitchMs
        self.totalHttpRequests = totalHttpRequests
        self.httpErrorCount = httpErrorCount
        self.slowOperationCount = slowOperationCount
        self.totalErrorEvents = totalErrorEvents
    }
}

public struct DiagnosticsSnapshot: Codable, Sendable, Equatable {
    public let generatedAt: String
    public let uptimeSeconds: Double
    public let overallStatus: String
    public let activeAlerts: [DiagnosticAlert]
    public let metrics: DiagnosticsMetrics
    public let slowestOperations: [OperationStats]
    public let errorClusters: [ErrorCluster]
    public let recentEvents: [DiagnosticEvent]
    public let samples: [ResourceSample]

    public init(generatedAt: String, uptimeSeconds: Double, overallStatus: String,
                activeAlerts: [DiagnosticAlert], metrics: DiagnosticsMetrics,
                slowestOperations: [OperationStats], errorClusters: [ErrorCluster],
                recentEvents: [DiagnosticEvent], samples: [ResourceSample]) {
        self.generatedAt = generatedAt
        self.uptimeSeconds = uptimeSeconds
        self.overallStatus = overallStatus
        self.activeAlerts = activeAlerts
        self.metrics = metrics
        self.slowestOperations = slowestOperations
        self.errorClusters = errorClusters
        self.recentEvents = recentEvents
        self.samples = samples
    }
}

// MARK: - Automatic Diagnostics, Slowdown & Bug Detector

/// Thread-safe telemetry engine that tracks operation latencies, clusters recurring
/// errors, detects memory/WAL anomalies, main-thread hitches, and stalled pipeline
/// stages. Persists structured events to rotated JSONL files off the caller thread.
public final class AnalyzerDiagnostics: @unchecked Sendable {
    public static let shared = AnalyzerDiagnostics()

    public static let maxEventsInMemory = 300
    public static let maxDurationSamplesPerOp = 200
    public static let maxResourceSamples = 120
    public static let errorBurstWindowSeconds: TimeInterval = 5 * 60
    public static let highMemoryWarningMB = 1500
    public static let highMemoryCriticalMB = 2500
    public static let largeWALWarningBytes: Int64 = 64 * 1024 * 1024
    public static let idleMemoryGrowthBytesMB = 300

    private struct OpAccumulator {
        let category: String
        let operation: String
        var count: Int = 0
        var errorCount: Int = 0
        var slowCount: Int = 0
        var totalMs: Double = 0
        var maxMs: Double = 0
        var samples: [Double] = []
    }

    private struct ErrorClusterState {
        let fingerprint: String
        let category: String
        let kind: String
        var count: Int = 0
        var firstSeen: Date
        var lastSeen: Date
        var sampleMessage: String
        var recentTimestamps: [Date] = []
    }

    private struct StageState {
        let stage: String
        var lastDone: Int
        var lastProgressAt: Date
        var active: Bool
        var stalledSince: Date?
    }

    private struct State {
        let startedAt: Date
        var events: [DiagnosticEvent] = []
        var ops: [String: OpAccumulator] = [:]
        var errors: [String: ErrorClusterState] = [:]
        var samples: [ResourceSample] = [ ]
        var stages: [String: StageState] = [:]

        var memoryMB: Int = 0
        var peakMemoryMB: Int = 0
        var walSizeBytes: Int64 = 0
        var databaseSizeBytes: Int64 = 0
        var httpCacheEntries: Int = 0
        var httpCacheBytes: Int = 0
        var httpCacheHits: Int = 0
        var httpCacheMisses: Int = 0
        var httpCacheCoalesced: Int = 0
        var uiHitchCount: Int = 0
        var maxUiHitchMs: Double = 0
        var totalHttpRequests: Int = 0
        var httpErrorCount: Int = 0
        var slowOperationCount: Int = 0
        var totalErrorEvents: Int = 0
        var cachedAlertCount: Int = 0
    }

    private let lock = NSLock()
    private var state: State
    private let ioQueue = DispatchQueue(label: "com.roonsage.analyzer.diagnostics", qos: .utility)
    private let maxFileBytes: Int
    public let directory: URL
    public let currentFileURL: URL
    private let rotatedFileURL: URL
    private var writeHandle: FileHandle?

    private static func defaultDirectory() -> URL {
        #if os(macOS) || os(iOS)
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("roonsage-diag-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        #endif
        if PlatformPaths.isUsingExplicitDataDir {
            return PlatformPaths.directory("diagnostics")
        }
        return PlatformPaths.dataRoot.appendingPathComponent("RoonSageAnalyzer/diagnostics", isDirectory: true)
    }

    public init(directory: URL? = nil, maxFileBytes: Int = 4 * 1024 * 1024) {
        let dir = directory ?? Self.defaultDirectory()
        self.directory = dir
        self.maxFileBytes = max(4096, maxFileBytes)
        self.currentFileURL = dir.appendingPathComponent("events.jsonl")
        self.rotatedFileURL = dir.appendingPathComponent("events.jsonl.1")
        self.state = State(startedAt: Date())
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit {
        try? writeHandle?.close()
    }

    // MARK: - Recording

    public func recordEvent(severity: DiagnosticSeverity,
                            category: String,
                            kind: String,
                            message: String,
                            durationMs: Double? = nil,
                            metadata: [String: String]? = nil,
                            now: Date = Date()) {
        let event = DiagnosticEvent(
            timestamp: now.ISO8601Format(),
            severity: severity,
            category: category,
            kind: kind,
            message: message,
            durationMs: durationMs.map { ($0 * 100).rounded() / 100 },
            metadata: metadata
        )
        lock.withLock {
            state.events.append(event)
            if state.events.count > Self.maxEventsInMemory {
                state.events.removeFirst(state.events.count - Self.maxEventsInMemory)
            }
            if severity >= .error {
                state.totalErrorEvents += 1
            }
            state.cachedAlertCount = buildAlertsLocked(now: now).count
        }
        persist(event)
    }

    public static func defaultSlowThresholdMs(category: String, operation: String) -> Double {
        if category == "http" {
            switch operation {
            case "/health":                  return 100
            case "/features", "/embeddings": return 2_500
            case "/audio":                   return 1_500
            default:                         return 500
            }
        }
        switch category {
        case "db":       return 250
        case "audio":    return 12_000
        case "sync":     return 10_000
        case "pipeline": return 300_000
        default:         return 1_000
        }
    }

    public func recordDuration(category: String,
                               operation: String,
                               durationMs: Double,
                               isError: Bool = false,
                               metadata: [String: String]? = nil,
                               slowThresholdMs: Double? = nil,
                               now: Date = Date()) {
        let clamped = max(0, durationMs)
        let threshold = slowThresholdMs ?? Self.defaultSlowThresholdMs(category: category, operation: operation)
        let isSlow = clamped >= threshold
        let key = "\(category):\(operation)"

        lock.withLock {
            var acc = state.ops[key] ?? OpAccumulator(category: category, operation: operation)
            acc.count += 1
            if isError { acc.errorCount += 1 }
            if isSlow {
                acc.slowCount += 1
                state.slowOperationCount += 1
            }
            acc.totalMs += clamped
            acc.maxMs = max(acc.maxMs, clamped)
            acc.samples.append(clamped)
            if acc.samples.count > Self.maxDurationSamplesPerOp {
                acc.samples.removeFirst(acc.samples.count - Self.maxDurationSamplesPerOp)
            }
            state.ops[key] = acc

            if category == "http" {
                state.totalHttpRequests += 1
                if isError { state.httpErrorCount += 1 }
            }
            state.cachedAlertCount = buildAlertsLocked(now: now).count
        }

        if isSlow {
            let sev: DiagnosticSeverity = clamped >= threshold * 4 ? .error : .warning
            let msg = "\(key) took \(Int(clamped.rounded())) ms (threshold \(Int(threshold.rounded())) ms)"
            recordEvent(severity: sev, category: category, kind: "slow_\(category)",
                        message: msg, durationMs: clamped, metadata: metadata, now: now)
        }
    }

    public func recordError(category: String,
                            kind: String,
                            message: String,
                            metadata: [String: String]? = nil,
                            now: Date = Date()) {
        let fp = "\(category)|\(kind)|\(Self.normalizeFingerprint(message))"
        let cutoff = now.addingTimeInterval(-Self.errorBurstWindowSeconds)
        var recentCount = 0

        lock.withLock {
            var cluster = state.errors[fp] ?? ErrorClusterState(
                fingerprint: fp,
                category: category,
                kind: kind,
                firstSeen: now,
                lastSeen: now,
                sampleMessage: String(message.prefix(400))
            )
            cluster.count += 1
            cluster.lastSeen = now
            cluster.recentTimestamps.append(now)
            cluster.recentTimestamps.removeAll { $0 < cutoff }
            recentCount = cluster.recentTimestamps.count
            state.errors[fp] = cluster
            state.cachedAlertCount = buildAlertsLocked(now: now).count
        }

        let isBurst = recentCount >= 5 || (category == "http" && kind == "http_5xx" && recentCount >= 3)
        let severity: DiagnosticSeverity = isBurst ? .critical : .error
        recordEvent(severity: severity, category: category, kind: kind,
                    message: String(message.prefix(500)), metadata: metadata, now: now)
    }

    public func recordUIHitch(durationMs: Double, activeStages: [String] = [], now: Date = Date()) {
        let clamped = max(0, durationMs)
        let sev: DiagnosticSeverity = clamped >= 500 ? .error : .warning
        lock.withLock {
            state.uiHitchCount += 1
            state.maxUiHitchMs = max(state.maxUiHitchMs, clamped)
            state.cachedAlertCount = buildAlertsLocked(now: now).count
        }
        let meta = activeStages.isEmpty ? nil : ["stages": activeStages.joined(separator: ",")]
        let suffix = activeStages.isEmpty ? "" : " (active: \(activeStages.joined(separator: ", ")))"
        recordEvent(severity: sev, category: "ui", kind: "ui_hitch",
                    message: "Main thread hitch of \(Int(clamped.rounded())) ms\(suffix)",
                    durationMs: clamped, metadata: meta, now: now)
    }

    public func recordResourceSample(memoryMB: Int,
                                     walBytes: Int64,
                                     dbBytes: Int64,
                                     cacheEntries: Int,
                                     cacheBytes: Int,
                                     cacheHits: Int,
                                     cacheMisses: Int,
                                     cacheCoalesced: Int,
                                     activeWorkers: Int,
                                     now: Date = Date()) {
        let sample = ResourceSample(
            timestamp: now.ISO8601Format(),
            memoryMB: max(0, memoryMB),
            walBytes: max(0, walBytes),
            cacheBytes: max(0, cacheBytes),
            activeWorkers: max(0, activeWorkers)
        )
        var eventToEmit: (DiagnosticSeverity, String, String)?

        lock.withLock {
            let prevMem = state.memoryMB
            let prevWAL = state.walSizeBytes
            state.memoryMB = sample.memoryMB
            state.peakMemoryMB = max(state.peakMemoryMB, sample.memoryMB)
            state.walSizeBytes = sample.walBytes
            state.databaseSizeBytes = max(0, dbBytes)
            state.httpCacheEntries = max(0, cacheEntries)
            state.httpCacheBytes = max(0, cacheBytes)
            state.httpCacheHits = max(0, cacheHits)
            state.httpCacheMisses = max(0, cacheMisses)
            state.httpCacheCoalesced = max(0, cacheCoalesced)

            state.samples.append(sample)
            if state.samples.count > Self.maxResourceSamples {
                state.samples.removeFirst(state.samples.count - Self.maxResourceSamples)
            }

            if sample.memoryMB >= Self.highMemoryCriticalMB && prevMem < Self.highMemoryCriticalMB {
                eventToEmit = (.critical, "memory_high", "Memory footprint reached \(sample.memoryMB) MB")
            } else if sample.memoryMB >= Self.highMemoryWarningMB && prevMem < Self.highMemoryWarningMB {
                eventToEmit = (.warning, "memory_high", "Memory footprint reached \(sample.memoryMB) MB")
            } else if sample.walBytes >= Self.largeWALWarningBytes && prevWAL < Self.largeWALWarningBytes {
                let mb = Double(sample.walBytes) / (1024 * 1024)
                eventToEmit = (.warning, "wal_large", String(format: "WAL file grew to %.1f MB", mb))
            }
            state.cachedAlertCount = buildAlertsLocked(now: now).count
        }

        if let (sev, kind, msg) = eventToEmit {
            recordEvent(severity: sev, category: "resource", kind: kind, message: msg, now: now)
        }
    }

    public func updateStageProgress(stage: String, done: Int, active: Bool, now: Date = Date()) {
        lock.withLock {
            if !active {
                state.stages.removeValue(forKey: stage)
                state.cachedAlertCount = buildAlertsLocked(now: now).count
                return
            }
            if var existing = state.stages[stage] {
                if done != existing.lastDone {
                    existing.lastDone = done
                    existing.lastProgressAt = now
                    existing.stalledSince = nil
                }
                existing.active = true
                state.stages[stage] = existing
            } else {
                state.stages[stage] = StageState(stage: stage, lastDone: done, lastProgressAt: now, active: true)
            }
        }
    }

    @discardableResult
    public func checkStalledStages(stallThresholdSeconds: TimeInterval = 180, now: Date = Date()) -> [String] {
        var newlyStalled: [(String, Int)] = []
        lock.withLock {
            for (name, var st) in state.stages where st.active {
                let idle = now.timeIntervalSince(st.lastProgressAt)
                if idle >= stallThresholdSeconds {
                    if st.stalledSince == nil {
                        st.stalledSince = now
                        newlyStalled.append((name, Int(idle.rounded())))
                    }
                    state.stages[name] = st
                }
            }
            state.cachedAlertCount = buildAlertsLocked(now: now).count
        }
        for (stage, secs) in newlyStalled {
            recordEvent(severity: .warning, category: "pipeline", kind: "stage_stalled",
                        message: "Pipeline stage '\(stage)' made no progress for \(secs) s",
                        metadata: ["stage": stage, "stalledSeconds": "\(secs)"], now: now)
        }
        return newlyStalled.map(\.0)
    }

    // MARK: - Queries & Export

    public func activeAlertCount() -> Int {
        lock.withLock { state.cachedAlertCount }
    }

    public func snapshot(now: Date = Date()) -> DiagnosticsSnapshot {
        lock.withLock {
            let alerts = buildAlertsLocked(now: now)
            state.cachedAlertCount = alerts.count

            let highest = alerts.map(\.severity).max()
            let overall: String
            if highest == .critical {
                overall = "critical"
            } else if highest == .error || highest == .warning {
                overall = "degraded"
            } else {
                overall = "healthy"
            }

            let opStats: [OperationStats] = state.ops.map { key, acc in
                let sorted = acc.samples.sorted()
                return OperationStats(
                    key: key,
                    category: acc.category,
                    operation: acc.operation,
                    count: acc.count,
                    errorCount: acc.errorCount,
                    slowCount: acc.slowCount,
                    avgMs: acc.samples.isEmpty ? 0 : round2(acc.totalMs / Double(acc.count)),
                    p50Ms: round2(percentile(sorted, 0.50)),
                    p95Ms: round2(percentile(sorted, 0.95)),
                    maxMs: round2(acc.maxMs)
                )
            }
            .sorted { lhs, rhs in
                if lhs.p95Ms != rhs.p95Ms { return lhs.p95Ms > rhs.p95Ms }
                return lhs.slowCount > rhs.slowCount
            }

            let cutoff = now.addingTimeInterval(-Self.errorBurstWindowSeconds)
            let clusters: [ErrorCluster] = state.errors.values.map { c in
                let recent = c.recentTimestamps.filter { $0 >= cutoff }.count
                return ErrorCluster(
                    fingerprint: c.fingerprint,
                    category: c.category,
                    kind: c.kind,
                    count: c.count,
                    recent5mCount: recent,
                    firstSeen: c.firstSeen.ISO8601Format(),
                    lastSeen: c.lastSeen.ISO8601Format(),
                    sampleMessage: c.sampleMessage
                )
            }
            .sorted { lhs, rhs in
                if lhs.recent5mCount != rhs.recent5mCount { return lhs.recent5mCount > rhs.recent5mCount }
                return lhs.count > rhs.count
            }

            let totalLookups = state.httpCacheHits + state.httpCacheMisses
            let hitRate = totalLookups > 0 ? Double(state.httpCacheHits) / Double(totalLookups) : 0

            let metrics = DiagnosticsMetrics(
                memoryMB: state.memoryMB,
                peakMemoryMB: state.peakMemoryMB,
                walSizeBytes: state.walSizeBytes,
                databaseSizeBytes: state.databaseSizeBytes,
                httpCacheEntries: state.httpCacheEntries,
                httpCacheBytes: state.httpCacheBytes,
                httpCacheHitRate: round2(hitRate * 100),
                httpCacheCoalesced: state.httpCacheCoalesced,
                uiHitchCount: state.uiHitchCount,
                maxUiHitchMs: round2(state.maxUiHitchMs),
                totalHttpRequests: state.totalHttpRequests,
                httpErrorCount: state.httpErrorCount,
                slowOperationCount: state.slowOperationCount,
                totalErrorEvents: state.totalErrorEvents
            )

            return DiagnosticsSnapshot(
                generatedAt: now.ISO8601Format(),
                uptimeSeconds: max(0, round2(now.timeIntervalSince(state.startedAt))),
                overallStatus: overall,
                activeAlerts: alerts,
                metrics: metrics,
                slowestOperations: Array(opStats.prefix(20)),
                errorClusters: Array(clusters.prefix(20)),
                recentEvents: Array(state.events.suffix(100).reversed()),
                samples: state.samples
            )
        }
    }

    public func exportJSON(pretty: Bool = true) -> Data {
        let enc = JSONEncoder()
        if pretty {
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            enc.outputFormatting = [.sortedKeys]
        }
        return (try? enc.encode(snapshot())) ?? Data("{}".utf8)
    }

    public func resetSession(now: Date = Date()) {
        lock.withLock {
            state = State(startedAt: now)
        }
    }

    /// Blocks until pending JSONL writes have been flushed to disk.
    public func flush() {
        ioQueue.sync {}
    }

    // MARK: - Alert Synthesis

    private func buildAlertsLocked(now: Date) -> [DiagnosticAlert] {
        var alerts: [DiagnosticAlert] = []
        let cutoff = now.addingTimeInterval(-Self.errorBurstWindowSeconds)

        // 1. Error bursts (5+ matching errors in 5 minutes, or 3+ HTTP 5xx).
        for cluster in state.errors.values {
            let recent = cluster.recentTimestamps.filter { $0 >= cutoff }.count
            let isHttp5xx = cluster.category == "http" && cluster.kind == "http_5xx"
            if recent >= 5 || (isHttp5xx && recent >= 3) {
                alerts.append(DiagnosticAlert(
                    id: "burst:\(cluster.fingerprint)",
                    severity: isHttp5xx || recent >= 10 ? .critical : .error,
                    code: "error_burst",
                    title: "Recurring \(cluster.category) error",
                    detail: "\(recent) occurrences in the last 5 min (\(cluster.count) total): \(cluster.sampleMessage)",
                    suggestion: "Inspect the recurring error cluster and Problem Files tab or export diagnostics JSON.",
                    count: recent,
                    lastSeen: cluster.lastSeen.ISO8601Format()
                ))
            }
        }

        // 2. Main-thread UI hitches.
        if state.uiHitchCount >= 5 || state.maxUiHitchMs >= 500 {
            let sev: DiagnosticSeverity = state.maxUiHitchMs >= 1000 ? .error : .warning
            alerts.append(DiagnosticAlert(
                id: "ui_hitches",
                severity: sev,
                code: "ui_hitch",
                title: "UI responsiveness hitches",
                detail: "\(state.uiHitchCount) main-thread stalls detected (max \(Int(state.maxUiHitchMs.rounded())) ms).",
                suggestion: "Check slowest operations and active analysis workers during UI interaction.",
                count: state.uiHitchCount,
                lastSeen: now.ISO8601Format()
            ))
        }

        // 3. Memory pressure & idle memory growth.
        if state.memoryMB >= Self.highMemoryCriticalMB {
            alerts.append(DiagnosticAlert(
                id: "memory_high",
                severity: .critical,
                code: "memory_high",
                title: "Critical memory usage",
                detail: "RSS footprint is \(state.memoryMB) MB (peak \(state.peakMemoryMB) MB).",
                suggestion: "Pause workers or clear HTTP caches; verify CLAP/HTTP cache size.",
                count: state.memoryMB,
                lastSeen: now.ISO8601Format()
            ))
        } else if state.memoryMB >= Self.highMemoryWarningMB {
            alerts.append(DiagnosticAlert(
                id: "memory_high",
                severity: .warning,
                code: "memory_high",
                title: "High memory usage",
                detail: "RSS footprint is \(state.memoryMB) MB (peak \(state.peakMemoryMB) MB).",
                suggestion: "Monitor memory trend or reduce walker concurrency in Settings.",
                count: state.memoryMB,
                lastSeen: now.ISO8601Format()
            ))
        }

        let idleTail = state.samples.suffix(10)
        if idleTail.count >= 10, idleTail.allSatisfy({ $0.activeWorkers == 0 }),
           let first = idleTail.first, let last = idleTail.last,
           last.memoryMB - first.memoryMB > Self.idleMemoryGrowthBytesMB {
            alerts.append(DiagnosticAlert(
                id: "memory_growth",
                severity: .warning,
                code: "memory_growth",
                title: "Idle memory growth detected",
                detail: "Memory grew from \(first.memoryMB) MB to \(last.memoryMB) MB across \(idleTail.count) idle samples.",
                suggestion: "Check HTTP cache retention or export diagnostics for leak investigation.",
                count: last.memoryMB - first.memoryMB,
                lastSeen: last.timestamp
            ))
        }

        // 4. Large WAL file.
        if state.walSizeBytes >= Self.largeWALWarningBytes {
            let mb = Double(state.walSizeBytes) / (1024 * 1024)
            alerts.append(DiagnosticAlert(
                id: "wal_large",
                severity: .warning,
                code: "wal_large",
                title: "Large SQLite WAL file",
                detail: String(format: "analyzer.db-wal is %.1f MB (passive checkpoint recommended).", mb),
                suggestion: "A passive WAL checkpoint runs automatically; verify no external reader holds a long transaction.",
                count: Int(mb.rounded()),
                lastSeen: now.ISO8601Format()
            ))
        }

        // 5. Stalled pipeline stages.
        for st in state.stages.values where st.active && st.stalledSince != nil {
            let idle = Int(now.timeIntervalSince(st.lastProgressAt).rounded())
            alerts.append(DiagnosticAlert(
                id: "stalled:\(st.stage)",
                severity: .warning,
                code: "stage_stalled",
                title: "Pipeline stage stalled: \(st.stage)",
                detail: "No progress reported for \(idle) s while stage is active (at \(st.lastDone)).",
                suggestion: "Check external volume availability, network reachability, or pause and resume the pipeline.",
                count: idle,
                lastSeen: st.lastProgressAt.ISO8601Format()
            ))
        }

        // 6. Elevated HTTP error rate.
        if state.totalHttpRequests >= 20 {
            let rate = Double(state.httpErrorCount) / Double(state.totalHttpRequests)
            if rate >= 0.05 {
                alerts.append(DiagnosticAlert(
                    id: "http_error_rate",
                    severity: rate >= 0.2 ? .critical : .error,
                    code: "http_error_rate",
                    title: "High HTTP 5xx error rate",
                    detail: "\(state.httpErrorCount)/\(state.totalHttpRequests) HTTP requests failed (\(Int((rate * 100).rounded()))%).",
                    suggestion: "Inspect recent HTTP error events and server logs.",
                    count: state.httpErrorCount,
                    lastSeen: now.ISO8601Format()
                ))
            }
        }

        // 7. Repeated slow operations.
        for (key, acc) in state.ops where acc.slowCount >= 5 {
            alerts.append(DiagnosticAlert(
                id: "slow:\(key)",
                severity: .warning,
                code: "repeated_slow_op",
                title: "Repeated slowdown: \(key)",
                detail: "\(acc.slowCount)/\(acc.count) calls exceeded latency threshold (max \(Int(acc.maxMs.rounded())) ms).",
                suggestion: "Check disk I/O contention, WAL size, or reduce parallel worker count.",
                count: acc.slowCount,
                lastSeen: now.ISO8601Format()
            ))
        }

        return alerts.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            return lhs.count > rhs.count
        }
    }

    // MARK: - Normalization & Helpers

    /// Strips user/volume paths, tokens, API keys, and private/Tailscale IPs so error text is safe to share publicly.
    public static func redactForSharing(_ text: String) -> String {
        var s = text
        let patterns: [(String, String)] = [
            (#"/Users/[^/\s:,\)\"]+"#, "/Users/<user>"),
            (#"/Volumes/[^/\s:,\)\"]+"#, "/Volumes/<vol>"),
            (#"(?i)(token|x-plex-token|api_key|apikey|key)=([^&\s]+)"#, "$1=<redacted>"),
            (#"(?i)bearer\s+\S+"#, "Bearer <redacted>"),
            (#"\bsk-[A-Za-z0-9_-]{8,}\b"#, "sk-<redacted>"),
            (#"\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}\b"#, "<private-ip>"),
        ]
        for (pattern, template) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(s.startIndex..<s.endIndex, in: s)
                s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
            }
        }
        return s
    }

    /// Normalizes file paths, UUIDs, ISO timestamps, and numbers so similar errors
    /// collapse into a single cluster fingerprint.
    public static func normalizeFingerprint(_ message: String) -> String {
        var s = message
        let replacements: [(String, String)] = [
            (#"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#, "<uuid>"),
            (#"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z?"#, "<ts>"),
            (#"/(?:Volumes|Users|var|tmp|private)/[^\s:,\)\"]+"#, "<path>"),
            (#"\b\d{2,}\b"#, "<n>"),
        ]
        for (pattern, token) in replacements {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(s.startIndex..<s.endIndex, in: s)
                s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: token)
            }
        }
        return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }

    private func round2(_ v: Double) -> Double {
        (v * 100).rounded() / 100
    }

    // MARK: - Rotated JSONL Persistence

    private func persist(_ event: DiagnosticEvent) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard var encoded = try? enc.encode(event) else { return }
        encoded.append(0x0A)
        let payload = encoded
        let currentURL = currentFileURL
        let rotatedURL = rotatedFileURL
        let maxBytes = maxFileBytes
        let dir = directory

        ioQueue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if self.writeHandle == nil {
                let fd = open(currentURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
                guard fd >= 0 else { return }
                self.writeHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            }
            guard let fh = self.writeHandle else { return }
            try? fh.write(contentsOf: payload)
            if let size = try? fh.offset(), size > UInt64(maxBytes) {
                try? fh.close()
                self.writeHandle = nil
                try? FileManager.default.removeItem(at: rotatedURL)
                try? FileManager.default.moveItem(at: currentURL, to: rotatedURL)
            }
        }
    }

    /// Reads persisted JSONL events from `rotated + current` files for offline CLI diagnostics.
    public static func readPersistedEvents(from directory: URL? = nil, limit: Int = 200) -> [DiagnosticEvent] {
        let dir = directory ?? defaultDirectory()
        let dec = JSONDecoder()
        let files = [
            dir.appendingPathComponent("events.jsonl.1"),
            dir.appendingPathComponent("events.jsonl"),
        ]
        var parsed: [DiagnosticEvent] = []
        for url in files {
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
                if let event = try? dec.decode(DiagnosticEvent.self, from: Data(line.utf8)) {
                    parsed.append(event)
                }
            }
        }
        return Array(parsed.suffix(max(0, limit)))
    }
}
