import Foundation

/// One physical drive found on this Mac.
struct DiskInfo: Identifiable, Hashable, Sendable {
    let id: String            // e.g. "disk4"
    let name: String          // model name or volume name
    let size: Int64           // bytes
    let isInternal: Bool
    let isBootDisk: Bool
    let isRemovable: Bool
    let busProtocol: String
    let content: String       // partition scheme, as reported by diskutil
    let volumes: [String]     // names of mounted user volumes
    let partitions: [DiskPartition] // partitions and volumes on this drive
    let isWritable: Bool
    let usbSerial: String?    // USB serial number of the dock or drive, when known
    let usbLocation: String?  // USB location ID, when known

    var deviceNode: String { "/dev/" + id }
    var rawDeviceNode: String { "/dev/r" + id }

    /// True for a drive that is connected over USB, such as a drive in a dock.
    var isExternalUSB: Bool { !isInternal && busProtocol == "USB" }

    var serialText: String? {
        guard let serial = usbSerial?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty else {
            return nil
        }
        return serial
    }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var locationText: String {
        let base = isInternal ? "Internal" : "External"
        if busProtocol.isEmpty || busProtocol == "Disk Image" { return base }
        return "\(base) · \(busProtocol)"
    }

    var contentText: String {
        DiskContent.friendly(content)
    }

    /// Number of volumes inside the partitions of this drive.
    var volumeCount: Int {
        partitions.reduce(0) { $0 + $1.volumes.count }
    }

    /// Short summary for a collapsed drive, e.g. "2 partitions · 1 volume".
    var partitionSummary: String {
        let p = partitions.count
        var parts = ["\(p) partition\(p == 1 ? "" : "s")"]
        let v = volumeCount
        if v > 0 { parts.append("\(v) volume\(v == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

/// Plain names for diskutil partition and file system types.
enum DiskContent {
    static func friendly(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch key {
        case "": return "No partition map"
        case "GUID_partition_scheme": return "GUID Partition Map"
        case "FDisk_partition_scheme": return "Master Boot Record"
        case "Apple_partition_scheme": return "Apple Partition Map"
        case "Apple_APFS", "Apple_APFS_Container": return "APFS container"
        case "EFI": return "EFI system partition"
        case "Apple_HFS": return "Mac OS Extended (HFS+)"
        case "Apple_Boot": return "Apple boot partition"
        case "Apple_CoreStorage": return "Core Storage"
        case "Apple_RAID": return "Apple RAID"
        case "Microsoft Basic Data": return "Microsoft basic data"
        case "Windows_NTFS": return "Windows NTFS"
        case "Windows_FAT_32": return "Windows FAT32"
        case "Linux Filesystem": return "Linux filesystem"
        case "Linux Swap": return "Linux swap"
        case "Linux LVM": return "Linux LVM"
        case "Linux_RAID": return "Linux RAID"
        default: return key.replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// A volume inside a partition, for example an APFS volume in a container.
struct DiskVolume: Identifiable, Hashable, Sendable {
    let id: String            // e.g. "disk1s5"
    let name: String          // volume name
    let size: Int64           // bytes, 0 when the size is not known on its own
    let content: String       // file system, e.g. "APFS"
    let mountPoint: String?   // where it is mounted, nil when not mounted

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var detailText: String {
        var parts: [String] = []
        if size > 0 { parts.append(sizeText) }
        if !content.isEmpty { parts.append(DiskContent.friendly(content)) }
        if let mountPoint = mountPoint {
            parts.append("Mounted at \(mountPoint)")
        } else {
            parts.append("Not mounted")
        }
        return parts.joined(separator: " · ")
    }
}

/// A partition on a drive, with any volumes inside it.
struct DiskPartition: Identifiable, Hashable, Sendable {
    let id: String            // e.g. "disk0s1"
    let name: String          // volume name, or the type when it has no name
    let size: Int64           // bytes
    let content: String       // partition type, as reported by diskutil
    let mountPoint: String?   // where it is mounted, nil when not mounted
    let volumes: [DiskVolume] // volumes inside this partition (for example an APFS container)

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var contentText: String { DiskContent.friendly(content) }

    var detailText: String {
        var parts = [sizeText]
        if volumes.isEmpty {
            if !content.isEmpty { parts.append(contentText) }
            if let mountPoint = mountPoint {
                parts.append("Mounted at \(mountPoint)")
            } else {
                parts.append("Not mounted")
            }
        } else {
            if !content.isEmpty { parts.append(contentText) }
            parts.append("\(volumes.count) volume\(volumes.count == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }
}

/// What to write to the target drive when the user formats it.
struct FormatSpec: Sendable, Equatable {
    let scheme: String   // "GPT" or "MBR"
    let format: String   // "Free Space", "ExFAT", "MS-DOS FAT32", "APFS"
    let name: String     // volume name
}

/// The file format for a saved drive image.
///
/// Every format holds the same bytes as the raw drive, so the image can be used
/// as the disk of a virtual machine. Raw needs no other tool; the virtual
/// machine formats are converted from the raw copy with qemu-img.
enum ImageFormat: String, CaseIterable, Identifiable, Sendable {
    case raw = "img"
    case qcow2
    case vmdk
    case vdi
    case vhdx

    var id: String { rawValue }
    var fileExtension: String { rawValue }

    /// True when the format needs a conversion step after the raw copy.
    var needsConversion: Bool { self != .raw }

    /// Short name used in progress messages, e.g. "QCOW2".
    var shortName: String { rawValue.uppercased() }

    var title: String {
        switch self {
        case .raw: return "Raw disk image (.img)"
        case .qcow2: return "QEMU / UTM (.qcow2)"
        case .vmdk: return "VMware / VirtualBox (.vmdk)"
        case .vdi: return "VirtualBox (.vdi)"
        case .vhdx: return "Hyper-V (.vhdx)"
        }
    }

    var detail: String {
        switch self {
        case .raw:
            return "Plain bit-for-bit copy of the drive. Use it as an existing disk in UTM or QEMU. No extra tool needed."
        case .qcow2:
            return "Virtual disk for UTM and QEMU. Empty areas of the drive are not stored, so the file can be smaller than the drive."
        case .vmdk:
            return "Virtual disk for VMware Fusion, VMware Workstation and VirtualBox."
        case .vdi:
            return "Virtual disk for VirtualBox."
        case .vhdx:
            return "Virtual disk for Hyper-V and Windows virtual machines."
        }
    }
}

/// A read of the helper's status file.
struct CloneStatus: Sendable {
    var state: String = ""
    var copied: Int64 = 0
    var total: Int64 = 0

    init?(url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var parsed = CloneStatus()
        var sawState = false
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0]
            let value = String(parts[1])
            switch key {
            case "state": parsed.state = value; sawState = true
            case "copied": parsed.copied = Int64(value) ?? 0
            case "total": parsed.total = Int64(value) ?? 0
            default: break
            }
        }
        guard sawState else { return nil }
        self = parsed
    }

    init() {}
}

/// Safe quoting for /bin/sh.
enum Shell {
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
