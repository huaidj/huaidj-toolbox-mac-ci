import Foundation
import Darwin

// Cross-process exclusive lease gates backed by POSIX flock(2).
// - Business work (convert / quality check / cancel cleanup / disk format-eject / other instance / helper)
//   holds a shared lock on gate.lock plus an exclusive lock on its own lease file.
// - Installation / rollback holds an exclusive lock on gate.lock plus install.lock.
// - The kernel releases every flock when a process exits or crashes, so no stale lease can wedge the app.
// - Lease metadata JSON is advisory (for UI); authority is always the kernel lock state.

struct UpdateLeaseSnapshot: Codable, Equatable {
    let id: String
    let role: String
    let pid: Int32
    let token: String
    let acquiredAt: Double
    let note: String
}

enum PosixFlock {
    private typealias SystemFlockFunction = @convention(c) (Int32, Int32) -> Int32

    // Swift imports the BSD `struct flock` and hides the C `flock(2)` function behind the same
    // name, so resolve the libc symbol explicitly. This is the real kernel flock(2) lock.
    private static let systemFlock: SystemFlockFunction = {
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "flock") else {
            fatalError("flock(2) is required for update leases")
        }
        return unsafeBitCast(symbol, to: SystemFlockFunction.self)
    }()

    static func openFile(_ url: URL) -> Int32? {
        let fd = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        _ = fchmod(fd, 0o600)
        return fd
    }

    static func tryLock(fd: Int32, exclusive: Bool) -> Bool {
        while true {
            if systemFlock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 { return true }
            if errno == EINTR { continue }
            return false
        }
    }

    static func lockBlocking(fd: Int32, exclusive: Bool) {
        while true {
            if systemFlock(fd, exclusive ? LOCK_EX : LOCK_SH) == 0 { return }
            if errno == EINTR { continue }
            return
        }
    }

    static func unlock(fd: Int32) {
        _ = systemFlock(fd, LOCK_UN)
    }

    static func isLockFileHeld(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let fd = open(url.path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if tryLock(fd: fd, exclusive: true) {
            unlock(fd: fd)
            return false
        }
        return errno == EWOULDBLOCK || errno == EAGAIN || errno == EACCES
    }
}

enum UpdateLeaseRole: String, Codable, CaseIterable {
    case conversion
    case qualityCheck
    case cancelCleanup
    case diskOperation
    case otherInstance
    case helper
}

final class UpdateLease {
    let id: String
    let role: UpdateLeaseRole
    let token: String
    let snapshot: UpdateLeaseSnapshot
    private let coordinator: UpdateLeaseCoordinator
    private var lockFD: Int32
    private var gateFD: Int32
    private var released = false

    fileprivate init(id: String, role: UpdateLeaseRole, token: String, snapshot: UpdateLeaseSnapshot,
                     coordinator: UpdateLeaseCoordinator, lockFD: Int32, gateFD: Int32) {
        self.id = id
        self.role = role
        self.token = token
        self.snapshot = snapshot
        self.coordinator = coordinator
        self.lockFD = lockFD
        self.gateFD = gateFD
    }

    var leaseId: String { id }

    /// Issues a one-time manager-child admission token bound to this live lease.
    func issueChildAdmission(role: UpdateLeaseRole, childPid: Int32) throws -> UpdateChildAdmission {
        guard !released else { throw UpdateSecurityError.leaseFailed("lease released") }
        return try coordinator.issueChildAdmission(lease: self, role: role, childPid: childPid)
    }

    func revokeChildAdmissions() {
        coordinator.revokeChildAdmissions(leaseId: id)
    }

    func release() {
        guard !released else { return }
        released = true
        coordinator.releaseBusinessLease(id: id, lockFD: lockFD, gateFD: gateFD)
        lockFD = -1
        gateFD = -1
    }

    deinit {
        release()
    }
}

final class UpdateInstallLease {
    let snapshot: UpdateLeaseSnapshot
    private let coordinator: UpdateLeaseCoordinator
    private var installFD: Int32
    private var gateFD: Int32
    private var released = false

    fileprivate init(snapshot: UpdateLeaseSnapshot, coordinator: UpdateLeaseCoordinator,
                     installFD: Int32, gateFD: Int32) {
        self.snapshot = snapshot
        self.coordinator = coordinator
        self.installFD = installFD
        self.gateFD = gateFD
    }

    var token: String { snapshot.token }

    func release() {
        guard !released else { return }
        released = true
        coordinator.releaseInstallLease(gateFD: gateFD, installFD: installFD)
        gateFD = -1
        installFD = -1
    }

    deinit {
        release()
    }
}

struct UpdateChildAdmissionFile: Codable, Equatable {
    let schema: Int
    let token: String
    let nonce: String
    let leaseId: String
    let leaseToken: String
    let managerPid: Int32
    let childPid: Int32
    let role: String
    let issuedAt: Double
}

struct UpdateChildAdmission: Equatable {
    let token: String
    let nonce: String
    let leaseId: String
    let childPid: Int32
    let role: UpdateLeaseRole

    var environment: [String: String] {
        [
            "HUAIDJ_UPDATE_ADMISSION_TOKEN": token,
            "HUAIDJ_UPDATE_ADMISSION_LEASE": leaseId,
            "HUAIDJ_UPDATE_ADMISSION_CHILD_PID": String(childPid),
            "HUAIDJ_UPDATE_ADMISSION_ROLE": role.rawValue,
            "HUAIDJ_UPDATE_ADMISSION_NONCE": nonce,
        ]
    }
}

final class UpdateLeaseCoordinator {
    let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    var leasesDir: URL { root.appendingPathComponent("leases", isDirectory: true) }
    var gateURL: URL { leasesDir.appendingPathComponent("gate.lock") }
    var installLockURL: URL { leasesDir.appendingPathComponent("install.lock") }
    var installMetadataURL: URL { leasesDir.appendingPathComponent("install.json") }

    func ensureDirectories() throws {
        try UpdateStaging.makeDirectoryPrivate(root)
        try UpdateStaging.makeDirectoryPrivate(leasesDir)
    }

    private func validLeaseId(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { s in
            (s.value >= 0x30 && s.value <= 0x39) || (s.value >= 0x41 && s.value <= 0x5A) ||
            (s.value >= 0x61 && s.value <= 0x7A) || s == "." || s == "_" || s == "-"
        }
    }

    private func businessLockURL(_ id: String) -> URL {
        leasesDir.appendingPathComponent("business.\(id).lock")
    }

    private func businessMetadataURL(_ id: String) -> URL {
        leasesDir.appendingPathComponent("\(id).json")
    }

    func activeLeases() -> [UpdateLeaseSnapshot] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: leasesDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var result = [UpdateLeaseSnapshot]()
        for url in entries where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(UpdateLeaseSnapshot.self, from: data) else { continue }
            let lockURL = snapshot.id == "install" ? installLockURL : businessLockURL(snapshot.id)
            if PosixFlock.isLockFileHeld(lockURL) {
                result.append(snapshot)
            }
        }
        return result.sorted { $0.acquiredAt < $1.acquiredAt }
    }

    /// Removes metadata left by crashed processes. Safe to call during recovery; it only deletes
    /// metadata whose kernel lock is not held.
    func cleanupStaleLeases() {
        guard let gateFD = PosixFlock.openFile(gateURL), PosixFlock.tryLock(fd: gateFD, exclusive: true) else {
            return
        }
        defer {
            PosixFlock.unlock(fd: gateFD)
            close(gateFD)
        }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: leasesDir, includingPropertiesForKeys: nil) else { return }
        for url in entries where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(UpdateLeaseSnapshot.self, from: data) else { continue }
            let lockURL = snapshot.id == "install" ? installLockURL : businessLockURL(snapshot.id)
            if !PosixFlock.isLockFileHeld(lockURL) {
                try? fm.removeItem(at: url)
                if snapshot.id != "install" { try? fm.removeItem(at: lockURL) }
            }
        }
    }

    func acquireBusinessLease(role: UpdateLeaseRole, id requestId: String? = nil, note: String = "") throws -> UpdateLease {
        try ensureDirectories()
        let id = requestId ?? "\(role.rawValue)-\(getpid())-\(UpdateCrypto.randomHex(6))"
        guard validLeaseId(id), id != "install" else { throw UpdateSecurityError.leaseFailed("invalid lease id") }
        let lockURL = businessLockURL(id)
        guard let lockFD = PosixFlock.openFile(lockURL) else {
            throw UpdateSecurityError.leaseFailed("cannot open lease lock")
        }
        var keepLock = false
        defer { if !keepLock { close(lockFD) } }
        // Claim the per-lease slot. A stale file from a crashed process is lockable and therefore reusable.
        guard PosixFlock.tryLock(fd: lockFD, exclusive: true) else {
            throw UpdateSecurityError.leaseFailed("lease id already active")
        }
        guard let gateFD = PosixFlock.openFile(gateURL) else {
            PosixFlock.unlock(fd: lockFD)
            throw UpdateSecurityError.leaseFailed("cannot open gate lock")
        }
        var keepGate = false
        defer { if !keepGate { close(gateFD) } }
        guard PosixFlock.tryLock(fd: gateFD, exclusive: false) else {
            PosixFlock.unlock(fd: lockFD)
            let active = activeLeases()
            let roles = active.isEmpty ? ["installOrRollback"] : active.map { $0.role }
            throw UpdateSecurityError.leaseBusy(roles)
        }
        let token = UpdateCrypto.randomHex(16)
        let snapshot = UpdateLeaseSnapshot(id: id, role: role.rawValue, pid: getpid(), token: token,
                                           acquiredAt: Date().timeIntervalSince1970, note: note)
        do {
            let data = try JSONEncoder().encode(snapshot)
            try UpdateStaging.writeAtomic(data, to: businessMetadataURL(id), permissions: 0o600)
        } catch {
            PosixFlock.unlock(fd: gateFD)
            PosixFlock.unlock(fd: lockFD)
            try? FileManager.default.removeItem(at: lockURL)
            throw UpdateSecurityError.leaseFailed("cannot persist lease: \(error)")
        }
        keepLock = true
        keepGate = true
        return UpdateLease(id: id, role: role, token: token, snapshot: snapshot, coordinator: self,
                           lockFD: lockFD, gateFD: gateFD)
    }

    fileprivate func releaseBusinessLease(id: String, lockFD: Int32, gateFD: Int32) {
        let fm = FileManager.default
        revokeChildAdmissions(leaseId: id)
        try? fm.removeItem(at: businessMetadataURL(id))
        PosixFlock.unlock(fd: lockFD)
        if lockFD >= 0 { try? fm.removeItem(at: businessLockURL(id)) }
        PosixFlock.unlock(fd: gateFD)
        if lockFD >= 0 { close(lockFD) }
        if gateFD >= 0 { close(gateFD) }
    }

    /// Installation/rollback admission. Fails immediately when any business lease, helper or another
    /// installer holds the gate. `timeoutSeconds` lets an explicit install request wait outside the
    /// critical section; it is never used as an implicit "safe" wait inside business operations.
    func acquireInstallLease(timeoutSeconds: Double = 0, note: String = "") throws -> UpdateInstallLease {
        try ensureDirectories()
        let deadline = Date().addingTimeInterval(max(0, timeoutSeconds))
        while true {
            if let lease = tryAcquireInstallLeaseOnce(note: note) { return lease }
            if Date() >= deadline {
                let active = activeLeases()
                let roles = active.isEmpty ? ["installOrRollback"] : active.map { $0.role }
                throw UpdateSecurityError.leaseBusy(roles)
            }
            usleep(20_000)
        }
    }

    private func tryAcquireInstallLeaseOnce(note: String) -> UpdateInstallLease? {
        guard let gateFD = PosixFlock.openFile(gateURL) else {
            return nil
        }
        guard PosixFlock.tryLock(fd: gateFD, exclusive: true) else {
            close(gateFD)
            return nil
        }
        guard let installFD = PosixFlock.openFile(installLockURL) else {
            PosixFlock.unlock(fd: gateFD)
            close(gateFD)
            return nil
        }
        guard PosixFlock.tryLock(fd: installFD, exclusive: true) else {
            close(installFD)
            PosixFlock.unlock(fd: gateFD)
            close(gateFD)
            return nil
        }
        let token = UpdateCrypto.randomHex(16)
        let snapshot = UpdateLeaseSnapshot(id: "install", role: "installOrRollback", pid: getpid(), token: token,
                                           acquiredAt: Date().timeIntervalSince1970, note: note)
        do {
            let data = try JSONEncoder().encode(snapshot)
            try UpdateStaging.writeAtomic(data, to: installMetadataURL, permissions: 0o600)
        } catch {
            PosixFlock.unlock(fd: installFD)
            close(installFD)
            PosixFlock.unlock(fd: gateFD)
            close(gateFD)
            return nil
        }
        return UpdateInstallLease(snapshot: snapshot, coordinator: self, installFD: installFD, gateFD: gateFD)
    }

    fileprivate func releaseInstallLease(gateFD: Int32, installFD: Int32) {
        try? FileManager.default.removeItem(at: installMetadataURL)
        PosixFlock.unlock(fd: installFD)
        try? FileManager.default.removeItem(at: installLockURL)
        PosixFlock.unlock(fd: gateFD)
        if installFD >= 0 { close(installFD) }
        if gateFD >= 0 { close(gateFD) }
    }

    // MARK: Manager -> child one-time admission

    private func childTokenHash(_ token: String) -> String {
        UpdateCrypto.sha256Hex(Data(token.utf8))
    }

    private func pendingTokenURL(_ hash: String) -> URL {
        leasesDir.appendingPathComponent("child.\(hash).pending.json")
    }

    private func consumedTokenURL(_ hash: String) -> URL {
        leasesDir.appendingPathComponent("child.\(hash).consumed")
    }

    /// Manager only: childPid must be the PID of the newly spawned child process.
    func issueChildAdmission(lease: UpdateLease, role: UpdateLeaseRole, childPid: Int32) throws -> UpdateChildAdmission {
        try ensureDirectories()
        // Do not issue tokens for a lease that is no longer live.
        guard let metadataData = try? Data(contentsOf: businessMetadataURL(lease.id)),
              let metadata = try? JSONDecoder().decode(UpdateLeaseSnapshot.self, from: metadataData),
              metadata.id == lease.id, metadata.token == lease.token, metadata.pid == getpid() else {
            throw UpdateSecurityError.childTokenInvalid
        }
        let token = UpdateCrypto.randomHex(32)
        let nonce = UpdateCrypto.randomHex(16)
        let file = UpdateChildAdmissionFile(
            schema: 1, token: token, nonce: nonce, leaseId: lease.id, leaseToken: lease.token,
            managerPid: getpid(), childPid: childPid, role: role.rawValue,
            issuedAt: Date().timeIntervalSince1970
        )
        let data = try JSONEncoder().encode(file)
        try UpdateStaging.writeAtomic(data, to: pendingTokenURL(childTokenHash(token)), permissions: 0o600)
        return UpdateChildAdmission(token: token, nonce: nonce, leaseId: lease.id, childPid: childPid, role: role)
    }

    func revokeChildAdmissions(leaseId: String) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: leasesDir, includingPropertiesForKeys: nil) else { return }
        for url in entries where url.lastPathComponent.hasPrefix("child.") && url.lastPathComponent.hasSuffix(".pending.json") {
            guard let data = try? Data(contentsOf: url),
                  let file = try? JSONDecoder().decode(UpdateChildAdmissionFile.self, from: data),
                  file.leaseId == leaseId else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// Child side: validates the one-time token, the live manager lease and the bound child PID.
    /// Atomically renames pending -> consumed, so racing/repeated presentation cannot succeed twice.
    func consumeChildAdmission(token: String, leaseId: String, childPid: Int32, expectedRole: UpdateLeaseRole? = nil) throws -> UpdateChildAdmissionFile {
        guard UpdateCrypto.isLowercaseHex(token, count: 64), validLeaseId(leaseId), childPid > 0 else {
            throw UpdateSecurityError.childTokenInvalid
        }
        let hash = childTokenHash(token)
        let pending = pendingTokenURL(hash)
        let consumed = consumedTokenURL(hash)
        let fm = FileManager.default
        if !fm.fileExists(atPath: pending.path) {
            if fm.fileExists(atPath: consumed.path) { throw UpdateSecurityError.childTokenReplayed }
            throw UpdateSecurityError.childTokenInvalid
        }
        guard let data = try? Data(contentsOf: pending),
              let file = try? JSONDecoder().decode(UpdateChildAdmissionFile.self, from: data),
              file.schema == 1, file.token == token, file.leaseId == leaseId,
              file.childPid == childPid, file.managerPid > 0,
              (expectedRole == nil || file.role == expectedRole!.rawValue) else {
            throw UpdateSecurityError.childTokenInvalid
        }
        // The manager lease must still be live and owned by the issuing manager process.
        guard let metadataData = try? Data(contentsOf: businessMetadataURL(leaseId)),
              let metadata = try? JSONDecoder().decode(UpdateLeaseSnapshot.self, from: metadataData),
              metadata.id == leaseId, metadata.token == file.leaseToken,
              metadata.pid == file.managerPid,
              PosixFlock.isLockFileHeld(businessLockURL(leaseId)),
              Self.processAlive(file.managerPid) else {
            throw UpdateSecurityError.childTokenInvalid
        }
        // Atomic single-use transition. rename(2) fails with ENOENT for every loser.
        guard rename(pending.path, consumed.path) == 0 else {
            if fm.fileExists(atPath: consumed.path) { throw UpdateSecurityError.childTokenReplayed }
            throw UpdateSecurityError.childTokenInvalid
        }
        UpdateStaging.fsyncDirectory(leasesDir)
        // Ensure a consumed marker exists even if the process dies between rename and readback.
        guard fm.fileExists(atPath: consumed.path) else { throw UpdateSecurityError.childTokenInvalid }
        return file
    }

    static func processAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Offline helper entry point. Used by the real app's worker spawn path and by QA subprocess tests.
    static func childAdmissionCLI(root: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        guard let token = environment["HUAIDJ_UPDATE_ADMISSION_TOKEN"],
              let leaseId = environment["HUAIDJ_UPDATE_ADMISSION_LEASE"] else {
            print("CHILD_REJECTED invalid")
            return 3
        }
        let coordinator = UpdateLeaseCoordinator(root: root)
        do {
            let file = try coordinator.consumeChildAdmission(token: token, leaseId: leaseId, childPid: getpid())
            print("CHILD_ADMITTED \(file.role) \(file.nonce)")
            return 0
        } catch UpdateSecurityError.childTokenReplayed {
            print("CHILD_REJECTED replayed")
            return 4
        } catch {
            print("CHILD_REJECTED \(error)")
            return 3
        }
    }
}

/// Shared gate location for the app. The business models and the secure update engine must point at
/// the same directory so a cross-process install/rollback lease blocks conversion, quality check,
/// cancel cleanup, USB format/eject and update checks in every instance (and vice versa).
enum UpdateGatePaths {
    static var root: URL {
        if let override = ProcessInfo.processInfo.environment["HUAIDJ_UPDATE_GATE_ROOT"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #if QA
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("huaidj-update-gate-qa", isDirectory: true)
        #else
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/HuaiDJ/UpdateSecurity", isDirectory: true)
        #endif
    }

    static func coordinator() -> UpdateLeaseCoordinator { UpdateLeaseCoordinator(root: root) }
}
