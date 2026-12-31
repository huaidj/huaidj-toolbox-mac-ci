import Foundation

// Real manual app-bundle installation, rollback and health adapter for the secure update gate.
//
// Scope:
// - Packages are signed `.zip` archives containing exactly one `.app` bundle. The engine has
//   already verified the pinned Ed25519 envelope, package length/SHA-256 and policy before calling
//   this adapter; the adapter re-checks the package digest and every bundle identity invariant.
// - The installed bundle and every backup live inside one explicit installation root pinned in
//   Info.plist (`HuaiDJUpdateInstallRoot` / `HuaiDJUpdateInstalledAppPath`). Tests use a temporary
//   root under /private/tmp; this code never touches /Applications unless a real signed host is
//   explicitly configured with that root and the user authorises the install.
// - Atomic swap uses same-volume renames plus a persisted transaction journal. Rollback restores
//   only the exact old bundle that was in place before apply (whose identity matches the engine's
//   verified known-good record) and validates its signature before putting it back.
// - Health checks verify the installed Info.plist identity (bundle id/version/build/dataSchema),
//   executable presence and, when required by Info.plist, a valid deep code signature. A full
//   production launch/self-test remains NOT_RUN in this offline tree.

struct BundleInstallationConfiguration: Equatable {
    let installRoot: URL
    let installedBundleURL: URL
    let requiredTeamIdentifier: String?
    let healthProbeTimeout: TimeInterval

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let value = raw as? String {
            switch value.uppercased() {
            case "YES", "TRUE", "1": return true
            case "NO", "FALSE", "0": return false
            default: return nil
            }
        }
        if let value = raw as? NSNumber { return value.boolValue }
        return nil
    }

    static func load(infoDictionary: [String: Any]?) throws -> BundleInstallationConfiguration {
        guard let info = infoDictionary,
              let rootString = info["HuaiDJUpdateInstallRoot"] as? String,
              let appString = info["HuaiDJUpdateInstalledAppPath"] as? String,
              (rootString as NSString).isAbsolutePath, (appString as NSString).isAbsolutePath,
              boolValue(info["HuaiDJUpdateRequireCodeSignature"]) == true else {
            throw UpdateSecurityError.invalidField("HuaiDJUpdateInstallRoot/HuaiDJUpdateInstalledAppPath/HuaiDJUpdateRequireCodeSignature")
        }
        let root = URL(fileURLWithPath: rootString, isDirectory: true).standardizedFileURL
        let app = URL(fileURLWithPath: appString, isDirectory: false).standardizedFileURL
        guard root.path != "/", app.path.hasSuffix(".app"),
              app.path.hasPrefix(root.path + "/"), app.path != root.path,
              !rootString.contains("/../"), !appString.contains("/../") else {
            throw UpdateSecurityError.invalidField("installation root")
        }
        var team: String? = nil
        if let raw = info["HuaiDJUpdateRequiredTeamIdentifier"] as? String {
            guard !raw.isEmpty, raw.utf8.count <= 64,
                  raw.unicodeScalars.allSatisfy({ s in
                      (s.value >= 0x30 && s.value <= 0x39) || (s.value >= 0x41 && s.value <= 0x5A) ||
                      (s.value >= 0x61 && s.value <= 0x7A)
                  }) else {
                throw UpdateSecurityError.invalidField("HuaiDJUpdateRequiredTeamIdentifier")
            }
            team = raw
        }
        var probeTimeout: TimeInterval = 10
        if let raw = info["HuaiDJUpdateHealthProbeTimeout"] {
            let value: Double?
            if let n = raw as? NSNumber { value = n.doubleValue }
            else if let s = raw as? String { value = Double(s) }
            else { value = nil }
            guard let parsed = value, parsed.isFinite, parsed >= 1, parsed <= 60 else {
                throw UpdateSecurityError.invalidField("HuaiDJUpdateHealthProbeTimeout")
            }
            probeTimeout = parsed
        }
        return BundleInstallationConfiguration(installRoot: root, installedBundleURL: app,
                                               requiredTeamIdentifier: team,
                                               healthProbeTimeout: probeTimeout)
    }
}

final class BundleUpdateInstaller: NSObject, UpdateApplying, UpdateHealthChecking, UpdatePlatformAdapter {
    let gateRoot: URL
    let configuration: BundleInstallationConfiguration
    let expectedAppId: String
    let expectedBundleId: String
    private let fm = FileManager.default
    private let lock = NSRecursiveLock()
    private let metadataRoot: URL
    private let transactionsRoot: URL
    private let backupsRoot: URL
    private let quarantineRoot: URL

    private struct Journal: Codable {
        let transactionId: String
        let oldVersion: String
        let oldBuild: String
        let oldDataSchema: Int
        let newVersion: String
        let newBuild: String
        let newDataSchema: Int
        let backupName: String
        let status: String
        let quarantineName: String?
    }

    init(gateRoot: URL, configuration: BundleInstallationConfiguration,
         expectedAppId: String, expectedBundleId: String) throws {
        self.gateRoot = gateRoot.standardizedFileURL
        self.configuration = configuration
        self.expectedAppId = expectedAppId
        self.expectedBundleId = expectedBundleId
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: configuration.installRoot.path, isDirectory: &isDir), isDir.boolValue,
              !Self.isSymlink(configuration.installRoot) else {
            throw UpdateSecurityError.invalidField("HuaiDJUpdateInstallRoot must be an existing non-symlink directory")
        }
        let resolvedRoot = configuration.installRoot.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedRoot.path == configuration.installRoot.path else {
            throw UpdateSecurityError.invalidField("HuaiDJUpdateInstallRoot must not traverse symlinks")
        }
        let meta = configuration.installRoot.appendingPathComponent(".huaidj-update-gate", isDirectory: true)
        self.metadataRoot = meta
        self.transactionsRoot = meta.appendingPathComponent("transactions", isDirectory: true)
        self.backupsRoot = meta.appendingPathComponent("backups", isDirectory: true)
        self.quarantineRoot = meta.appendingPathComponent("quarantine", isDirectory: true)
        super.init()
    }

    // MARK: Safe filesystem helpers

    private static func isSymlink(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    private func ensureDirectory(_ url: URL) throws {
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
            guard isDir.boolValue, !Self.isSymlink(url) else {
                throw UpdateSecurityError.stagingFailure("unsafe directory \(url.lastPathComponent)")
            }
        } else {
            try fm.createDirectory(at: url, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        }
    }

    private func ensureMetadataDirectories() throws {
        try ensureDirectory(metadataRoot)
        try ensureDirectory(transactionsRoot)
        try ensureDirectory(backupsRoot)
        try ensureDirectory(quarantineRoot)
    }

    private func safeTransactionId(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.unicodeScalars.allSatisfy { s in
            (s.value >= 0x30 && s.value <= 0x39) || (s.value >= 0x41 && s.value <= 0x5A) ||
            (s.value >= 0x61 && s.value <= 0x7A) || s == "." || s == "_" || s == "-"
        }
    }

    private func journalURL(_ txid: String) -> URL {
        transactionsRoot.appendingPathComponent(txid, isDirectory: true).appendingPathComponent("journal.json")
    }

    private func readInfo(_ bundle: URL) -> [String: Any]? {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard !Self.isSymlink(bundle), !Self.isSymlink(plist),
              let data = try? Data(contentsOf: plist),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let info = object as? [String: Any] else { return nil }
        return info
    }

    private func identity(of info: [String: Any]) -> UpdateInstalledIdentity? {
        guard let bundleId = info["CFBundleIdentifier"] as? String, bundleId == expectedBundleId,
              let version = info["CFBundleShortVersionString"] as? String,
              UpdateVersion(version, requireThree: true) != nil,
              let build = info["CFBundleVersion"] as? String, !build.isEmpty,
              let schemaRaw = info["HuaiDJDataSchema"] else { return nil }
        let schema: Int
        if let n = schemaRaw as? NSNumber { schema = n.intValue }
        else if let s = schemaRaw as? String, let n = Int(s) { schema = n }
        else { return nil }
        return UpdateInstalledIdentity(version: version, build: build, dataSchema: schema)
    }

    private func identity(ofBundle bundle: URL) -> UpdateInstalledIdentity? {
        guard let info = readInfo(bundle) else { return nil }
        return identity(of: info)
    }

    func readInstalledIdentity() -> UpdateInstalledIdentity? {
        lock.lock(); defer { lock.unlock() }
        return identity(ofBundle: configuration.installedBundleURL)
    }

    private func verifyCodeSignature(_ bundle: URL) throws {
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--deep", "--strict", bundle.path]
        let verifyErr = Pipe()
        verify.standardError = verifyErr
        verify.standardOutput = Pipe()
        try verify.run()
        verify.waitUntilExit()
        let verifyMessage = String(data: verifyErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard verify.terminationStatus == 0 else {
            throw UpdateSecurityError.applyFailed("bundle code signature invalid: \(verifyMessage.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        guard let team = configuration.requiredTeamIdentifier else { return }
        let details = Process()
        details.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        details.arguments = ["-dv", "--verbose=2", bundle.path]
        let detailsErr = Pipe()
        details.standardError = detailsErr
        details.standardOutput = Pipe()
        try details.run()
        details.waitUntilExit()
        let text = String(data: detailsErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard details.terminationStatus == 0, text.contains("TeamIdentifier=\(team)") else {
            throw UpdateSecurityError.applyFailed("bundle TeamIdentifier does not match pinned production team")
        }
    }

    private func validateBundle(_ bundle: URL, matches identity: UpdateInstalledIdentity) throws {
        guard !Self.isSymlink(bundle), let info = readInfo(bundle), let actual = self.identity(of: info),
              actual == identity else {
            throw UpdateSecurityError.applyFailed("bundle identity mismatch")
        }
        guard let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
              !executable.contains("/"), !executable.contains("..") else {
            throw UpdateSecurityError.applyFailed("bundle executable missing from Info.plist")
        }
        let exe = bundle.appendingPathComponent("Contents/MacOS/\(executable)")
        guard !Self.isSymlink(exe), (try? Data(contentsOf: exe, options: .mappedIfSafe)) != nil else {
            throw UpdateSecurityError.applyFailed("bundle executable missing")
        }
        guard fm.isExecutableFile(atPath: exe.path) else {
            throw UpdateSecurityError.applyFailed("bundle executable is not executable")
        }
        try verifyCodeSignature(bundle)
    }

    // MARK: Health and platform adapter

    func checkHealth(expected: UpdateTransactionRecord) -> UpdateHealthResult {
        lock.lock(); defer { lock.unlock() }
        do {
            let target = UpdateInstalledIdentity(version: expected.version, build: expected.build,
                                                 dataSchema: expected.dataSchema)
            try validateBundle(configuration.installedBundleURL, matches: target)
            return runExecutableHealthProbe(expected: target)
        } catch {
            return .unhealthy("\(error)")
        }
    }

    /// Launches the installed executable in a fresh, isolated probe mode. The probe must exit 0 and
    /// write a protocol-v1 marker matching the requested version/build/schema/bundle id. It runs
    /// under sandbox-exec with network and all user-data writes denied; only the per-run marker
    /// directory is writable. Applications that do not implement `--update-health-probe` time out
    /// or fail and are treated as unhealthy (never assumed healthy).
    private func runExecutableHealthProbe(expected: UpdateInstalledIdentity) -> UpdateHealthResult {
        guard let info = readInfo(configuration.installedBundleURL),
              let executableName = info["CFBundleExecutable"] as? String, !executableName.isEmpty,
              !executableName.contains("/"), !executableName.contains(".."),
              let bundleId = info["CFBundleIdentifier"] as? String else {
            return .unhealthy("health probe: executable metadata unavailable")
        }
        let executable = configuration.installedBundleURL
            .appendingPathComponent("Contents/MacOS/\(executableName)")
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") else {
            return .unhealthy("health probe: sandboxed launcher unavailable")
        }
        var probeRoot = fm.temporaryDirectory
            .appendingPathComponent("huaidj-update-health-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: probeRoot) }
        do {
            try ensureDirectory(probeRoot)
        } catch {
            return .unhealthy("health probe: unable to create isolated directory")
        }
        // Foundation's resolvingSymlinksInPath() leaves /var as /var on macOS, while the sandbox
        // matches the kernel's /private/var path. Canonicalize the real directory with realpath so
        // the writable-subpath rule and the marker path agree.
        if let resolved = realpath(probeRoot.path, nil) {
            let resolvedPath = String(cString: resolved)
            free(resolved)
            probeRoot = URL(fileURLWithPath: resolvedPath, isDirectory: true)
        }
        let markerURL = probeRoot.appendingPathComponent("marker.json", isDirectory: false)
        let homeURL = probeRoot.appendingPathComponent("home", isDirectory: true)
        do {
            try ensureDirectory(homeURL)
        } catch {
            return .unhealthy("health probe: unable to create isolated directory")
        }
        let markerParent = probeRoot.path
        let markerName = markerURL.lastPathComponent
        let profile = """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath "\(markerParent)"))
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", profile, executable.path, "--update-health-probe"]
        var env: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": homeURL.path,
            "TMPDIR": probeRoot.path + "/",
            "LANG": "en_US.UTF-8",
            "HUAIDJ_UPDATE_HEALTH_PROBE": "1",
            "HUAIDJ_UPDATE_HEALTH_MARKER": markerURL.path,
            "HUAIDJ_UPDATE_HEALTH_PROBE_TEMP": probeRoot.path,
            "HUAIDJ_UPDATE_HEALTH_MARKER_NAME": markerName,
            "HUAIDJ_UPDATE_EXPECTED_BUNDLE_ID": expectedBundleId,
            "HUAIDJ_UPDATE_EXPECTED_VERSION": expected.version,
            "HUAIDJ_UPDATE_EXPECTED_BUILD": expected.build,
            "HUAIDJ_UPDATE_EXPECTED_DATA_SCHEMA": String(expected.dataSchema)
        ]
        if let team = configuration.requiredTeamIdentifier { env["HUAIDJ_UPDATE_EXPECTED_TEAM_ID"] = team }
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return .unhealthy("health probe: launch failed")
        }
        let deadline = Date().addingTimeInterval(configuration.healthProbeTimeout)
        while process.isRunning && Date() < deadline {
            usleep(20_000)
        }
        if process.isRunning {
            process.terminate()
            let grace = Date().addingTimeInterval(1.0)
            while process.isRunning && Date() < grace { usleep(20_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            return .unhealthy("health probe timed out after \(configuration.healthProbeTimeout)s")
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.availableData, encoding: .utf8) ?? ""
            return .unhealthy("health probe exited with status \(process.terminationStatus), reason \(process.terminationReason.rawValue): \(errText.prefix(300))")
        }
        guard !Self.isSymlink(markerURL),
              let attrs = try? fm.attributesOfItem(atPath: markerURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let markerData = try? Data(contentsOf: markerURL),
              markerData.count <= 64 * 1024,
              let marker = try? JSONSerialization.jsonObject(with: markerData) as? [String: Any],
              (marker["status"] as? String) == "ok",
              (marker["protocol"] as? NSNumber)?.intValue == 1,
              (marker["pid"] as? NSNumber)?.int32Value == process.processIdentifier,
              (marker["bundleId"] as? String) == bundleId,
              (marker["version"] as? String) == expected.version,
              (marker["build"] as? String) == expected.build,
              (marker["dataSchema"] as? NSNumber)?.intValue == expected.dataSchema else {
            return .unhealthy("health probe marker missing or did not match installed identity")
        }
        return .healthy
    }

    // MARK: Archive extraction

    private func capture(_ executable: String, _ arguments: [String]) throws -> (Int32, Data, Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe(); let err = Pipe()
        process.standardOutput = out; process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, outData, errData)
    }

    private func extractValidatedArchive(packageURL: URL, into destination: URL) throws -> URL {
        let listing = try capture("/usr/bin/unzip", ["-Z1", packageURL.path])
        guard listing.0 == 0, let entriesText = String(data: listing.1, encoding: .utf8) else {
            throw UpdateSecurityError.stagingFailure("unable to list update archive")
        }
        let entries = entriesText.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)
        guard !entries.isEmpty, entries.count <= 20_000 else {
            throw UpdateSecurityError.stagingFailure("archive entry count invalid")
        }
        for entry in entries {
            guard !entry.isEmpty, !entry.hasPrefix("/"), !entry.contains("\\"),
                  !entry.unicodeScalars.contains(where: { $0.value == 0 }) else {
                throw UpdateSecurityError.stagingFailure("archive path rejected")
            }
            let components = entry.split(separator: "/", omittingEmptySubsequences: true)
            guard !components.isEmpty, !components.contains(".."), !components.contains(".") else {
                throw UpdateSecurityError.stagingFailure("archive path traversal rejected")
            }
        }
        try ensureDirectory(destination)
        let extraction = try capture("/usr/bin/ditto", ["-x", "-k", packageURL.path, destination.path])
        guard extraction.0 == 0 else {
            throw UpdateSecurityError.stagingFailure("archive extraction failed")
        }
        let top = try fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey], options: [])
        guard top.count == 1, let candidate = top.first, candidate.pathExtension == "app", !Self.isSymlink(candidate) else {
            throw UpdateSecurityError.stagingFailure("archive must contain exactly one top-level .app bundle")
        }
        var totalBytes: Int64 = 0
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: candidate, includingPropertiesForKeys: keys, options: [], errorHandler: nil) else {
            throw UpdateSecurityError.stagingFailure("unable to inspect extracted bundle")
        }
        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink != true else {
                throw UpdateSecurityError.stagingFailure("symlinks are rejected in update bundles")
            }
            if values.isRegularFile == true {
                totalBytes += Int64(values.fileSize ?? 0)
                guard totalBytes <= 4 * 1024 * 1024 * 1024 else {
                    throw UpdateSecurityError.stagingFailure("extracted bundle exceeds size limit")
                }
            } else if values.isDirectory != true {
                throw UpdateSecurityError.stagingFailure("special files are rejected in update bundles")
            }
        }
        return candidate
    }

    private func sha256File(_ url: URL) throws -> String {
        guard !Self.isSymlink(url) else { throw UpdateSecurityError.applyFailed("package is a symlink") }
        let data = try Data(contentsOf: url)
        return UpdateCrypto.sha256Hex(data)
    }

    private func saveJournal(_ journal: Journal, txid: String) throws {
        let url = journalURL(txid)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(journal)
        let dir = url.deletingLastPathComponent()
        try ensureDirectory(dir)
        try data.write(to: url, options: .atomic)
        // Flush the journal file and its directory before any bundle rename can occur.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd >= 0 {
            _ = fsync(fd); close(fd)
        }
        let dfd = open(dir.path, O_RDONLY)
        if dfd >= 0 {
            _ = fsync(dfd); close(dfd)
        }
    }

    private func loadJournal(_ txid: String) -> Journal? {
        guard let data = try? Data(contentsOf: journalURL(txid)),
              let journal = try? JSONDecoder().decode(Journal.self, from: data) else { return nil }
        return journal
    }

    // MARK: Apply / rollback

    func applyUpdate(transaction: UpdateTransactionRecord, verified: VerifiedUpdate, packageURL: URL) throws {
        lock.lock(); defer { lock.unlock() }
        let tx = transaction
        let m = verified.manifest
        guard expectedAppId == m.appId, expectedBundleId == m.bundleId,
              tx.appId == m.appId, tx.bundleId == m.bundleId,
              tx.version == m.version.raw, tx.build == m.build,
              tx.dataSchema == m.dataSchema, tx.sequence == m.sequence,
              tx.packageSHA256 == m.package.sha256, tx.packageSize == m.package.size else {
            throw UpdateSecurityError.applyFailed("transaction does not match verified manifest")
        }
        guard let txid = safeTransactionId(tx.transactionId) ? tx.transactionId : nil else {
            throw UpdateSecurityError.applyFailed("invalid transaction id")
        }
        let txDir = transactionsRoot.appendingPathComponent(txid, isDirectory: true)
        let backup = backupsRoot.appendingPathComponent("\(txid).app", isDirectory: true)
        let target = configuration.installedBundleURL
        guard !Self.isSymlink(target), let oldIdentity = identity(ofBundle: target),
              oldIdentity == UpdateInstalledIdentity(version: tx.oldVersion, build: tx.oldBuild,
                                                     dataSchema: tx.oldDataSchema) else {
            throw UpdateSecurityError.applyFailed("installed bundle identity does not match transaction baseline")
        }
        guard !fm.fileExists(atPath: txDir.path), !fm.fileExists(atPath: backup.path) else {
            throw UpdateSecurityError.applyFailed("existing install workspace for transaction")
        }
        do {
            guard fm.isWritableFile(atPath: configuration.installRoot.path) else {
                throw UpdateSecurityError.applyFailed("installation root is not writable")
            }
            try ensureMetadataDirectories()
            try ensureDirectory(txDir)
            guard !Self.isSymlink(packageURL), fm.fileExists(atPath: packageURL.path) else {
                throw UpdateSecurityError.applyFailed("package missing")
            }
            guard try sha256File(packageURL) == m.package.sha256 else {
                throw UpdateSecurityError.applyFailed("package digest mismatch at apply boundary")
            }
            let candidate = try extractValidatedArchive(packageURL: packageURL,
                                                         into: txDir.appendingPathComponent("extract", isDirectory: true))
            let newIdentity = UpdateInstalledIdentity(version: tx.version, build: tx.build, dataSchema: tx.dataSchema)
            do {
                try validateBundle(candidate, matches: newIdentity)
            } catch {
                throw UpdateSecurityError.applyFailed("candidate bundle invalid: \(error)")
            }
            var journal = Journal(transactionId: txid, oldVersion: tx.oldVersion, oldBuild: tx.oldBuild,
                                  oldDataSchema: tx.oldDataSchema, newVersion: tx.version, newBuild: tx.build,
                                  newDataSchema: tx.dataSchema, backupName: backup.lastPathComponent,
                                  status: "prepared", quarantineName: nil)
            try saveJournal(journal, txid: txid)
            // Commit point for the filesystem swap: old bundle is preserved under backup.
            try fm.moveItem(at: target, to: backup)
            journal = Journal(transactionId: txid, oldVersion: tx.oldVersion, oldBuild: tx.oldBuild,
                              oldDataSchema: tx.oldDataSchema, newVersion: tx.version, newBuild: tx.build,
                              newDataSchema: tx.dataSchema, backupName: backup.lastPathComponent,
                              status: "backedUp", quarantineName: nil)
            try saveJournal(journal, txid: txid)
            do {
                try fm.moveItem(at: candidate, to: target)
                try validateBundle(target, matches: newIdentity)
            } catch {
                // Self-heal a failed swap so the engine's explicit rollback sees the known-good old bundle.
                try? fm.moveItem(at: txDir.appendingPathComponent("failed-candidate.app", isDirectory: true),
                                 to: txDir.appendingPathComponent("unused"))
                if fm.fileExists(atPath: target.path) {
                    let failed = txDir.appendingPathComponent("failed-install.app", isDirectory: true)
                    try? fm.moveItem(at: target, to: failed)
                }
                if fm.fileExists(atPath: backup.path) {
                    try? fm.moveItem(at: backup, to: target)
                }
                throw UpdateSecurityError.applyFailed("bundle swap validation failed: \(error)")
            }
            journal = Journal(transactionId: txid, oldVersion: tx.oldVersion, oldBuild: tx.oldBuild,
                              oldDataSchema: tx.oldDataSchema, newVersion: tx.version, newBuild: tx.build,
                              newDataSchema: tx.dataSchema, backupName: backup.lastPathComponent,
                              status: "applied", quarantineName: nil)
            try saveJournal(journal, txid: txid)
        } catch let error as UpdateSecurityError {
            throw error
        } catch {
            // Preserve fail-closed behavior: if old bundle was moved and cannot be left healthy, rollback
            // is handled by the engine with explicit confirmation; adapter errors are never ignored.
            throw UpdateSecurityError.applyFailed("\(error)")
        }
    }

    func rollbackUpdate(transaction: UpdateTransactionRecord, verified: VerifiedUpdate,
                        packageURL: URL, knownGood: KnownGoodIdentity) throws {
        lock.lock(); defer { lock.unlock() }
        let old = UpdateInstalledIdentity(version: transaction.oldVersion, build: transaction.oldBuild,
                                          dataSchema: transaction.oldDataSchema)
        guard knownGood.version == old.version, knownGood.build == old.build,
              knownGood.dataSchema == old.dataSchema,
              verified.manifest.version.raw == old.version, verified.manifest.build == old.build,
              verified.manifest.dataSchema == old.dataSchema else {
            throw UpdateSecurityError.rollbackFailed("known-good identity mismatch")
        }
        let txid = transaction.transactionId
        guard safeTransactionId(txid) else {
            throw UpdateSecurityError.rollbackFailed("invalid transaction id")
        }
        let backup = backupsRoot.appendingPathComponent("\(txid).app", isDirectory: true)
        let target = configuration.installedBundleURL
        guard let journal = loadJournal(txid),
              journal.transactionId == txid,
              journal.oldVersion == old.version, journal.oldBuild == old.build,
              journal.oldDataSchema == old.dataSchema else {
            // A crash could happen before the journal was written only if apply failed before moving
            // anything; in that case the original installed bundle must still be intact.
            if let installed = identity(ofBundle: target), installed == old {
                try validateBundle(target, matches: old)
                return
            }
            throw UpdateSecurityError.rollbackFailed("no verified backup journal for transaction")
        }
        let journalDir = transactionsRoot.appendingPathComponent(txid, isDirectory: true)
        func save(_ status: String, quarantine: String?) throws {
            let updated = Journal(transactionId: txid, oldVersion: old.version, oldBuild: old.build,
                                  oldDataSchema: old.dataSchema, newVersion: journal.newVersion,
                                  newBuild: journal.newBuild, newDataSchema: journal.newDataSchema,
                                  backupName: journal.backupName, status: status, quarantineName: quarantine)
            guard let encoded = try? JSONEncoder().encode(updated) else {
                throw UpdateSecurityError.rollbackFailed("unable to encode rollback journal")
            }
            try? ensureDirectory(journalDir)
            do {
                try encoded.write(to: journalURL(txid), options: .atomic)
            } catch {
                throw UpdateSecurityError.rollbackFailed("unable to persist rollback journal: \(error)")
            }
        }
        do {
            try ensureMetadataDirectories()
            // Never overwrite a backup: verify it is exactly the old bundle before restoring it.
            if fm.fileExists(atPath: backup.path) {
                do { try validateBundle(backup, matches: old) }
                catch { throw UpdateSecurityError.rollbackFailed("backup bundle failed validation: \(error)") }
                if fm.fileExists(atPath: target.path) {
                    if let installed = identity(ofBundle: target), installed == old {
                        // Already restored (e.g. crash after move before journal update).
                    } else {
                        let qName = "\(txid)-\(UUID().uuidString.prefix(8).lowercased()).failed.app"
                        let quarantine = quarantineRoot.appendingPathComponent(qName, isDirectory: true)
                        try fm.moveItem(at: target, to: quarantine)
                        try save("quarantined", quarantine: qName)
                    }
                }
                if fm.fileExists(atPath: backup.path) && !fm.fileExists(atPath: target.path) {
                    try fm.moveItem(at: backup, to: target)
                }
            } else {
                // Backup may already have been renamed into place just before a crash.
                guard let installed = identity(ofBundle: target), installed == old else {
                    throw UpdateSecurityError.rollbackFailed("backup missing and installed bundle is not known-good")
                }
            }
            try validateBundle(target, matches: old)
            try save("rolledBack", quarantine: journal.quarantineName)
        } catch let error as UpdateSecurityError {
            throw error
        } catch {
            throw UpdateSecurityError.rollbackFailed("\(error)")
        }
    }
}

extension UpdateSecurityError {
    var isApplyFailed: Bool {
        if case .applyFailed = self { return true }
        return false
    }
    var isRollbackFailed: Bool {
        if case .rollbackFailed = self { return true }
        return false
    }
}
