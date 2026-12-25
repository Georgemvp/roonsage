import Foundation

/// Locates the bundled zero-build ES6 Webapp resources (`index.html`, `style.css`, `js/*`).
/// Only linked by `RoonSageAnalyzerApp` so core/iOS targets never carry web assets.
public enum WebAppBundle {
    public static var rootURL: URL? {
        guard let base = Bundle.module.resourceURL else { return nil }
        let nested = base.appendingPathComponent("Resources", isDirectory: true)
        if FileManager.default.fileExists(atPath: nested.appendingPathComponent("index.html").path) {
            return nested
        }
        if FileManager.default.fileExists(atPath: base.appendingPathComponent("index.html").path) {
            return base
        }
        return nested
    }
}
