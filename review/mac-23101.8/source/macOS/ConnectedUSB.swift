import Foundation
import DiskArbitration
import AppKit
import IOKit

enum VolumePolicy {
    static let fatLimit: Int64 = 2_000_000_000_000
    static let fileLimit = 4_294_967_296
    static func choices(bytes: Int64, largest: Int = 0) -> [String] {
        guard bytes > 0, largest >= 0 else { return [] }
        return bytes <= fatLimit && largest < fileLimit ? ["FAT32","exFAT"] : ["exFAT"]
    }
    static func fileBytes(_ linked: Int, _ size: String) -> Int? {
        if linked > 0 { return linked }
        guard linked == 0 else { return nil }
        if size.isEmpty { return 0 }
        guard let n = Double(size), n.isFinite, n > 0, n <= Double(Int32.max) else { return nil }
        return Int((n * 1_048_576).rounded(.up))
    }
}

// A crash, lost response or disconnect must leave a durable stop, including on a new attachment.
struct FormatJournal {
    let pending: URL
    static var local: FormatJournal {
        FormatJournal(pending: URL.applicationSupportDirectory.appendingPathComponent("club.huaidj.toolbox/usb-pending-v1"))
    }
    var blocked: Bool {
        var st = stat()
        return lstat(pending.path, &st) == 0 || errno != ENOENT
    }
    func reserve(_ disk: USBDevice, _ format: String) -> Bool {
        guard let v = disk.target else { return false }
        do {
            try FileManager.default.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions:0o700])
            // O_EXCL is the cross-process admission check, not a check-then-overwrite.
            let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            let data = Data("\(disk.registry) \(disk.bytes) \(v.uuid) \(v.identifier) \(v.offset) \(v.size) \(format)\n".utf8)
            return data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) == data.count } && fsync(fd) == 0
        } catch { return false }
    }
    func release() -> Bool { unlink(pending.path) == 0 }
}

final class FormatPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var live = true
    private let deadline: ContinuousClock.Instant
    private let disk: USBDevice
    private let format: String
    init(_ disk: USBDevice, _ format: String, deadline: ContinuousClock.Instant) {
        self.disk=disk; self.format=format; self.deadline=deadline
    }
    func invalidate() { lock.lock(); live=false; lock.unlock() }
    func take(_ device: USBDevice, _ fs: String) -> Bool {
        lock.lock(); defer { live=false; lock.unlock() }
        return live && disk == device && format == fs && ContinuousClock.now < deadline
    }
    var expired: Bool { ContinuousClock.now >= deadline }
}

// Snapshot the physical device and its data partitions, without mounting anything.
struct USBDevice: Equatable, Identifiable {
    struct Volume: Equatable {
        let identifier, name, format: String
        var uuid = "", mount = ""
        var size: Int64 = 0, offset: Int64 = 0
        var eligible = false
    }
    let id, model: String
    let bytes: Int64
    let volumes: [Volume]
    var registry: UInt64 = 0
    var canEject = false, canWrite = false
    var blockSize: Int64 = 0
    var scheme = ""
    var target: Volume? {
        guard canEject, canWrite, registry != 0, volumes.count == 1, let v = volumes.first, v.eligible,
              [512,4096].contains(blockSize), bytes % blockSize == 0,
              v.size > 0, v.offset > 0, v.offset % blockSize == 0, v.size % blockSize == 0, v.offset <= bytes, v.size <= bytes - v.offset else { return nil }
        return v
    }
    var title: String { volumes.count == 1 && !volumes[0].name.isEmpty ? volumes[0].name : model }
    var detail: String {
        ([id, ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)] +
            volumes.map { v in
                [volumes.count > 1 ? v.name : "", v.format].filter { !$0.isEmpty }.joined(separator: " ")
            }).joined(separator: "   ·   ")
    }
}

enum USBInventory {
    typealias Record = [String: Any]
    enum Failure: Error { case unavailable, invalid }
    struct Snapshot: Equatable {
        var devices: [USBDevice] = []
        var partial = false
    }

    fileprivate static func read(_ arguments: [String]) throws -> Record {
        #if QA
        throw Failure.unavailable
        #else
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? Record
        else { throw Failure.unavailable }
        return result
        #endif
    }

    static func identity(_ id: String) -> UInt64 {
        guard let query = IOBSDNameMatching(kIOMainPortDefault, 0, id) else { return 0 }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, query)
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        var key: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(service, &key) == KERN_SUCCESS ? key : 0
    }
    fileprivate static func whole(_ data: Record) -> Bool? {
        (data["WholeDisk"] ?? data["Whole"]) as? Bool
    }
    fileprivate static func safe(_ data: Record) -> Bool {
        ["Internal","OSInternalMedia","Bootable","SystemImage","RAIDMaster","RAIDSlice"].allSatisfy { data[$0] as? Bool == false }
            && data["Encrypted"] as? Bool != true && data["System"] as? Bool != true
            && data["APFSVolumeRole"] == nil && data["CoreStorageLogicalVolumeUUID"] == nil
            && data["Booter"] as? Bool != true && data["BusProtocol"] as? String == "USB"
    }
    static func scan() throws -> Snapshot {
        let list = try read(["list", "-plist", "external", "physical"])
        return try decode(list, identify: identity) { try read(["info", "-plist", $0]) }
    }

    static func decode(_ list: Record, identify: (String) -> UInt64 = { _ in 0 }, info: (String) throws -> Record) throws -> Snapshot {
        guard let entries = list["AllDisksAndPartitions"] as? [Record] else { throw Failure.invalid }
        var result = Snapshot(), seen = Set<String>()
        for entry in entries {
            guard let id = entry["DeviceIdentifier"] as? String,
                  id.range(of: #"\Adisk[0-9]{1,6}\z"#, options: .regularExpression) != nil,
                  seen.insert(id).inserted else { result.partial = true; continue }
            do {
                let key = identify(id)
                let disk = try info(id)
                guard disk["DeviceIdentifier"] as? String == id, whole(disk) == true,
                      disk["Internal"] as? Bool == false, disk["VirtualOrPhysical"] as? String == "Physical",
                      let bus = disk["BusProtocol"] as? String else { throw Failure.invalid }
                guard bus == "USB", disk["OpticalDeviceType"] == nil else { continue }
                guard let size = (disk["TotalSize"] as? NSNumber)?.int64Value, size > 0 else { continue }
                var volumes = [USBDevice.Volume]()
                let parts = entry["Partitions"] as? [Record] ?? []
                if parts.isEmpty {
                    volumes.append(volume(id, disk))
                } else {
                    var used = Set<String>()
                    for partition in parts where partition["Content"] as? String != "EFI" {
                        guard let part = partition["DeviceIdentifier"] as? String,
                              part.range(of: "\\A" + id + "s[0-9]{1,6}\\z", options: .regularExpression) != nil,
                              used.insert(part).inserted else { result.partial = true; continue }
                        guard let details = try? info(part), details["DeviceIdentifier"] as? String == part,
                              details["ParentWholeDisk"] as? String == id, details["Internal"] as? Bool == false,
                              whole(details) == false else { result.partial = true; continue }
                        volumes.append(volume(part, details))
                    }
                }
                let model = text(disk["MediaName"])
                guard key == identify(id) else { throw Failure.invalid }
                let eject = key != 0 && safe(disk) && disk["Ejectable"] as? Bool == true
                let sector = (disk["DeviceBlockSize"] as? NSNumber)?.int64Value ?? 0
                let write = id != "disk0" && disk["RemovableMedia"] as? Bool == true && disk["WritableMedia"] as? Bool == true
                    && ["FDisk_partition_scheme","GUID_partition_scheme"].contains(text(disk["Content"]))
                result.devices.append(USBDevice(id: id, model: model.isEmpty ? "USB 存储设备" : model,
                                                bytes: size, volumes: volumes, registry: key, canEject: eject, canWrite: write, blockSize: sector, scheme: text(disk["Content"])))
            } catch { result.partial = true }
        }
        return result
    }

    private static func text(_ value: Any?) -> String {
        guard let s = value as? String else { return "" }
        return String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(128))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate static func volume(_ id: String, _ data: Record) -> USBDevice.Volume {
        let type = text(data["FilesystemType"])
        let label = text(data["FilesystemName"])
        let format = type.lowercased() == "exfat" ? "exFAT" :
            label.uppercased().contains("FAT32") ? "FAT32" :
            !label.isEmpty ? label : !type.isEmpty ? type : "格式未知"
        let uuid = UUID(uuidString: text(data["VolumeUUID"]))?.uuidString ?? ""
        let mount = data["MountPoint"] as? String ?? ""
        let eligible = safe(data) && whole(data) == false && data["PartitionMapPartition"] as? Bool == true
            && data["WritableMedia"] as? Bool == true && data["WritableVolume"] as? Bool == true
            && !mount.contains("..") && !Bundle.main.bundlePath.hasPrefix(mount+"/")
            && mount.hasPrefix("/Volumes/") && URL(fileURLWithPath: mount).standardizedFileURL.pathComponents.count == 3
            && !uuid.isEmpty && (type.lowercased() == "exfat" || (type.lowercased() == "msdos" && format == "FAT32"))
        return USBDevice.Volume(identifier: id, name: text(data["VolumeName"]), format: format, uuid: uuid, mount: mount,
                                size: ((data["TotalSize"] ?? data["Size"]) as? NSNumber)?.int64Value ?? 0,
                                offset: ((data["PartitionMapPartitionOffset"] ?? data["PartitionMapPartitionOffsetInBytes"] ?? data["PartitionOffset"]) as? NSNumber)?.int64Value ?? 0, eligible: eligible)
    }
}

// Disk Arbitration also reports disks without a mount point. Never mount them to inspect them.
private func changedUSB(_ disk: DADisk, _ context: UnsafeMutableRawPointer?) {
    NotificationCenter.default.post(name: USBEvents.changed, object: nil)
}
final class USBEvents {
    static let changed = Notification.Name("HuaiDJUSBInventoryChanged")
    private let session: DASession
    init?() {
        guard let session = DASessionCreate(nil) else { return nil }
        self.session = session
        DARegisterDiskAppearedCallback(session, nil, changedUSB, nil)
        DARegisterDiskDisappearedCallback(session, nil, changedUSB, nil)
        DASessionSetDispatchQueue(session, .main)
    }
    deinit { DASessionSetDispatchQueue(session, nil) }
}

enum USBAction: Equatable {
    case eject, format(String)
    enum Outcome: Equatable { case changed, inUse, detached, locked, uncertain, done }
    typealias Record = USBInventory.Record
    func arguments(_ disk: USBDevice, _ lookup: (String) throws -> Record) throws -> [String] {
        guard disk.canEject, disk.registry != 0 else { throw USBInventory.Failure.invalid }
        switch self {
        case .eject: return ["eject", disk.id]
        case .format(let fs):
            guard let volume = disk.target, VolumePolicy.choices(bytes: disk.bytes).contains(fs) else { throw USBInventory.Failure.invalid }
            let actual = try lookup(volume.uuid)
            guard actual["ParentWholeDisk"] as? String == disk.id,
                  actual["DeviceIdentifier"] as? String == volume.identifier,
                  USBInventory.volume(volume.identifier, actual) == volume else { throw USBInventory.Failure.invalid }
            return ["eraseVolume", fs, "HUAIDJ", volume.uuid]
        }
    }
    func verified(_ disk: USBDevice, _ next: USBInventory.Snapshot, _ key: UInt64) -> Bool {
        guard !next.partial else { return false }
        switch self {
        case .eject: return key == 0 && !next.devices.contains { $0.registry == disk.registry || $0.id == disk.id }
        case .format(let fs):
            guard key == disk.registry, let old = disk.target,
                  let found = next.devices.first(where: { $0.id == disk.id && $0.registry == key && $0.bytes == disk.bytes }),
                  found.scheme == disk.scheme, found.blockSize == disk.blockSize, found.model == disk.model,
                  let new = found.target, next.devices.flatMap(\.volumes).filter({ $0.uuid == new.uuid }).count == 1 else { return false }
            return new.format == fs && new.name == "HUAIDJ" && new.uuid != old.uuid
                && new.identifier == old.identifier && new.offset == old.offset && new.size == old.size
        }
    }
    // Only readback is polled. A launched erase is never replayed.
    func perform(_ disk: USBDevice, permit: FormatPermit? = nil, journal: FormatJournal = .local,
                 scan: () throws -> USBInventory.Snapshot = USBInventory.scan,
                 identity: (String) -> UInt64 = USBInventory.identity,
                 lookup: (String) throws -> Record = { try USBInventory.read(["info","-plist",$0]) },
                 execute: ([String]) throws -> Bool = USBAction.execute,
                 pause: () -> Void = { Thread.sleep(forTimeInterval:0.4) }) -> Outcome {
        let args: [String]
        do {
            let current = try scan()
            guard !current.partial, current.devices.filter({ $0.id == disk.id }) == [disk] else { return .changed }
            if case .format = self {
                guard let v=disk.target, current.devices.flatMap(\.volumes).filter({ $0.uuid == v.uuid }).count == 1,
                      !journal.blocked else { return .locked }
            }
            args = try arguments(disk, lookup)
            guard identity(disk.id) == disk.registry else { return .changed }
        } catch { return .changed }
        if case .format(let fs) = self {
            guard let v = disk.target, let permit, !Task.isCancelled, permit.take(disk,fs) else { return .changed }
            // A normal unmount is the OS veto for open files. Never escalate to force.
            do {
                guard try execute(["unmount",v.uuid]) else { return .inUse }
            } catch { return .inUse }
            do {
                let detached = try scan()
                guard !detached.partial, let parent = detached.devices.first(where: { $0.id == disk.id }),
                      parent.registry == disk.registry, parent.bytes == disk.bytes, parent.model == disk.model,
                      parent.scheme == disk.scheme, parent.blockSize == disk.blockSize, parent.canWrite, parent.canEject,
                      parent.volumes.count == 1, let part = parent.volumes.first, part.mount.isEmpty,
                      part.identifier == v.identifier, part.uuid == v.uuid, part.offset == v.offset, part.size == v.size,
                      detached.devices.flatMap(\.volumes).filter({ $0.uuid == v.uuid }).count == 1 else { return .detached }
                let detail=try lookup(v.uuid)
                let probe=USBInventory.volume(v.identifier,detail)
                guard USBInventory.safe(detail), USBInventory.whole(detail) == false,
                      detail["ParentWholeDisk"] as? String == disk.id,
                      detail["DeviceIdentifier"] as? String == v.identifier,
                      detail["WritableMedia"] as? Bool == true, detail["PartitionMapPartition"] as? Bool == true,
                      probe.mount.isEmpty, probe.uuid == v.uuid, probe.offset == v.offset, probe.size == v.size,
                      !permit.expired, !Task.isCancelled, identity(disk.id) == disk.registry else { return .detached }
            } catch { return .detached }
            guard journal.reserve(disk,fs) else { return .locked }
            guard identity(disk.id) == disk.registry, !permit.expired, !Task.isCancelled else {
                return journal.release() ? .detached : .locked
            }
        }
        let success: Bool
        do { success = try execute(args) } catch { return .uncertain }
        // Never clear a failed command's reservation based just on a plausible-looking mount.
        for i in 0..<5 {
            if let next = try? scan(), verified(disk, next, identity(disk.id)), success {
                if self != .eject && !journal.release() { return .uncertain }
                return .done
            }
            if i < 4 { pause() }
        }
        return .uncertain
    }
    private static func execute(_ args: [String]) throws -> Bool {
        #if QA
        // Test builds have no route to any device command.
        throw USBInventory.Failure.unavailable
        #else
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationReason == .exit && task.terminationStatus == 0
        #endif
    }
}
