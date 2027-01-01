import Foundation

/// First start of the Docker image: nobody has paired a device yet and the owner did not set a token of their own, so
/// the web page cannot be finished (saving settings needs a token, and there is no app on the server to hand one
/// over). The log then shows one block with a link that pairs the browser that opens it. The link holds a
/// single-use ticket, never the master token. A ticket that nobody used is replaced by a fresh one when it runs out,
/// and the notice stops as soon as a device is paired.
public enum FirstRunPairing {
    /// Long enough to read the log, copy the link and open it.
    public static let ticketLifetime: TimeInterval = 900

    /// No device is approved, and the owner did not set a usable `ROONSAGE_SHARE_TOKEN`.
    public static func isNeeded(shareTokenFromEnvironment: String?, approvedDeviceCount: Int) -> Bool {
        KeychainStore.usableShareToken(shareTokenFromEnvironment) == nil && approvedDeviceCount == 0
    }

    public static func block(ticket: String, addresses: [String], port: UInt16, lifetime: TimeInterval = ticketLifetime) -> String {
        let hosts = addresses.isEmpty ? ["localhost"] : addresses
        let links = hosts.map { "      http://\($0):\(port)/#pair=\(ticket)" }.joined(separator: "\n")
        return """

        ================================================================
          RoonSage is ready, and no device is paired yet.
          Open one of these links in the browser on the device that you
          want to pair. It can be used once and works for \(Int(lifetime / 60)) minutes:

        \(links)

          The link pairs that browser and then the setup can be finished
          there. If it has expired, a new link is shown here. To use a
          token of your own instead, set ROONSAGE_SHARE_TOKEN to at
          least \(KeychainStore.minimumShareTokenLength) characters (openssl rand -hex 24).
        ================================================================

        """
    }

    /// Straight to stdout, so it is in `docker logs` at once.
    private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    public static func run(port: UInt16, environment: [String: String] = ProcessInfo.processInfo.environment) async {
        guard isNeeded(shareTokenFromEnvironment: environment["ROONSAGE_SHARE_TOKEN"],
                       approvedDeviceCount: LibraryShareServer.approvedDevices().count) else { return }
        while !Task.isCancelled {
            let ticket = LibraryShareServer.issuePairingTicket(ttl: ticketLifetime)
            say(block(ticket: ticket, addresses: LibraryShareServer.localIPv4Addresses(), port: port))
            // Look every few seconds so that the notice stops once somebody has paired.
            var waited: TimeInterval = 0
            while waited < ticketLifetime {
                try? await Task.sleep(for: .seconds(10))
                waited += 10
                if !LibraryShareServer.approvedDevices().isEmpty {
                    say("First device paired. The pairing link is no longer shown.\n")
                    return
                }
            }
        }
    }
}
