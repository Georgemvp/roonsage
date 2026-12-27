import AudioAnalysis
import Foundation

/// `@Sendable` capability bridge injected into `LibraryShareServer` by `RoonSageAnalyzerApp`.
/// Keeps `CLAPEngine`, `AnalyzerCore`, and `RoonSageWebApp` completely out of `RoonSageCore`
/// and `RoonSageUI`, so the iOS app never pulls in Core ML models or web assets.
public struct AnalyzerBridge: Sendable {
    public var textEmbed: (@Sendable (String) -> [Float]?)?
    public var audioEmbed: (@Sendable (Data, String) -> [Float]?)?
    public var audioFilePath: (@Sendable (String) -> String?)?
    public var artworkData: (@Sendable (String, Int) -> (data: Data, contentType: String)?)?
    public var transcodeAudio: (@Sendable (String, String, Int) async -> (url: URL, contentType: String)?)?
    public var analyzerHealth: (@Sendable () -> [String: Any])?
    public var analyzerProgress: (@Sendable () -> [String: Any])?
    public var analyzerUnreadable: (@Sendable () -> [[String: Any]])?
    public var setAnalyzerPaused: (@Sendable (Bool) async -> Bool)?
    public var analyzerDiagnostics: (@Sendable () -> Data)?
    public var runCalibration: (@Sendable () async -> [String: Any])?
    public var analyzerOverview: (@Sendable () async -> [String: Any])?
    public var analyzerAction: (@Sendable (String, [String: Any]) async -> [String: Any])?
    public var measureEnding: (@Sendable (String) async -> EndingReading)?
    public var webAppRootURL: URL?

    public init(
        textEmbed: (@Sendable (String) -> [Float]?)? = nil,
        audioEmbed: (@Sendable (Data, String) -> [Float]?)? = nil,
        audioFilePath: (@Sendable (String) -> String?)? = nil,
        artworkData: (@Sendable (String, Int) -> (data: Data, contentType: String)?)? = nil,
        transcodeAudio: (@Sendable (String, String, Int) async -> (url: URL, contentType: String)?)? = nil,
        analyzerHealth: (@Sendable () -> [String: Any])? = nil,
        analyzerProgress: (@Sendable () -> [String: Any])? = nil,
        analyzerUnreadable: (@Sendable () -> [[String: Any]])? = nil,
        setAnalyzerPaused: (@Sendable (Bool) async -> Bool)? = nil,
        analyzerDiagnostics: (@Sendable () -> Data)? = nil,
        runCalibration: (@Sendable () async -> [String: Any])? = nil,
        analyzerOverview: (@Sendable () async -> [String: Any])? = nil,
        analyzerAction: (@Sendable (String, [String: Any]) async -> [String: Any])? = nil,
        measureEnding: (@Sendable (String) async -> EndingReading)? = nil,
        webAppRootURL: URL? = nil
    ) {
        self.textEmbed = textEmbed
        self.audioEmbed = audioEmbed
        self.audioFilePath = audioFilePath
        self.artworkData = artworkData
        self.transcodeAudio = transcodeAudio
        self.analyzerHealth = analyzerHealth
        self.analyzerProgress = analyzerProgress
        self.analyzerUnreadable = analyzerUnreadable
        self.setAnalyzerPaused = setAnalyzerPaused
        self.analyzerDiagnostics = analyzerDiagnostics
        self.runCalibration = runCalibration
        self.analyzerOverview = analyzerOverview
        self.analyzerAction = analyzerAction
        self.measureEnding = measureEnding
        self.webAppRootURL = webAppRootURL
    }

    public static let empty = AnalyzerBridge()
}
