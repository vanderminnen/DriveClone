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
        switch content {
        case "GUID_partition_scheme": return "GUID Partition Map"
        case "FDisk_partition_scheme": return "Master Boot Record"
        case "Apple_partition_scheme": return "Apple Partition Map"
        case "": return "No partition map"
        default: return content
        }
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
