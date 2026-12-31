import Foundation

// Compile/link-only proof for the real Sparkle 2.11.2 framework branch.
// This executable never calls probeForUpdateInformationIfIdle(), checkForUpdates(),
// installUpdate(), or any Sparkle runtime API: it only verifies that the real framework
// headers, module map, symbols and dynamic loader accept `SparkleProbeBridge`.
@main
struct SparkleProbeCompile {
    static func main() {
        let bridgeType = SparkleProbeBridge.self
        print("SPARKLE_PROBE_LINKED \(bridgeType)")
    }
}
