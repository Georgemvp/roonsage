import AnalyzerCore
import AudioAnalysis
import CLAPEngine
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

func option(_ name: String) -> String? {
    let a = CommandLine.arguments
    if let i = a.firstIndex(of: name), i + 1 < a.count { return a[i + 1] }
    return nil
}

let args = CommandLine.arguments
let command = args.count >= 2 ? args[1] : ""

switch command {
case "analyze":
    guard args.count >= 3 else {
        print("usage: roonsage-analyzer analyze <musicdir> [--db <path>] [--workers N]"); exit(1)
    }
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    let workers = option("--workers").flatMap { Int($0) } ?? max(2, ProcessInfo.processInfo.activeProcessorCount - 1)
    let clap = args.contains("--no-clap") ? nil : CLAPModel.load()
    print("Analyzing \(args[2]) with \(workers) workers (resumable)…")
    print(clap == nil ? "  CLAP embeddings: off (scalar-only)" : "  CLAP embeddings: on (\(clap!.modelVersion))")
    let (ok, failed) = await LibraryWalker(store: store, concurrency: workers, clap: clap).run(musicDir: args[2]) { p in
        let finished = p.done + p.failed
        if finished > 0, finished % 50 == 0 {
            print(String(format: "  %d/%d (%.1f/s, ETA %.0fs, %d failed)", finished, p.total, p.rate, p.etaSeconds, p.failed))
        } else if p.scanned % 6400 == 0 {
            print("  \(p.scanned) files checked")
        }
    }
    print("Done. \(ok) analyzed, \(failed) failed. Store holds \(store.count()) tracks.")

case "tag":
    // Zero-shot CLAP tagging against the fixed vocabulary (audio-grounded).
    // Replaces the Ollama metadata-guessing tagger. Resumable via tags_model.
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    guard let clap = CLAPModel.load(), clap.canEmbedText else {
        print("CLAP model (with text tower) required for tagging — not found."); exit(1)
    }
    print("Tagging \(store.embeddedCount()) embedded tracks against \(ClapTagVocabulary.terms.count) vocabulary terms (\(ClapTagVocabulary.version))…")
    await ClapTagger(store: store, clap: clap).run { p in
        if p.tagged % 2000 == 0 { print("  \(p.tagged)/\(p.total)") }
    }
    print("Tagging done: \(store.clapTaggedCount(version: ClapTagVocabulary.version))/\(store.count()).")

case "enrich":
    // Album-level MusicBrainz genre enrichment + genre hierarchy. Rate-limited
    // (~1 req/s) and resumable, so it's safe to re-run / interrupt.
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    let client = option("--user-agent").map { MusicBrainzClient(userAgent: $0) } ?? MusicBrainzClient.shared
    print("Enriching \(store.count()) tracks with MusicBrainz genres (resumable)…")
    await GenreEnricher(store: store, client: client).run { p in
        if (p.albums % 25 == 0) || (p.checked % 100 == 0) {
            print("  \(p.albums) albums, \(p.enriched)/\(p.checked) tracks with genres (\(p.total) total)")
        }
    }
    print("Enrichment done: \(store.mbEnrichedCount())/\(store.count()) tracks, \(store.taxonomyCount()) genres in taxonomy.")

case "import-dataset":
    // Offline identity import from a distilled MusicMoveArr sidecar (metadata.db,
    // built by native/scripts/distill-datasets.sh). Resumable in both passes.
    guard let sidecarPath = option("--sidecar") else {
        print("usage: roonsage-analyzer import-dataset --sidecar <metadata.db> [--db <path>]"); exit(1)
    }
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    print("Importing dataset identity from \(sidecarPath) (resumable)…")
    let importer = try DatasetImporter(store: store, sidecarPath: sidecarPath)
    try await importer.run { p in
        if p.keyed % 50_000 == 0 || p.checked % 2_000 == 0 {
            print("  keyed \(p.keyed) sidecar rows, matched \(p.matched)/\(p.checked) tracks (\(p.total) total)")
        }
    }
    print("Dataset import done: \(store.isrcCount()) tracks with ISRC, \(store.datasetCheckedCount())/\(store.count()) checked.")

case "serve":
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    let port = UInt16(option("--port") ?? "5766") ?? 5766
    let clap = args.contains("--no-clap") ? nil : CLAPModel.load()
    // No Keychain access in the CLI — read the shared token from the environment.
    // Unset → server runs open (it warns at start); set it to gate the corpus.
    let shareToken = ProcessInfo.processInfo.environment["ROONSAGE_SHARE_TOKEN"]
    let server = HTTPServer(port: port, store: store, clap: clap, token: shareToken)
    try server.start()
    print("Serving \(store.count()) tracks on http://0.0.0.0:\(port)/features  (Ctrl-C to stop)")
    print(clap?.canEmbedText == true ? "  text search: /text-embed enabled" : "  text search: disabled (no CLAP)")
    while true { try await Task.sleep(nanoseconds: 3_600_000_000_000) }

case "stats":
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    let s = store.stats()
    let mb = Double(s.databaseSizeBytes) / (1024.0 * 1024.0)
    print(String(format: """
    tracks:         %d
    embeddings:     %d (v3: %d)
    tags:           %d (CLAP: %d)
    loudness:       %d
    current key:    %d
    MB genres:      %d
    Deezer genres:  %d
    popularity:     %d
    hard identity:  %d (ISRC: %d)
    lyrics:         %d / %d checked
    unreadable:     %d
    database size:  %.1f MB
    integrity:      %@
    """, s.total, s.embedded, s.clapV3, s.tagged, s.clapTagged, s.loudness,
         s.currentKey, s.mbGenres, s.deezerGenres, s.popularity,
         s.hardIdentity, s.isrc, s.lyricsFound, s.lyricsChecked,
         s.unreadableCount, mb, store.verifyIntegrity()))

case "issues", "unreadable":
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    if args.contains("--clear") {
        try store.clearAllUnreadable()
        print("Cleared all unreadable file records.")
    } else {
        let items = store.unreadableFiles(limit: option("--limit").flatMap(Int.init) ?? 500)
        if items.isEmpty {
            print("No unreadable files recorded.")
        } else {
            for item in items {
                let errSuffix = item.lastError.map { "  (\($0))" } ?? ""
                print("[\(item.attempts)x] \(item.lastAt)  \(item.path)\(errSuffix)")
            }
            print("Total: \(items.count)")
        }
    }

case "diagnostics":
    let baseURL = (option("--url") ?? "http://127.0.0.1:5766").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let exportPath = option("--export")
    let tailLimit = option("--tail").flatMap(Int.init) ?? 20
    var fetchedData: Data?
    if let url = URL(string: "\(baseURL)/diagnostics") {
        var req = URLRequest(url: url)
        req.timeoutInterval = 3
        if let token = ProcessInfo.processInfo.environment["ROONSAGE_SHARE_TOKEN"], !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: HTTPServer.tokenHeader)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: cfg)
        if let (data, resp) = try? await session.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200 {
            fetchedData = data
        }
    }
    if let data = fetchedData {
        if let exportPath {
            try data.write(to: URL(fileURLWithPath: exportPath), options: .atomic)
            print("Diagnostics JSON exported to: \(exportPath)")
        }
        if let snap = try? JSONDecoder().decode(DiagnosticsSnapshot.self, from: data) {
            print("status:         \(snap.overallStatus)  (uptime \(Int(snap.uptimeSeconds))s)")
            print("memory:         \(snap.metrics.memoryMB) MB (peak \(snap.metrics.peakMemoryMB) MB)")
            print("WAL / DB:       \(String(format: "%.1f MB", Double(snap.metrics.walSizeBytes) / 1_048_576)) / \(String(format: "%.1f MB", Double(snap.metrics.databaseSizeBytes) / 1_048_576))")
            print("HTTP cache:     \(snap.metrics.httpCacheEntries) entries, \(String(format: "%.0f%%", snap.metrics.httpCacheHitRate)) hit rate, \(snap.metrics.httpCacheCoalesced) coalesced")
            print("UI hitches:     \(snap.metrics.uiHitchCount) (max \(Int(snap.metrics.maxUiHitchMs)) ms)")
            print("HTTP requests:  \(snap.metrics.totalHttpRequests) (5xx: \(snap.metrics.httpErrorCount), slow ops: \(snap.metrics.slowOperationCount))")
            if !snap.activeAlerts.isEmpty {
                print("\nActive alerts (\(snap.activeAlerts.count)):")
                for a in snap.activeAlerts {
                    print("  [\(a.severity.rawValue.uppercased())] \(a.title) (x\(a.count)) — \(a.detail)")
                }
            }
            if !snap.slowestOperations.isEmpty {
                print("\nSlowest operations:")
                for op in snap.slowestOperations.prefix(10) {
                    print(String(format: "  %-32s n=%-4d p50=%5.0fms p95=%5.0fms max=%5.0fms slow=%d",
                                 (op.key as NSString).utf8String!, op.count, op.p50Ms, op.p95Ms, op.maxMs, op.slowCount))
                }
            }
            if !snap.errorClusters.isEmpty {
                print("\nRecurring errors:")
                for c in snap.errorClusters.prefix(10) {
                    print("  [\(c.category)] x\(c.count) (5m: \(c.recent5mCount)) — \(c.sampleMessage)")
                }
            }
            let shown = snap.recentEvents.prefix(max(0, tailLimit))
            if !shown.isEmpty {
                print("\nRecent events (\(shown.count)):")
                for e in shown {
                    let dur = e.durationMs.map { String(format: " [%.0f ms]", $0) } ?? ""
                    print("  \(e.timestamp) [\(e.severity.rawValue.uppercased())] [\(e.category)]\(dur) \(e.message)")
                }
            }
        } else {
            print(String(bytes: data, encoding: .utf8) ?? "")
        }
    } else {
        print("Live server unreachable at \(baseURL)/diagnostics — reading persisted events…")
        let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
        let walMB = Double(store.walSizeBytes()) / 1_048_576
        print("DB integrity:   \(store.verifyIntegrity())")
        print(String(format: "DB WAL size:    %.1f MB", walMB))
        let events = AnalyzerDiagnostics.readPersistedEvents(limit: tailLimit)
        if let exportPath {
            let out = try JSONEncoder().encode(events)
            try out.write(to: URL(fileURLWithPath: exportPath), options: .atomic)
            print("Persisted events exported to: \(exportPath)")
        }
        if events.isEmpty {
            print("No persisted diagnostic events found.")
        } else {
            print("\nPersisted events (\(events.count)):")
            for e in events {
                let dur = e.durationMs.map { String(format: " [%.0f ms]", $0) } ?? ""
                print("  \(e.timestamp) [\(e.severity.rawValue.uppercased())] [\(e.category)]\(dur) \(e.message)")
            }
        }
    }

case "backup":
    guard args.count >= 3 else {
        print("usage: roonsage-analyzer backup <dest.db> [--db <path>]"); exit(1)
    }
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    let dest = args[2]
    try store.backup(toPath: dest)
    try FeatureStore.verify(path: dest)
    print("Backup created and verified: \(dest)")

case "vacuum":
    let store = try FeatureStore(path: option("--db") ?? FeatureStore.defaultPath())
    try store.vacuum()
    print("Database vacuumed. Size: \(String(format: "%.1f MB", Double(store.databaseSizeBytes()) / (1024.0 * 1024.0)))")

case "matchcheck":
    // Measure analyzer↔library match rate on the real DBs (E1 proof).
    guard let lib = option("--library") else {
        print("usage: roonsage-analyzer matchcheck --library <library.db> [--db <analyzer.db>]"); exit(1)
    }
    let featureDB = option("--db") ?? FeatureStore.defaultPath()
    print(try MatchChecker.run(libraryDB: lib, featureDB: featureDB))

case "validate":
    // Measure analyzer accuracy against a reference CSV (artist,title,bpm,camelot).
    guard args.count >= 3, let ref = option("--reference") else {
        print("usage: roonsage-analyzer validate <musicdir> --reference <csv> [--limit N]"); exit(1)
    }
    guard let csv = try? String(contentsOfFile: ref, encoding: .utf8) else {
        print("Could not read reference CSV at \(ref)"); exit(1)
    }
    let reference = AccuracyValidator.parseReferenceCSV(csv)
    print("Reference: \(reference.count) labelled tracks. Scanning \(args[2])…")
    let limit = option("--limit").flatMap { Int($0) }
    let exts: Set<String> = ["flac", "mp3", "m4a", "mp4", "aac", "ogg", "opus", "wav", "aiff", "aif"]
    var report = AccuracyValidator.Report()
    let en = FileManager.default.enumerator(at: URL(fileURLWithPath: args[2]),
                                            includingPropertiesForKeys: nil)
    while let any = en?.nextObject() {
        guard let url = any as? URL, exts.contains(url.pathExtension.lowercased()) else { continue }
        let meta = MetadataReader.read(url: url)
        let key = TrackIdentity.matchKey(artist: meta.artist, album: nil, title: meta.title)
        guard let refRow = reference[key] else { continue }
        guard let f = try? AudioAnalyzer.analyze(url: url) else { continue }
        report.add(analyzedBPM: f.bpm, refBPM: refRow.bpm,
                   analyzedCamelot: f.camelot, refCamelot: refRow.camelot)
        if report.compared % 25 == 0 { print("  compared \(report.compared)…") }
        if let limit, report.compared >= limit { break }
    }
    print("\n" + report.formatted())

case "key":
    // Key estimate + the 36-bin pitch profile as JSON lines, for checking the Swift estimator against the
    // key-lab prototype (native/scripts/key-lab/). `--max-seconds` matches the prototype's cap.
    guard args.count >= 3 else { print("usage: roonsage-analyzer key <audiofile> … [--max-seconds 360]"); exit(1) }
    let maxSeconds = option("--max-seconds").flatMap { Double($0) } ?? 0
    var skipNext = false
    for path in args.dropFirst(2) {
        if skipNext { skipNext = false; continue }
        if path == "--max-seconds" { skipNext = true; continue }
        var out: [String: Any] = ["path": path]
        if let audio = try? AudioDecoder.decode(url: URL(fileURLWithPath: path), targetSampleRate: 22050,
                                                maxSeconds: maxSeconds, startFraction: 0) {
            let e = KeyAnalyzer.estimate(audio.samples, sampleRate: audio.sampleRate)
            out["camelot"] = Camelot.code(rootIndex: e.rootIndex, mode: e.mode)
            out["root"] = e.rootIndex
            out["mode"] = e.mode
            out["confidence"] = e.confidence
            out["profile"] = KeyAnalyzer.pitchProfile(audio.samples, sampleRate: audio.sampleRate)
        } else {
            out["error"] = "decode failed"
        }
        if let data = try? JSONSerialization.data(withJSONObject: out), let line = String(bytes: data, encoding: .utf8) {
            print(line)
        }
    }

case "", "help", "-h", "--help":
    print("""
    usage: roonsage-analyzer <command>
      analyze <musicdir> [--db path] [--workers N] [--no-clap]   walk + analyze + store
      tag [--db path]                                  zero-shot CLAP-tag stored tracks
      enrich [--db path] [--user-agent ua]             MusicBrainz genre enrichment + hierarchy
      import-dataset --sidecar <metadata.db> [--db path]  offline ISRC/MBID/Deezer-metrics import
      serve [--db path] [--port 5766]                  serve features over HTTP
      stats [--db path]                                show full library coverage & integrity
      diagnostics [--url u] [--db path] [--export f] [--tail N]  show alerts, slow ops, errors & events
      unreadable [--db path] [--clear]                 list or reset unreadable files
      backup <dest.db> [--db path]                     write a consistent VACUUM INTO snapshot
      vacuum [--db path]                               reclaim free pages in analyzer.db
      matchcheck --library <library.db> [--db path]    measure analyzer↔library match rate
      validate <musicdir> --reference <csv> [--limit N]  measure BPM/key accuracy
      key <audiofile> … [--max-seconds N]              key estimate + pitch profile as JSON lines
      <audiofile> …                                    analyze single file(s)

    environment:
      ROONSAGE_SHARE_TOKEN    token that `serve` asks from other devices; without it anyone on your network can read
    """)
    exit(command.isEmpty ? 1 : 0)

default:
    for path in args.dropFirst() {
        let url = URL(fileURLWithPath: path)
        let meta = MetadataReader.read(url: url)
        if let f = try? AudioAnalyzer.analyze(url: url) {
            print("\(url.lastPathComponent): \(meta.artist ?? "?") — \(meta.title ?? "?")  BPM \(f.bpm) \(f.keyRoot) \(f.keyMode) [\(f.camelot)] energy \(String(format: "%.3f", f.energy))")
        } else {
            print("\(url.lastPathComponent): analysis failed")
        }
    }
}
