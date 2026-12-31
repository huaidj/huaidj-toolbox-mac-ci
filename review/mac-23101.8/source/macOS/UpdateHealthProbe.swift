import Foundation

// Runtime health probe executed by the installed app under `--update-health-probe`.
// It is deliberately headless: it never constructs StudioState, opens windows, reads user data,
// writes preferences, or performs network I/O. It verifies the bundle's own read-only Info.plist
// identity against the expected identity supplied by the update gate and writes one small marker
// file inside the per-run temporary directory created by BundleUpdateInstaller. The parent also
// runs this process under sandbox-exec with network and user-data writes denied.
enum UpdateHealthProbe {
    static let protocolVersion = 1
    static let argument = "--update-health-probe"

    static func isRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        arguments.contains(argument)
    }

    /// Runs the probe synchronously and returns the process exit status. Callers should exit
    /// immediately without initializing UI state.
    static func run(environment: [String: String] = ProcessInfo.processInfo.environment,
                    bundle: Bundle = .main) -> Int32 {
        guard environment["HUAIDJ_UPDATE_HEALTH_PROBE"] == "1",
              let root = environment["HUAIDJ_UPDATE_HEALTH_PROBE_TEMP"],
              let markerPath = environment["HUAIDJ_UPDATE_HEALTH_MARKER"],
              let markerName = environment["HUAIDJ_UPDATE_HEALTH_MARKER_NAME"],
              let expectedAppBundleId = environment["HUAIDJ_UPDATE_EXPECTED_BUNDLE_ID"],
              let expectedVersion = environment["HUAIDJ_UPDATE_EXPECTED_VERSION"],
              let expectedBuild = environment["HUAIDJ_UPDATE_EXPECTED_BUILD"],
              let expectedSchemaText = environment["HUAIDJ_UPDATE_EXPECTED_DATA_SCHEMA"],
              let expectedSchema = Int(expectedSchemaText) else { return 2 }
        // Compare the literal paths supplied by the caller. `standardizedFileURL` (and
        // `resolvingSymlinksInPath`) rewrite `/private/tmp/x` to `/tmp/x` on macOS, which made
        // the root and marker paths diverge and rejected every valid probe. Normalize only
        // trailing slashes and validate components without resolving symlinks.
        var rootTrimmed = root
        while rootTrimmed.count > 1 && rootTrimmed.hasSuffix("/") { rootTrimmed.removeLast() }
        let markerURL = URL(fileURLWithPath: markerPath, isDirectory: false)
        let rootComponents = rootTrimmed.split(separator: "/", omittingEmptySubsequences: true)
        let allowedTempPrefixes = ["/private/tmp/", "/tmp/", "/private/var/folders/", "/var/folders/"]
        guard rootTrimmed.hasPrefix("/"),
              !rootTrimmed.unicodeScalars.contains(where: { $0.value == 0 }),
              !rootComponents.contains("."), !rootComponents.contains(".."),
              allowedTempPrefixes.contains(where: { rootTrimmed.hasPrefix($0) && rootTrimmed.count > $0.count }),
              !markerName.isEmpty, !markerName.contains("/"), markerName != ".", markerName != "..",
              markerURL.deletingLastPathComponent().path == rootTrimmed,
              markerURL.lastPathComponent == markerName,
              markerURL.path == rootTrimmed + "/" + markerName else { return 3 }
        guard let info = bundle.infoDictionary,
              let bundleId = bundle.bundleIdentifier, bundleId == expectedAppBundleId,
              let version = info["CFBundleShortVersionString"] as? String, version == expectedVersion,
              let build = info["CFBundleVersion"] as? String, build == expectedBuild,
              let schema = (info["HuaiDJDataSchema"] as? NSNumber)?.intValue, schema == expectedSchema,
              bundle.bundleURL.pathExtension == "app" else { return 4 }
        let marker: [String: Any] = [
            "status": "ok",
            "protocol": protocolVersion,
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "bundleId": bundleId,
            "version": version,
            "build": build,
            "dataSchema": schema
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: marker, options: [.sortedKeys]) else { return 5 }
        do {
            // Non-atomic on purpose: the per-run probe directory is private and the parent reads
            // the marker only after this process exits. Foundation's atomic writer uses an
            // auxiliary replace path that a deny-file-write + allow-subpath sandbox rejects.
            try data.write(to: markerURL)
            return 0
        } catch {
            FileHandle.standardError.write(Data("health-probe-write-failed: \(error)\n".utf8))
            return 6
        }
    }
}
