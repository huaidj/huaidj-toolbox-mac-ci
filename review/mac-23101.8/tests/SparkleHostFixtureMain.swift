import Foundation
import AppKit
import Darwin
import Sparkle

// Minimal isolated host app used to prove the real Sparkle 2.11.2 bridge starts inside an app
// bundle whose Info.plist carries a temporary test Ed25519 key. It only performs an information
// check against an intentionally closed local HTTPS port and always rejects downloads/installs.
@main
struct SparkleHostFixtureMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let bridge = SparkleProbeBridge(localChannel: .stable, businessIdle: { true })
        print("SPARKLE_BRIDGE_OPERATIONAL=\(bridge.isOperational)")
        fflush(stdout)
        bridge.onOutcome = { message in
            print("OUTCOME: \(message)")
            fflush(stdout)
            exit(0)
        }
        guard bridge.isOperational else {
            print("SPARKLE_START_REFUSED")
            print("SPARKLE_START_ERROR: \(bridge.startupDiagnostics)")
            fflush(stdout)
            exit(2)
        }
        let started = bridge.probeForUpdateInformationIfIdle()
        print("SPARKLE_PROBE_STARTED=\(started)")
        fflush(stdout)
        guard started else {
            print("SPARKLE_PROBE_REFUSED")
            fflush(stdout)
            exit(2)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            print("SPARKLE_TIMEOUT")
            fflush(stdout)
            exit(3)
        }
        app.run()
    }
}
