import Foundation

// Minimal isolated app fixture used only by tests/UpdateBundleIntegrationQATests.swift.
// The real health probe logic is compiled from source/macOS/UpdateHealthProbe.swift. A fixture
// bundle may carry `Contents/Resources/health-mode.txt` to simulate failing releases; normal
// bundles call the real probe and nothing else.
@main
struct HealthFixtureMain {
    static func main() {
        let modeURL = Bundle.main.url(forResource: "health-mode", withExtension: "txt")
        let mode = (modeURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "normal")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if CommandLine.arguments.contains(UpdateHealthProbe.argument) {
            switch mode {
            case "normal":
                exit(UpdateHealthProbe.run())
            case "exit-0-no-marker":
                exit(0)
            case "exit-9":
                exit(9)
            case "timeout":
                sleep(10)
                exit(0)
            case "wrong-marker":
                if let markerPath = ProcessInfo.processInfo.environment["HUAIDJ_UPDATE_HEALTH_MARKER"] {
                    let marker: [String: Any] = [
                        "status": "ok", "protocol": 1, "pid": Int(ProcessInfo.processInfo.processIdentifier),
                        "bundleId": "club.huaidj.toolbox", "version": "0.0.0", "build": "0",
                        "dataSchema": 1,
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: marker, options: [.sortedKeys]) {
                        try? data.write(to: URL(fileURLWithPath: markerPath), options: [.atomic])
                    }
                }
                exit(0)
            default:
                exit(12)
            }
        }
        exit(0)
    }
}
