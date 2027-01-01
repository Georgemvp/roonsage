import AnalyzerCore
import AudioAnalysis
import Dispatch
import Foundation
import RoonSageCore

#if canImport(Glibc)
import Glibc
signal(SIGPIPE, SIG_IGN)
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
#elseif canImport(Darwin)
import Darwin
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
#endif

let env = ProcessInfo.processInfo.environment
let sharePort = UInt16(env["ROONSAGE_PORT"] ?? "") ?? LibraryShareServer.defaultPort
let analyzerPort = UInt16(env["ROONSAGE_ANALYZER_PORT"] ?? "") ?? 5766
let musicDir = env["ROONSAGE_MUSIC_DIR"] ?? ""
let playlistDir = env["ROONSAGE_PLAYLIST_DIR"] ?? ""
let modeRaw = (env["ROONSAGE_LIBRARY_MODE"] ?? "roon").lowercased()
let roonHost = env["ROONSAGE_ROON_HOST"] ?? ""
let roonPort = UInt16(env["ROONSAGE_ROON_PORT"] ?? "") ?? 9330
let trustHome = (env["ROONSAGE_TRUST_HOME_NETWORK"] ?? "false").lowercased() == "true"
let autoStart = (env["ROONSAGE_AUTO_START"] ?? "true").lowercased() != "false"

let store = try FeatureStore(path: FeatureStore.defaultPath())
let service = HeadlessAnalyzerService(
    store: store, musicPath: musicDir, analyzerPort: analyzerPort,
    sharePort: sharePort, autoStart: autoStart
)

let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
var shuttingDown = false
let handleShutdown: () -> Void = {
    guard !shuttingDown else { return }
    shuttingDown = true
    Log.info("roonsage-server shutting down gracefully…", category: .app)
    Task {
        await service.stop()
        exit(0)
    }
}
termSource.setEventHandler(handler: handleShutdown)
intSource.setEventHandler(handler: handleShutdown)
termSource.resume()
intSource.resume()

Task {
    await MainActor.run {
        RoonClient.disableQobuzServerSync = true
        RoonClient.librarySharePort = sharePort
        RoonClient.useServerIdentity()
        if let mode = LibraryMode(rawValue: modeRaw) {
            LibraryMode.current = mode
            RoonClient.shared.plexSyncEnabled = mode.usesPlex
        }
        if !playlistDir.isEmpty {
            RoonM3U8Exporter.playlistDirectory = playlistDir
        }
        if trustHome {
            TrustedNetwork.enabled = true
        }
    }

    await service.start()

    await MainActor.run {
        RoonClient.shared.setLibrarySharing(enabled: true)
    }
    if !roonHost.isEmpty {
        await RoonClient.shared.connect(host: roonHost, port: roonPort)
    } else {
        await RoonClient.shared.discoverAndConnect()
    }
    Task { await FirstRunPairing.run(port: sharePort) }
    Log.info("roonsage-server v\(UnifiedAPIRouter.fallbackVersion) ready on :\(sharePort) (webapp + API) and :\(analyzerPort) (features)", category: .app)
}

dispatchMain()
