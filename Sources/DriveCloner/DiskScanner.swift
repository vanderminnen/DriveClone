import Foundation

/// Finds the physical drives on this Mac by asking diskutil.
enum DiskScanner {
    struct ScanResult: Sendable {
        let disks: [DiskInfo]
        let bootDiskID: String?
    }

    enum ScanError: LocalizedError {
        case commandFailed(String)
        case badOutput

        var errorDescription: String? {
            switch self {
            case .commandFailed(let command): return "The disk tool failed: \(command)"
            case .badOutput: return "The disk tool returned data that could not be read."
            }
        }
    }

    struct USBDetails: Sendable {
        let serial: String?
        let location: String?
    }

    static func scan() throws -> ScanResult {
        let bootID = bootDiskID()
        let usbMap = usbDetailsByBSDName()
        let list = try plist(["list", "-plist"])
        let entries = (list["AllDisksAndPartitions"] as? [[String: Any]]) ?? []

        // For APFS containers, collect the mounted volume names per physical store.
        // Example: physical store "disk0s2" -> ["MacBookPro HD", ...]
        var containerVolumes: [String: [String]] = [:]
        for entry in entries {
            guard let stores = entry["APFSPhysicalStores"] as? [[String: Any]],
                  let volumes = entry["APFSVolumes"] as? [[String: Any]] else { continue }
            var names: [String] = []
            for volume in volumes {
                guard let mountPoint = volume["MountPoint"] as? String, !mountPoint.isEmpty else { continue }
                // Skip macOS internal support volumes to keep the list short.
                if mountPoint.hasPrefix("/System/Volumes/") { continue }
                let name = nonEmpty(volume["VolumeName"] as? String) ?? "Volume"
                if !names.contains(name) { names.append(name) }
            }
            for store in stores {
                if let dev = store["DeviceIdentifier"] as? String {
                    containerVolumes[dev] = names
                }
            }
        }

        var disks: [DiskInfo] = []
        for entry in entries {
            // APFS container entries have APFSPhysicalStores and are not whole drives.
            guard entry["APFSPhysicalStores"] == nil,
                  let id = entry["DeviceIdentifier"] as? String else { continue }
            guard let info = infoForDisk(id) else { continue }
            guard isTrue(info["WholeDisk"]),
                  (info["VirtualOrPhysical"] as? String) == "Physical" else { continue }

            var volumes: [String] = []
            if let partitions = entry["Partitions"] as? [[String: Any]] {
                for partition in partitions {
                    guard let dev = partition["DeviceIdentifier"] as? String else { continue }
                    collectMountedVolume(partition, into: &volumes)
                    if let nested = partition["Volumes"] as? [[String: Any]] {
                        for volume in nested {
                            collectMountedVolume(volume, into: &volumes)
                        }
                    }
                    if let names = containerVolumes[dev] {
                        for name in names where !volumes.contains(name) {
                            volumes.append(name)
                        }
                    }
                }
            }

            let size = int64(info["TotalSize"]) ?? int64(entry["Size"]) ?? 0
            let name = nonEmpty(info["MediaName"] as? String)
                ?? nonEmpty(info["VolumeName"] as? String)
                ?? "Unknown drive"
            let bus = (info["BusProtocol"] as? String) ?? ""
            let internalDisk = isTrue(info["Internal"])
            let removable = isTrue(info["RemovableMedia"]) || isTrue(info["Ejectable"])
            let writable = info["WritableMedia"] == nil ? true : isTrue(info["WritableMedia"])
            let content = (info["Content"] as? String) ?? (entry["Content"] as? String) ?? ""

            disks.append(DiskInfo(
                id: id,
                name: name,
                size: size,
                isInternal: internalDisk,
                isBootDisk: id == bootID,
                isRemovable: removable,
                busProtocol: bus,
                content: content,
                volumes: volumes,
                isWritable: writable,
                usbSerial: usbMap[id]?.serial,
                usbLocation: usbMap[id]?.location
            ))
        }

        disks.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        return ScanResult(disks: disks, bootDiskID: bootID)
    }

    /// Returns the physical whole disk that holds the running macOS.
    /// The boot volume can live on a synthesized APFS container (disk1), which
    /// sits on a partition of the physical disk (disk0s2 -> disk0).
    static func bootDiskID() -> String? {
        guard let root = try? plist(["info", "-plist", "/"]) else { return nil }
        var current = (root["ParentWholeDisk"] as? String) ?? (root["DeviceIdentifier"] as? String)
        for _ in 0..<5 {
            guard let id = current else { return nil }
            guard let info = try? plist(["info", "-plist", "/dev/\(id)"]) else { return id }
            if (info["VirtualOrPhysical"] as? String) == "Physical" { return id }
            if let stores = info["APFSPhysicalStores"] as? [[String: Any]],
               let store = stores.first?["APFSPhysicalStore"] as? String {
                let parent = store.replacingOccurrences(of: "s[0-9]+$", with: "", options: .regularExpression)
                if parent != id { current = parent; continue }
            }
            if let parent = info["ParentWholeDisk"] as? String, parent != id {
                current = parent
                continue
            }
            return id
        }
        return current
    }

    // MARK: - Helpers

    private static func collectMountedVolume(_ dict: [String: Any], into volumes: inout [String]) {
        guard let mountPoint = dict["MountPoint"] as? String, !mountPoint.isEmpty else { return }
        if mountPoint.hasPrefix("/System/Volumes/") { return }
        if isTrue(dict["OSInternal"]) && mountPoint != "/" { return }
        let name = nonEmpty(dict["VolumeName"] as? String) ?? "Volume"
        if !volumes.contains(name) { volumes.append(name) }
    }

    private static func plist(_ args: [String]) throws -> [String: Any] {
        let data = try runDiskutil(args)
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else {
            throw ScanError.badOutput
        }
        return dict
    }

    /// diskutil info with one retry: a drive in a USB dock can be slow to wake.
    private static func infoForDisk(_ id: String) -> [String: Any]? {
        for attempt in 0..<2 {
            if let info = try? plist(["info", "-plist", "/dev/\(id)"]) { return info }
            if attempt == 0 { usleep(400_000) }
        }
        return nil
    }

    /// Reads drive serial numbers and USB location IDs from the USB device list.
    /// A drive in a dock or USB enclosure appears there with its disk name
    /// ("bsd_name"). Returns an empty map when there is no USB drive.
    static func usbDetailsByBSDName() -> [String: USBDetails] {
        guard let data = try? runTool("/usr/sbin/system_profiler", ["-json", "SPUSBDataType"]),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var result: [String: USBDetails] = [:]
        func walk(_ object: Any) {
            if let list = object as? [Any] {
                for item in list { walk(item) }
                return
            }
            guard let dict = object as? [String: Any] else { return }
            if let bsd = dict["bsd_name"] as? String, !bsd.isEmpty {
                result[bsd] = USBDetails(
                    serial: nonEmpty(dict["serial_num"] as? String),
                    location: nonEmpty(dict["location_id"] as? String)
                )
            }
            if let items = dict["_items"] { walk(items) }
        }
        walk(root)
        return result
    }

    private static func runDiskutil(_ args: [String]) throws -> Data {
        try runTool("/usr/sbin/diskutil", args)
    }

    private static func runTool(_ path: String, _ args: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            throw ScanError.commandFailed("\(path) \(args.joined(separator: " "))")
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        _ = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw ScanError.commandFailed("\(path) \(args.joined(separator: " "))")
        }
        return data
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func isTrue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        return false
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let intValue = value as? Int64 { return intValue }
        if let string = value as? String { return Int64(string) }
        return nil
    }
}
