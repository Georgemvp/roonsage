import Foundation

/// The language of what a route says to the person looking at it. The web page names its own language with each
/// request; other clients get the language of the settings.
enum ServerText {
    static let header = "X-RoonSage-Lang"

    @TaskLocal static var requestDutch: Bool?

    static var dutch: Bool { requestDutch ?? SmartMixGenerator.isDutch }

    static func say(_ dutch: String, _ english: String) -> String { self.dutch ? dutch : english }

    static func language(of requestHeader: String) -> Bool? {
        switch LibraryShareServer.headerValue(header, in: requestHeader)?.lowercased() {
        case "nl": true
        case "en": false
        default: nil
        }
    }
}
