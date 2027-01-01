import AudioAnalysis
import CLAPEngine
#if canImport(Darwin)
import Darwin   // malloc_zone_pressure_relief
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(os)
import os
#endif

public struct AnalyzeProgress: Sendable {
    /// Files looked at, including the ones that needed nothing. The only number that moves in a round over a
    /// library that is already analysed.
    public var scanned: Int
    public var done: Int
    /// An estimate of all the songs this round has to do, once the files have been counted; until then the ones found.
    public var total: Int
    public var failed: Int
    public var rate: Double        // files/sec
    /// 0 = not known yet.
    public var etaSeconds: Double
}

/// Walks a music directory, analyzes new/changed files concurrently, stores
/// results. Resumable (skips files already analyzed by path+mtime).
public final class LibraryWalker {
    public static let audioExtensions: Set<String> = ["flac", "m4a", "mp3", "wav", "aiff", "aif", "alac", "aac"]

    private let store: FeatureStore
    private let concurrency: Int
    private let clap: CLAPModel?
    private let excerptSeconds: Double
    private let sampleRate: Double
    private let minBpm: Double
    private let maxBpm: Double
    private let priorBpm: Double
    private let cancelled = AtomicFlag(false)

    /// Default concurrency is low (3): the library typically lives on a slow
    /// external HDD where many parallel reads thrash the disk (seek contention)
    /// and *reduce* throughput. Raise it only for fast (SSD/local) storage.
    /// Pass a loaded `clap` to compute sonic embeddings during the walk.
    /// `excerptSeconds`/`sampleRate` control the analysed window (less I/O on slow
    /// drives) vs precision; `minBpm`/`maxBpm`/`priorBpm` tune tempo detection —
    /// all user-tunable and take effect on the next (re-)analysis.
    public init(store: FeatureStore, concurrency: Int = 3, clap: CLAPModel? = nil,
                excerptSeconds: Double = 120, sampleRate: Double = 22050,
                minBpm: Double = 60, maxBpm: Double = 200, priorBpm: Double = 120) {
        self.store = store
        self.concurrency = max(1, concurrency)
        self.clap = clap
        self.excerptSeconds = max(0, excerptSeconds)
        self.sampleRate = sampleRate > 0 ? sampleRate : 22050
        self.minBpm = minBpm
        self.maxBpm = maxBpm
        self.priorBpm = priorBpm
    }

    enum Mode: Sendable, Equatable { case full, embeddingOnly }

    /// What the walk should do with one file. `skip` is the hot case — most of a
    /// 55k library is already analysed on any given pass.
    enum Decision: Sendable, Equatable { case skip, analyze(Mode) }

    /// The walk's per-file decision, given the row that currently holds this
    /// file's `match_key` (nil = no such row). Pure, so every branch is testable
    /// without audio fixtures — this is where the 2026-07-17 stagnation lived.
    ///
    /// The row is looked up by match_key, NOT by path: two files can share one
    /// key (quality variants, live vs studio, album + compilation), and they
    /// share the single row that key owns. Deciding per path made each file miss
    /// the other's row, re-analyse, and overwrite it — forever, at zero net
    /// progress. Consequence by design: of two such twins only one is analysed;
    /// the app joins on match_key anyway and can only ever use one feature set.
    static func decide(row: (model: String?, filePath: String?, fileMtime: Double)?,
                       path: String, mtime: Double, currentModel: String?) -> Decision {
        guard let row else { return .analyze(.full) }        // never seen this track
        // markAllForReanalysis parks a negative mtime as an explicit "redo in full".
        if row.fileMtime < 0 { return .analyze(.full) }
        // Only the OWNING file's edits matter; a twin's differing mtime is not a change.
        if row.filePath == path && abs(row.fileMtime - mtime) >= 0.5 { return .analyze(.full) }
        // No CLAP loaded ⇒ scalars are all we could add, and they are already there.
        guard let currentModel else { return .skip }
        return row.model == currentModel ? .skip : .analyze(.embeddingOnly)
    }

    /// A known track found at another path while the row's own file is gone: the file was moved or renamed (Beets
    /// does this to whole albums). The row must follow it, or every later pass that reads audio (KeyBackfill,
    /// LoudnessBackfill) fails on the dead path. A twin whose file still exists keeps the row — see `decide`.
    static func isMoved(row: (model: String?, filePath: String?, fileMtime: Double)?, path: String,
                        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        guard let row, row.fileMtime >= 0, let old = row.filePath, !old.isEmpty, old != path,
              !old.hasPrefix(FeatureStore.previewPathPrefix) else { return false }
        return !fileExists(old)
    }

    /// How many songs this round still has to do. `known` are the files that needed nothing when it started. Neither
    /// bound is exact (rows of files that are gone, two files of one song), so the smaller one counts.
    static func remaining(files: Int, scanned: Int, known: Int, processed: Int, discovered: Int) -> Int {
        let busy = max(0, discovered - processed)
        return max(busy, min(files - scanned + busy, files - known - processed))
    }

    /// The first few songs say little about the speed: then there is no estimate yet (0).
    static func etaSeconds(left: Int?, processed: Int, rate: Double) -> Double {
        guard let left, processed >= 10, rate > 0 else { return 0 }
        return Double(left) / rate
    }

    /// Nil when `stopped` said so halfway.
    static func countAudioFiles(in musicDir: String, stopped: () -> Bool) -> Int? {
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: musicDir),
                                                      includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles]) else { return nil }
        var found = 0, more = true
        while more {
            if stopped() { return nil }
            more = autoreleasepool {
                for _ in 0..<500 {
                    guard let url = en.nextObject() as? URL else { return false }
                    if isAudioFile(url) { found += 1 }
                }
                return true
            }
        }
        return found
    }

    private enum WalkResult: Sendable {
        case full(TrackFeatureRow)
        case embeddingOnly(matchKey: String, embedding: [Float], model: String, moods: String?, attributes: String?)
        case failed(String, mtime: Double, reason: String)
    }

    /// What the walk does with the next entry of the folder tree.
    private enum Step {
        case end, driveGone, notAudio, skip
        case analyze(URL, mtime: Double, mode: Mode, meta: TrackMetadata, key: String)
    }

    public func cancel() { cancelled.set(true) }

    /// Streams the directory walk: discovers and analyzes files as it goes, so
    /// analysis starts immediately and overlaps the (slow) enumeration. Returns
    /// (analyzed, failed). `total` in progress is the running discovered count.
    @discardableResult
    public func run(musicDir: String, onProgress: @escaping @Sendable (AnalyzeProgress) -> Void) async -> (analyzed: Int, failed: Int) {
        cancelled.set(false)
        let iso = ISO8601DateFormatter()
        var firstWork: Date?
        var lastReport = Date.distantPast
        var scanned = 0, done = 0, failed = 0, discovered = 0, relinked = 0

        guard let en = FileManager.default.enumerator(
            at: URL(fileURLWithPath: musicDir),
            includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return (0, 0) }

        let currentModel = clap?.modelVersion
        // The walk finds its files as it goes, so the number that is left comes from a count that runs beside it. It
        // starts with the first song that needs work: a round that finds nothing new never reads the folder twice.
        let known = store.settledFileCount(currentModel: currentModel)
        let files = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let ended = AtomicFlag(false), stop = cancelled
        defer { ended.set(true) }
        // Local copies (avoid self-capture in the @Sendable task closures).
        let excerpt = excerptSeconds, sr = sampleRate
        let bpmLo = minBpm, bpmHi = maxBpm, bpmPrior = priorBpm
        await withTaskGroup(of: WalkResult.self) { group in
            var inFlight = 0
            // Buffer analyzed rows and persist in one transaction per chunk instead
            // of one per track (far fewer WAL commits). Resumable, so the small
            // unflushed tail on a crash is simply re-analyzed next run.
            var pendingFull: [TrackFeatureRow] = []
            func flush() {
                guard !pendingFull.isEmpty else { return }
                AnalyzerIssues.shared.write("\(pendingFull.count) analyses") { try store.upsertBatch(pendingFull) }
                pendingFull.removeAll(keepingCapacity: true)
            }
            func reportProgress(force: Bool = false) {
                let now = Date()
                guard force || now.timeIntervalSince(lastReport) >= 0.25 else { return }
                lastReport = now
                let processed = done + failed
                let rate = firstWork.map { Double(processed) / max(0.001, now.timeIntervalSince($0)) } ?? 0
                let left = files.withLock { $0 }.map {
                    Self.remaining(files: $0, scanned: scanned, known: known, processed: processed, discovered: discovered)
                }
                onProgress(AnalyzeProgress(
                    scanned: scanned, done: done, total: left.map { processed + $0 } ?? max(discovered, processed), failed: failed, rate: rate,
                    etaSeconds: Self.etaSeconds(left: left, processed: processed, rate: rate)
                ))
            }
            func drainOne() async {
                guard let result = await group.next() else { return }
                inFlight -= 1
                switch result {
                case .full(let row):
                    pendingFull.append(row); done += 1
                    if pendingFull.count >= 64 { flush() }
                case .embeddingOnly(let key, let e, let mv, let mo, let at):
                    AnalyzerIssues.shared.write("klankvector \(key)") {
                        try store.setEmbedding(matchKey: key, embedding: e, model: mv, moods: mo, attributes: at)
                    }
                    done += 1
                case .failed(let path, let mtime, let reason):
                    failed += 1
                    AnalyzerIssues.shared.record("analysis", "failed (\(reason)): \(path)")
                    // Not when the drive or the file is gone: that says nothing about the audio.
                    if !MusicVolume.isMissing(for: path), FileManager.default.fileExists(atPath: path) {
                        AnalyzerIssues.shared.write("unreadable file \(path)") {
                            try store.markUnreadable(path: path, mtime: mtime, at: iso.string(from: Date()), reason: reason)
                        }
                    }
                }
                reportProgress()
            }

            /// Looks at the next file. Everything here is synchronous, so it can and must run in an autorelease pool:
            /// reading tags pulls the embedded artwork into memory, and this task has no run loop that drains it. A
            /// round that read the tags of 12,000 files held 4.5 GB.
            func nextStep() -> Step {
                guard let url = en.nextObject() as? URL else { return .end }
                if MusicVolume.isMissing(for: musicDir) { return .driveGone }
                guard Self.isAudioFile(url), let mtime = Self.mtime(url) else { return .notAudio }

                // Fast path: this exact file, unchanged, already carries the current
                // model — skip without paying a tag read. A miss here says nothing
                // (a colliding twin holds the row); the match_key check below decides.
                if let currentModel {
                    let byPath = store.rowState(path: url.path, mtime: mtime)
                    if byPath.exists && byPath.model == currentModel { return .skip }
                } else if store.isAnalyzed(path: url.path, mtime: mtime) {
                    return .skip
                }

                if store.isKnownTwin(path: url.path, mtime: mtime, currentModel: currentModel) { return .skip }
                if store.isUnreadable(path: url.path, mtime: mtime) { return .skip }

                // Decide on the STORAGE key, so the skip-check and the upsert agree
                // (see FeatureStore.rowState(matchKey:)): reading tags costs a few ms,
                // re-analysing a whole track costs seconds.
                let meta = MetadataReader.read(url: url)
                let key = TrackIdentity.matchKey(artist: meta.artist, album: meta.album, title: meta.title)
                let row = store.rowState(matchKey: key)
                if Self.isMoved(row: row, path: url.path) {
                    do { try store.relink(matchKey: key, path: url.path, mtime: mtime); relinked += 1 } catch { AnalyzerIssues.shared.record("write", "new path \(url.path): \(error)") }
                }
                guard case .analyze(let mode) = Self.decide(row: row,
                                                            path: url.path, mtime: mtime,
                                                            currentModel: currentModel) else {
                    if let owner = row?.filePath, owner != url.path {
                        AnalyzerIssues.shared.write("twin \(url.path)") {
                            try store.markKnownTwin(path: url.path, mtime: mtime, matchKey: key)
                        }
                    }
                    return .skip
                }
                return .analyze(url, mtime: mtime, mode: mode, meta: meta, key: key)
            }

            walk: while !cancelled.get() {
                let step = autoreleasepool { nextStep() }
                switch step {
                case .end:
                    break walk
                case .driveGone:
                    AnalyzerIssues.shared.record("volume", "music drive not mounted, analysis stopped")
                    break walk
                case .notAudio:
                    continue
                case .skip:
                    scanned += 1
                    if scanned.isMultiple(of: 64) { reportProgress(); await Task.yield() }
                    continue
                case .analyze(let url, let mtime, let mode, let meta, let key):
                    scanned += 1
                    discovered += 1
                    if firstWork == nil {
                        firstWork = Date()
                        Task.detached(priority: .utility) {
                            let n = Self.countAudioFiles(in: musicDir) { ended.get() || stop.get() }
                            files.withLock { $0 = n }
                        }
                    }
                    let clap = self.clap
                    group.addTask {
                        await FilePrefetch.load(url.path)
                        return Self.process(url, mtime: mtime, mode: mode, meta: meta, matchKey: key,
                                            clap: clap, excerptSeconds: excerpt, sampleRate: sr,
                                            minBpm: bpmLo, maxBpm: bpmHi, priorBpm: bpmPrior, isoFormatter: iso)
                    }
                    inFlight += 1
                    while inFlight >= concurrency { await drainOne() }
                }
            }
            while inFlight > 0 { await drainOne() }
            flush()   // persist the tail (also covers the cancel path)
            reportProgress(force: true)
            if !MusicVolume.isMissing(for: musicDir) {
                AnalyzerIssues.shared.write("lijst met onleesbare bestanden") { try store.pruneUnreadable() }
                AnalyzerIssues.shared.write("lijst met dubbele paden") { try store.pruneKnownTwins() }
            }
            group.cancelAll()
        }
        // A walk allocates/frees a lot of transient audio + CoreML memory; libmalloc
        // keeps those freed pages on its per-zone free lists (they show up as
        // "MALLOC_SMALL (empty)" resident-dirty in vmmap) rather than returning them
        // to the OS until real memory pressure hits. The server is idle once a walk
        // ends, so hand them back now — stops idle RSS from ratcheting up to each
        // walk's allocation peak. goal 0 = release as much as possible.
        #if canImport(Darwin)
        let freedMB = malloc_zone_pressure_relief(nil, 0) / 1_048_576
        if relinked > 0 { NSLog("[walker] \(relinked) moved files relinked to their new path") }
        NSLog("[walker] walk done — pressure relief returned \(freedMB) MB to the OS")
        #else
        if relinked > 0 { NSLog("[walker] \(relinked) moved files relinked to their new path") }
        NSLog("[walker] walk done")
        #endif
        return (done, failed)
    }

    private static func process(_ url: URL, mtime: Double, mode: Mode,
                                meta: TrackMetadata, matchKey: String,
                                clap: CLAPModel?, excerptSeconds: Double, sampleRate: Double,
                                minBpm: Double, maxBpm: Double, priorBpm: Double,
                                isoFormatter: ISO8601DateFormatter) -> WalkResult {
        // Runs on a TaskGroup worker thread with no run loop, so ObjC autoreleased
        // objects (AVAudioFile/AVAudioPCMBuffer decode buffers, metadata reads,
        // CoreML outputs) have no drain point without this pool — they would
        // accumulate for the whole walk. Draining per file bounds the footprint to
        // one in-flight track. (CLAP's per-window pool nests inside this one.)
        return autoreleasepool {
        let t0 = ContinuousClock.now
        func recordTrackTiming(isError: Bool) {
            let d = t0.duration(to: .now)
            let ms = Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
            AnalyzerDiagnostics.shared.recordDuration(category: "audio", operation: "analyze_track", durationMs: ms, isError: isError)
        }
        switch mode {
        case .embeddingOnly:
            // Scalars already stored — only (re)compute the embedding. On failure
            // the row keeps the vector it has; `markUnreadable` makes sure that a
            // file that can never be embedded isn't retried every run.
            guard let clap else {
                recordTrackTiming(isError: true)
                return .failed(url.path, mtime: mtime, reason: "CLAP model not loaded")
            }
            do {
                let emb = try clap.embed(url: url)
                recordTrackTiming(isError: false)
                return .embeddingOnly(matchKey: matchKey, embedding: emb,
                                      model: clap.modelVersion,
                                      moods: encodeFloatMap(clap.moods(forEmbedding: emb)),
                                      attributes: encodeFloatMap(clap.attributes(forEmbedding: emb)))
            } catch {
                recordTrackTiming(isError: true)
                AnalyzerDiagnostics.shared.recordEvent(
                    severity: .warning, category: "audio", kind: "embed_failed",
                    message: "CLAP embed failed for \(url.lastPathComponent): \(error.localizedDescription)"
                )
                return .failed(url.path, mtime: mtime, reason: "CLAP embed: \(error.localizedDescription)")
            }
        case .full:
            guard !matchKey.replacingOccurrences(of: "\u{1f}", with: "").isEmpty else {
                recordTrackTiming(isError: true)
                return .failed(url.path, mtime: mtime, reason: "empty track identity key")
            }
            let f: AudioFeatures
            do {
                f = try AudioAnalyzer.analyze(url: url, sampleRate: sampleRate,
                                              excerptSeconds: excerptSeconds,
                                              minBpm: minBpm, maxBpm: maxBpm, priorBpm: priorBpm,
                                              clap: clap)
            } catch {
                recordTrackTiming(isError: true)
                return .failed(url.path, mtime: mtime, reason: error.localizedDescription)
            }
            recordTrackTiming(isError: false)
            return .full(TrackFeatureRow(
                matchKey: matchKey, artist: meta.artist, title: meta.title, album: meta.album, year: meta.year,
                filePath: url.path, fileMtime: mtime,
                bpm: f.bpm, bpmConfidence: f.bpmConfidence, keyRoot: f.keyRoot, keyMode: f.keyMode,
                camelot: f.camelot, energy: f.energy, duration: f.durationSec,
                tags: nil, analyzedAt: isoFormatter.string(from: Date()), loudness: f.loudness,
                embedding: f.embedding.isEmpty ? nil : f.embedding,
                // Stamp the current model version whenever CLAP ran (even on a
                // failed embed) so the file isn't re-tried every walk; nil when
                // CLAP is disabled so enabling it later triggers an embed pass.
                embeddingModel: clap.map { $0.modelVersion },
                moods: f.moods.isEmpty ? nil : encodeFloatMap(f.moods),
                attributes: f.attributes.isEmpty ? nil : encodeFloatMap(f.attributes),
                // Hard identity from the same tag read that produced the names
                // above — free here, and it means a freshly analysed row never
                // needs the identity backfill.
                isrc: meta.isrc, recordingMBID: meta.recordingMBID,
                releaseTrackMBID: meta.releaseTrackMBID,
                albumMBID: meta.albumMBID, artistMBID: meta.artistMBID,
                keyConfidence: f.keyConfidence, keyModel: KeyAnalyzer.model
            ))
        }
        }
    }

    private static func encodeFloatMap(_ m: [String: Float]) -> String? {
        guard !m.isEmpty, let data = try? JSONEncoder().encode(m) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Backfill attributes for rows that already have an embedding but no
    /// attributes — derived from the STORED vector, no audio re-read. Lets an
    /// existing analyzed library gain the new axes without a full re-scan.
    /// Returns the number of rows updated.
    @discardableResult
    public func backfillAttributes(batch: Int = 200,
                                   onProgress: (@Sendable (Int) -> Void)? = nil) async -> Int {
        guard let clap else { return 0 }
        cancelled.set(false)
        var total = 0
        var lastReport = Date.distantPast
        while !cancelled.get() {
            let rows = store.attributeBackfillRows(limit: batch)
            if rows.isEmpty { break }
            var writes: [(path: String, mtime: Double, attributes: String)] = []
            writes.reserveCapacity(rows.count)
            for r in rows {
                // Storing "{}" when probes are unavailable marks the row done so it
                // isn't re-selected (avoids an infinite loop).
                let json = Self.encodeFloatMap(clap.attributes(forEmbedding: r.embedding)) ?? "{}"
                writes.append((r.path, r.mtime, json))
                total += 1
            }
            AnalyzerIssues.shared.write("\(writes.count) attributen") { try store.setAttributesBatch(writes) }
            let now = Date()
            if now.timeIntervalSince(lastReport) >= 0.25 {
                lastReport = now
                onProgress?(total)
            }
        }
        onProgress?(total)
        return total
    }

    /// Re-derive attributes for rows whose JSON lacks `key` — the migration path
    /// when a NEW axis ships (e.g. `arousal`). Recomputes ALL axes from the stored
    /// embedding (no audio re-read) so the new one is filled without a re-scan.
    /// Skips a row only when the fresh probe STILL lacks the key (probes
    /// unavailable) — writing the current map anyway so it isn't re-selected.
    @discardableResult
    public func refreshAttributes(missingKey key: String, batch: Int = 500,
                                  onProgress: (@Sendable (Int) -> Void)? = nil) async -> Int {
        guard let clap else { return 0 }
        cancelled.set(false)
        var total = 0
        var lastReport = Date.distantPast
        var cursor: Int64 = 0
        let maxRowid = store.maxRowid()
        while !cancelled.get() {
            let rows = store.attributeRefreshRows(missingKey: key, afterRowid: cursor, limit: batch)
            if rows.isEmpty { break }
            cursor = rows.last!.rowid   // advance PAST this batch — O(n) overall
            // Compute all attributes, then commit the batch in ONE transaction.
            var writes: [(path: String, mtime: Double, attributes: String)] = []
            writes.reserveCapacity(rows.count)
            for r in rows {
                let map = clap.attributes(forEmbedding: r.embedding)
                // Probes unavailable → the key won't appear; skip (once the text
                // model is loaded the key is always present).
                guard map[key] != nil, let json = Self.encodeFloatMap(map) else { continue }
                writes.append((r.path, r.mtime, json))
            }
            if !writes.isEmpty {
                AnalyzerIssues.shared.write("\(writes.count) attributen (\(key))") { try store.setAttributesBatch(writes) }
                total += writes.count
                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.25 {
                    lastReport = now
                    onProgress?(total)
                }
            }
            if cursor >= maxRowid { break }
        }
        onProgress?(total)
        return total
    }

    /// An audio extension on something that is not a folder: an album called "Flux Pavilion - .Wav" is a folder.
    static func isAudioFile(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension.lowercased())
            && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
    }

    public static func mtime(_ url: URL) -> Double? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970
    }

    public static func findAudioFiles(_ root: URL) -> [URL] {
        var result: [URL] = []
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles]) else { return [] }
        for case let url as URL in en where isAudioFile(url) {
            result.append(url)
        }
        return result
    }
}
