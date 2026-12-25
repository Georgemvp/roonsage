import Foundation

/// `@Sendable` capability bridge injected into `LibraryShareServer` by `RoonSageAnalyzerApp`.
/// Keeps `CLAPEngine`, `AnalyzerCore`, and `RoonSageWebApp` completely out of `RoonSageCore`
/// and `RoonSageUI`, so the iOS app never pulls in Core ML models or web assets.
public struct AnalyzerBridge: Sendable {
    public var textEmbed: (@Sendable (String) -> [Float]?)?
    public var audioEmbed: (@Sendable (Data, String) -> [Float]?)?
    public var audioFilePath: (@Sendable (String) -> String?)?
    public var analyzerHealth: (@Sendable () -> [String: Any])?
    public var analyzerDiagnostics: (@Sendable () -> Data)?
    public var runCalibration: (@Sendable () async -> [String: Any])?
    public var webAppRootURL: URL?

    public init(
        textEmbed: (@Sendable (String) -> [Float]?)? = nil,
        audioEmbed: (@Sendable (Data, String) -> [Float]?)? = nil,
        audioFilePath: (@Sendable (String) -> String?)? = nil,
        analyzerHealth: (@Sendable () -> [String: Any])? = nil,
        analyzerDiagnostics: (@Sendable () -> Data)? = nil,
        runCalibration: (@Sendable () async -> [String: Any])? = nil,
        webAppRootURL: URL? = nil
    ) {
        self.textEmbed = textEmbed
        self.audioEmbed = audioEmbed
        self.audioFilePath = audioFilePath
        self.analyzerHealth = analyzerHealth
        self.analyzerDiagnostics = analyzerDiagnostics
        self.runCalibration = runCalibration
        self.webAppRootURL = webAppRootURL
    }

    public static let empty = AnalyzerBridge()
}
