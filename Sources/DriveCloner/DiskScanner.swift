import Foundation

/// Finds the physical drives on this Mac by asking diskutil.
enum DiskScanner {
    struct ScanResult: Sendable {
        let disks: [DiskInfo]
        let bootDiskID: String?
        /// Notes about disks that were left out of the list, e.g. a mounted
        /// disk image whose file is missing.
        let notices: [String]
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
        let missingImages = diskImagesWithMissingFile()
        let list = try plist(["list", "-plist"])
        let entries = (list["AllDisksAndPartitions"] as? [[String: Any]]) ?? []
        var notices: [String] = []

        // For APFS containers, collect the volumes per physical store.
        // Example: physical store "disk0s2" -> [MacBookPro HD]
        var containerVolumes: [String: [DiskVolume]] = [:]
        for entry in entries {
            guard let stores = entry["APFSPhysicalStores"] as? [[String: Any]],
                  let volumes = entry["APFSVolumes"] as? [[String: Any]] else { continue }
            var list: [DiskVolume] = []
            for volume in volumes {
                // Skip the snapshot entries (disk1s5s1) of a mounted volume.
                if let dev = volume["DeviceIdentifier"] as? String,
                   dev.range(of: "^disk[0-9]+s[0-9]+s[0-9]+$", options: .regularExpression) != nil { continue }
                // A sealed system volume is mounted through a snapshot, and
                // diskutil reports that mount point under MountedSnapshots.
                var mountPoint = nonEmpty(volume["MountPoint"] as? String)
                if mountPoint == nil,
                   let snapshots = volume["MountedSnapshots"] as? [[String: Any]] {
                    mountPoint = snapshots.compactMap { nonEmpty($0["SnapshotMountPoint"] as? String) }.first
                }
                // Skip macOS internal support volumes to keep the list short.
                if let mountPoint = mountPoint, mountPoint.hasPrefix("/System/Volumes/") { continue }
                if isTrue(volume["OSInternal"]) && mountPoint != "/" { continue }
                let name = nonEmpty(volume["VolumeName"] as? String) ?? "Volume"
                let dev = (volume["DeviceIdentifier"] as? String) ?? "\(entry["DeviceIdentifier"] as? String ?? "disk")-\(list.count)"
                if list.contains(where: { $0.id == dev }) { continue }
                // Every APFS volume reports the whole container size, so it is
                // not shown as the size of the single volume.
                list.append(DiskVolume(id: dev, name: name, size: 0, content: "APFS", mountPoint: mountPoint))
            }
            for store in stores {
                if let dev = store["DeviceIdentifier"] as? String {
                    containerVolumes[dev] = list
                }
            }
        }

        var disks: [DiskInfo] = []
        for entry in entries {
            // APFS container entries have APFSPhysicalStores and are not whole drives.
            guard entry["APFSPhysicalStores"] == nil,
                  let id = entry["DeviceIdentifier"] as? String else { continue }
            guard let info = infoForDisk(id) else { continue }
            let wholeDisk = info["WholeDisk"] == nil ? true : isTrue(info["WholeDisk"])
            guard wholeDisk else { continue }
            let virtualOrPhysical = (info["VirtualOrPhysical"] as? String) ?? ""
            let rawBus = (info["BusProtocol"] as? String) ?? ""
            let contentRaw = (info["Content"] as? String) ?? ""
            let usbInfo = usbMap[id]
            let bus = rawBus.isEmpty && usbInfo != nil ? "USB" : rawBus
            // Skip disk images and other virtual disks, but keep every physical
            // drive and every drive that the USB list knows about.
            let isDiskImage = bus == "Disk Image" || contentRaw == "Disk Image" || contentRaw == "Apple_Disk_Image"
                || (virtualOrPhysical == "Virtual" && usbInfo == nil && bus.uppercased() != "USB")
            if isDiskImage {
                // Do not show mounted disk images. If the image file is gone,
                // say so in the activity log so the user knows why it is not listed.
                if let name = missingImages[id] {
                    notices.append("Drive \(id) is not shown: it is a disk image whose file is missing (\(name)).")
                }
                continue
            }
            if virtualOrPhysical != "Physical" && usbInfo == nil && bus.uppercased() != "USB" { continue }

            var volumes: [String] = []
            var partitions: [DiskPartition] = []
            if let rawPartitions = entry["Partitions"] as? [[String: Any]] {
                for partition in rawPartitions {
                    guard let dev = partition["DeviceIdentifier"] as? String else { continue }
                    let pSize = int64(partition["Size"]) ?? 0
                    let pContent = (partition["Content"] as? String) ?? ""
                    // Ask diskutil for the file system name (ExFAT, NTFS, ext4,
                    // and so on). APFS containers have no file system of their own.
                    let partInfo: [String: Any]? = (pContent == "Apple_APFS" || pContent == "Apple_APFS_Container")
                        ? nil : infoForDisk(dev)
                    let pFilesystem = nonEmpty(partInfo?["FilesystemName"] as? String)
                    let pMount = nonEmpty(partition["MountPoint"] as? String)
                        ?? nonEmpty(partInfo?["MountPoint"] as? String)
                    let pName = nonEmpty(partition["VolumeName"] as? String)
                        ?? nonEmpty(partInfo?["VolumeName"] as? String)

                    var childVolumes: [DiskVolume] = []
                    if let nested = partition["Volumes"] as? [[String: Any]] {
                        for (index, volume) in nested.enumerated() {
                            let m = nonEmpty(volume["MountPoint"] as? String)
                            if let m = m, m.hasPrefix("/System/Volumes/") { continue }
                            let vname = nonEmpty(volume["VolumeName"] as? String) ?? "Volume"
                            let vid = (volume["DeviceIdentifier"] as? String) ?? "\(dev)-\(index)"
                            let vContent = (volume["Content"] as? String) ?? ""
                            childVolumes.append(DiskVolume(id: vid, name: vname,
                                                           size: int64(volume["Size"]) ?? 0,
                                                           content: vContent, mountPoint: m))
                        }
                    }
                    if let list = containerVolumes[dev] {
                        for volume in list where !childVolumes.contains(where: { $0.id == volume.id }) {
                            childVolumes.append(volume)
                        }
                    }

                    let title = pName ?? DiskContent.friendly(pContent, filesystem: pFilesystem)
                    partitions.append(DiskPartition(
                        id: dev,
                        name: title,
                        size: pSize,
                        content: pContent,
                        filesystem: pFilesystem,
                        mountPoint: childVolumes.isEmpty ? pMount : nil,
                        volumes: childVolumes
                    ))

                    if childVolumes.isEmpty {
                        if pMount != nil, let name = pName, !volumes.contains(name) {
                            volumes.append(name)
                        }
                    } else {
                        for volume in childVolumes where volume.mountPoint != nil {
                            if !volumes.contains(volume.name) { volumes.append(volume.name) }
                        }
                    }
                }
            }

            let size = int64(info["TotalSize"]) ?? int64(entry["Size"]) ?? 0
            let name = nonEmpty(info["MediaName"] as? String)
                ?? nonEmpty(info["VolumeName"] as? String)
                ?? "Unknown drive"
            let internalDisk = usbInfo == nil && isTrue(info["Internal"])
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
                partitions: partitions,
                isWritable: writable,
                usbSerial: usbInfo?.serial,
                usbLocation: usbInfo?.location
            ))
        }

        disks.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        return ScanResult(disks: disks, bootDiskID: bootID, notices: notices)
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

    /// Mounted disk images whose image file no longer exists on disk.
    /// Returns the image path for each whole disk identifier (e.g. "disk9").
    /// The system uses this case when an image is attached and its file is
    /// then moved or deleted. The image cannot be read or copied.
    private static func diskImagesWithMissingFile() -> [String: String] {
        guard let data = try? runTool("/usr/bin/hdiutil", ["info", "-plist"]),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = object as? [String: Any],
              let images = root["images"] as? [[String: Any]] else {
            return [:]
        }
        let fm = FileManager.default
        var result: [String: String] = [:]
        for image in images {
            guard let path = image["image-path"] as? String, !path.isEmpty,
                  !fm.fileExists(atPath: path),
                  let entities = image["system-entities"] as? [[String: Any]] else { continue }
            for entity in entities {
                guard let dev = entity["dev-entry"] as? String else { continue }
                let id = (dev as NSString).lastPathComponent
                if id.range(of: "^disk[0-9]+$", options: .regularExpression) != nil {
                    result[id] = path
                }
            }
        }
        return result
    }

    private static func plist(_ args: [String]) throws -> [String: Any] {
        let data = try runDiskutil(args)
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else {
            throw ScanError.badOutput
        }
        return dict
    }

    /// diskutil info with retries: a USB stick or a drive in a USB dock can be
    /// slow to wake when the scan starts.
    private static func infoForDisk(_ id: String) -> [String: Any]? {
        for attempt in 0..<4 {
            if let info = try? plist(["info", "-plist", "/dev/\(id)"]) { return info }
            if attempt < 3 { usleep(350_000) }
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
