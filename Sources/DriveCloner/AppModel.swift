import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    // Drives
    @Published var disks: [DiskInfo] = []
    @Published var sourceID: String?
    @Published var targetID: String?
    @Published var isScanning = false
    @Published var scanError: String?

    // Work in progress
    @Published var isBusy = false
    @Published var showsProgress = false
    @Published var busyTitle = ""
    @Published var progress: Double = 0
    @Published var copiedBytes: Int64 = 0
    @Published var totalBytes: Int64 = 0
    @Published var speed: Double = 0

    // Results and log
    @Published var resultMessage: String?
    @Published var isError = false
    @Published var log: [String] = []

    // Sheets
    @Published var showFormatSheet = false

    // Options
    @Published var verifyAfterCopy = true

    // Work mode
    @Published private(set) var workMode: WorkMode = .clone
    @Published var imageFormat: ImageFormat = .raw
    @Published var imageDestination: URL?
    @Published var usbUseImageSource = false
    @Published var usbSourceImage: URL?
    @Published private(set) var usbImageBytes: Int64?
    @Published private(set) var usbImageLoading = false
    @Published private(set) var usbImageError: String?

    var saveMode: Bool { workMode == .saveImage }
    var usbCopyMode: Bool { workMode == .usbCopy }

    private var didInitialScan = false
    private var isImageJob = false
    private var isUSBJob = false
    private var isUSBImageJob = false
    private var previewTask: Task<Void, Never>?
    private var lastSample: (date: Date, bytes: Int64)?
    private var activeStopURL: URL?
    private var lastStatusState = ""

    // MARK: - Selection

    var source: DiskInfo? { disks.first { $0.id == sourceID } }
    var target: DiskInfo? { disks.first { $0.id == targetID } }

    /// Drives shown in the target list. For a USB stick copy only external USB drives qualify.
    var targetDisks: [DiskInfo] {
        usbCopyMode ? disks.filter { $0.isUSBStick } : disks
    }

    /// Returns why the copy cannot start, or nil when it can start.
    var cloneBlockReason: String? {
        guard let s = source else { return "Choose a source drive." }
        guard let t = target else { return "Choose a target drive." }
        if s.id == t.id { return "The source and the target are the same drive. Choose a different target." }
        if t.isBootDisk { return "The target is the drive this Mac started from. Choose a different target." }
        if t.size < s.size { return "The target drive is smaller than the source drive. Use a target that is the same size or larger." }
        if !t.isWritable { return "The target drive is read-only." }
        return nil
    }

    /// Returns why the USB stick copy cannot start, or nil when it can start.
    var usbBlockReason: String? {
        if usbUseImageSource {
            guard let image = usbSourceImage else { return "Choose a .iso or .dmg image file." }
            if usbImageLoading { return "Reading the image file…" }
            if let error = usbImageError { return error }
            guard let size = usbImageBytes, size > 0 else { return "Could not read the image file size." }
            guard let t = target else { return "Choose a USB stick. Connect a USB stick and click Scan Again." }
            if !t.isUSBStick { return "The target must be an external USB stick or USB drive." }
            if t.isBootDisk { return "The target is the drive this Mac started from. Choose a different USB stick." }
            if imageIsOn(image, target: t) {
                return "The image file is on the USB stick you selected. The stick is erased before the flash. Choose an image file on another drive."
            }
            if t.size < size {
                return "The USB stick is smaller than the image file. Use a USB stick that is the same size or larger."
            }
            if !t.isWritable { return "The USB stick is read-only." }
            return nil
        }
        guard let s = source else { return "Choose a source drive." }
        guard let t = target else { return "Choose a USB stick. Connect a USB stick and click Scan Again." }
        if !t.isUSBStick { return "The target must be an external USB stick or USB drive." }
        if s.id == t.id { return "The source and the target are the same drive. Choose a different USB stick." }
        if t.isBootDisk { return "The target is the drive this Mac started from. Choose a different USB stick." }
        if t.size < s.size { return "The USB stick is smaller than the source drive. Use a USB stick that is the same size or larger." }
        if !t.isWritable { return "The USB stick is read-only." }
        return nil
    }

    var sourceWarning: String? {
        guard !(usbCopyMode && usbUseImageSource) else { return nil }
        guard let s = source, s.isBootDisk, !isBusy else { return nil }
        return "This Mac started from the source drive. Files can change on it while the copy runs. Quit other apps first for a cleaner copy."
    }

    var targetNote: String? {
        guard !saveMode else { return nil }
        guard let t = target, t.id != source?.id, !isBusy, !t.volumes.isEmpty else { return nil }
        return "The target has mounted volumes (\(t.volumes.joined(separator: ", "))). They are unmounted before the copy starts."
    }

    /// Plain message shown when the chosen format needs a converter that this
    /// Mac does not have. The user must install UTM first.
    /// Nil when the source or the file name is missing, so those are fixed first.
    var converterInstallMessage: String? {
        guard source != nil, imageDestination != nil,
              imageFormat.needsConversion,
              PrivilegedRunner.qemuTool() == nil else { return nil }
        return "To save an image file, install UTM first. Get it from mac.getutm.app. Then try again."
    }

    /// Returns why the image save cannot start, or nil when it can start.
    var saveBlockReason: String? {
        guard let s = source else { return "Choose a source drive." }
        guard let destination = imageDestination else { return "Choose where to save the image file." }
        if let missing = converterInstallMessage {
            return missing
        }
        if let free = Self.availableSpace(at: destination), free < neededSpace(for: s) {
            let needed = ByteCountFormatter.string(fromByteCount: neededSpace(for: s), countStyle: .file)
            let have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            if imageFormat.needsConversion {
                return "Not enough free space in the destination folder. This needs about \(needed) free (a raw copy plus the converted file), and the folder has \(have) free."
            }
            return "Not enough free space in the destination folder. The image needs \(needed), and the folder has \(have) free."
        }
        return nil
    }

    /// Free space needed in the destination folder. A converted format needs
    /// room for the raw copy and the converted file at the same time.
    private func neededSpace(for disk: DiskInfo) -> Int64 {
        imageFormat.needsConversion ? disk.size * 2 : disk.size
    }

    /// Returns why the current action cannot start, or nil when it can start.
    var startBlockReason: String? {
        switch workMode {
        case .clone: return cloneBlockReason
        case .saveImage: return saveBlockReason
        case .usbCopy: return usbBlockReason
        }
    }

    /// Free space in the folder of the chosen image file, as text.
    var freeSpaceText: String? {
        guard let destination = imageDestination, let free = Self.availableSpace(at: destination) else { return nil }
        return ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
    }

    /// Size of the chosen USB source image, as text.
    var usbImageSizeText: String? {
        guard let url = usbSourceImage else { return nil }
        if usbImageLoading { return "Reading image size…" }
        guard usbImageError == nil, let size = usbImageBytes, size > 0 else { return nil }
        let kind = url.pathExtension.lowercased() == "iso" ? "File size" : "Image size"
        return "\(kind): \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    /// True when the image file sits on a mounted volume of the target disk.
    /// That disk is unmounted before flashing, so the file would disappear.
    private func imageIsOn(_ image: URL, target: DiskInfo) -> Bool {
        let path = image.standardizedFileURL.path
        var mounts: [String] = []
        for partition in target.partitions {
            if let mount = partition.mountPoint { mounts.append(mount) }
            for volume in partition.volumes {
                if let mount = volume.mountPoint { mounts.append(mount) }
            }
        }
        for mount in mounts where mount != "/" {
            let base = mount.hasSuffix("/") ? String(mount.dropLast()) : mount
            if path == base || path.hasPrefix(base + "/") { return true }
        }
        return false
    }

    private static func fileSize(of url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return nil }
        return Int64(size)
    }

    /// Raw size of the image content. For an .iso this is the file size. For a
    /// .dmg this asks hdiutil for the unpacked size, because the .dmg file is
    /// usually compressed. Returns nil when the size cannot be read.
    private static func imageContentSize(for url: URL) async -> Int64? {
        if url.pathExtension.lowercased() != "dmg" { return fileSize(of: url) }
        guard let result = try? await PrivilegedRunner.runToolStdout("/usr/bin/hdiutil", ["imageinfo", "-plist", url.path]),
              result.exitCode == 0,
              let data = result.output.data(using: .utf8),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let size = findTotalBytes(object), size > 0 else { return nil }
        return size
    }

    private static func findTotalBytes(_ object: Any) -> Int64? {
        if let dict = object as? [String: Any] {
            if let number = dict["Total Bytes"] as? NSNumber { return number.int64Value }
            for value in dict.values {
                if let found = findTotalBytes(value) { return found }
            }
        } else if let array = object as? [Any] {
            for value in array {
                if let found = findTotalBytes(value) { return found }
            }
        }
        return nil
    }

    private static func availableSpace(at url: URL) -> Int64? {
        let folder = url.deletingLastPathComponent()
        // For a folder that does not exist yet, use its closest existing parent.
        var probe = folder
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" {
            probe = probe.deletingLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return Int64(important)
        }
        if let capacity = values?.volumeAvailableCapacity {
            return Int64(capacity)
        }
        return nil
    }

    // MARK: - Work mode

    func setWorkMode(_ mode: WorkMode) {
        guard !isBusy, workMode != mode else { return }
        workMode = mode
        resultMessage = nil
        isError = false
        if mode == .usbCopy, let t = target, !t.isUSBStick {
            targetID = nil
        }
    }

    func setUSBSourceKind(useImage: Bool) {
        guard !isBusy, usbUseImageSource != useImage else { return }
        usbUseImageSource = useImage
        resultMessage = nil
        isError = false
    }

    func chooseUSBImageSource() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose the Image File"
        panel.message = "Choose a .iso or .dmg file to flash to the USB stick."
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = []
        for ext in ["iso", "dmg"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setUSBImage(url)
    }

    /// Sets the image file used for a USB flash, for example after a download.
    func setUSBImage(_ url: URL) {
        usbUseImageSource = true
        usbSourceImage = url
        usbImageBytes = nil
        usbImageError = nil
        usbImageLoading = true
        resultMessage = nil
        isError = false
        Task {
            let size = await Self.imageContentSize(for: url)
            guard usbSourceImage == url else { return }
            usbImageLoading = false
            if let size = size, size > 0 {
                usbImageBytes = size
                usbImageError = nil
            } else {
                usbImageBytes = nil
                usbImageError = "Could not read the image file. Check that it is a valid .iso or .dmg file."
            }
        }
    }

    func setImageFormat(_ format: ImageFormat) {
        guard !isBusy, imageFormat != format else { return }
        imageFormat = format
        if let destination = imageDestination {
            imageDestination = Self.destinationWithExtension(destination, format: format)
        }
        resultMessage = nil
        isError = false
    }

    /// Makes the file name use the extension of the chosen format.
    private static func destinationWithExtension(_ url: URL, format: ImageFormat) -> URL {
        let ext = url.pathExtension.lowercased()
        if ext == format.fileExtension { return url }
        let knownExtensions = ImageFormat.allCases.map { $0.fileExtension }
        if ext.isEmpty || knownExtensions.contains(ext) {
            return url.deletingPathExtension().appendingPathExtension(format.fileExtension)
        }
        return url.appendingPathExtension(format.fileExtension)
    }

    func chooseImageDestination() {
        guard !isBusy else { return }
        let panel = NSSavePanel()
        panel.title = "Save Drive Image"
        panel.message = "Choose the folder and name for the image file of the source drive."
        panel.prompt = "Choose"
        panel.canCreateDirectories = true
        var base = (source?.name ?? "drive")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "drive" }
        panel.nameFieldStringValue = "\(base).\(imageFormat.fileExtension)"
        if let type = UTType(filenameExtension: imageFormat.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        if panel.runModal() == .OK, let url = panel.url {
            let fixed = Self.destinationWithExtension(url, format: imageFormat)
            imageDestination = fixed
            resultMessage = nil
            isError = false
        }
    }

    // MARK: - Scan

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        scanError = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try DiskScanner.scan()
                }.value
                applyScan(result)
                for notice in result.notices { log(notice) }
                log("Scan finished. Found \(result.disks.count) drive\(result.disks.count == 1 ? "" : "s").")
            } catch {
                scanError = error.localizedDescription
            }
            isScanning = false
        }
    }

    private func applyScan(_ result: DiskScanner.ScanResult) {
        disks = result.disks
        if let id = sourceID, !disks.contains(where: { $0.id == id }) { sourceID = nil }
        if let id = targetID, !disks.contains(where: { $0.id == id }) { targetID = nil }
        if let id = targetID, disks.first(where: { $0.id == id })?.isBootDisk == true { targetID = nil }
        if usbCopyMode, let id = targetID, disks.first(where: { $0.id == id })?.isUSBStick != true {
            targetID = nil
        }
        if !didInitialScan {
            didInitialScan = true
            if sourceID == nil { sourceID = result.bootDiskID ?? disks.first?.id }
        }
    }

    func selectSource(_ disk: DiskInfo) {
        guard !isBusy else { return }
        sourceID = disk.id
        resultMessage = nil
    }

    func selectTarget(_ disk: DiskInfo) {
        guard !isBusy, !disk.isBootDisk else { return }
        if usbCopyMode && !disk.isUSBStick { return }
        targetID = disk.id
        resultMessage = nil
    }

    // MARK: - Log

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let stamp = formatter.string(from: Date())
        for line in message.components(separatedBy: "\n") where !line.isEmpty {
            log.append("\(stamp)  \(line)")
        }
        if log.count > 300 {
            log.removeFirst(log.count - 300)
        }
    }

    private func handle(_ error: Error) {
        log("Error: \(error.localizedDescription)")
        resultMessage = error.localizedDescription
        isError = true
    }

    // MARK: - Eject

    /// True when the target can be ejected (an external drive that is not in use).
    var canEjectTarget: Bool {
        guard !isBusy, let t = target else { return false }
        return !t.isInternal && !t.isBootDisk
    }

    /// Ejects the target drive so it can be removed from the dock safely.
    func ejectTarget() {
        guard !isBusy, let t = target, !t.isInternal, !t.isBootDisk else { return }
        isBusy = true
        showsProgress = false
        busyTitle = "Ejecting…"
        resultMessage = nil
        isError = false
        log("Ejecting \(t.deviceNode) (\(t.name)).")
        Task {
            do {
                let result = try await PrivilegedRunner.runTool("/usr/sbin/diskutil", ["eject", t.deviceNode])
                if !result.output.isEmpty { log(result.output) }
                if result.exitCode == 0 {
                    log("Target ejected.")
                    resultMessage = "The target drive is ejected. You can remove it from the dock now."
                    isError = false
                } else {
                    log("Eject failed with exit code \(result.exitCode).")
                    resultMessage = "Could not eject the target drive. Close apps that use the drive, then try again."
                    isError = true
                }
            } catch {
                handle(error)
            }
            busyTitle = ""
            isBusy = false
            scan()
        }
    }

    // MARK: - Format

    func performFormat(_ spec: FormatSpec) {
        guard let t = target, !t.isBootDisk, !isBusy else { return }
        isBusy = true
        showsProgress = false
        busyTitle = "Formatting…"
        resultMessage = nil
        isError = false
        let command = PrivilegedRunner.eraseCommand(spec: spec, deviceNode: t.deviceNode)
        log("Formatting \(t.deviceNode) (\(t.name)) as \(spec.scheme) with \(spec.format). Waiting for administrator approval…")
        let dir = PrivilegedRunner.makeJobDir()
        Task {
            defer { try? FileManager.default.removeItem(at: dir) }
            do {
                let result = try await PrivilegedRunner.runScript(command, workDir: dir)
                if !result.output.isEmpty { log(result.output) }
                if result.exitCode == 0 {
                    log("Format finished.")
                    resultMessage = "The target drive is formatted. You can start the clone."
                    isError = false
                } else {
                    log("Format failed with exit code \(result.exitCode).")
                    resultMessage = "Format failed. See the activity log for details."
                    isError = true
                }
            } catch {
                handle(error)
            }
            isBusy = false
            busyTitle = ""
            scan()
        }
    }

    // MARK: - Clone

    func performClone() {
        let usbJob = usbCopyMode
        let block = usbJob ? usbBlockReason : cloneBlockReason
        guard !isBusy, block == nil, !(usbJob && usbUseImageSource), let s = source, let t = target else { return }

        isImageJob = false
        isUSBJob = usbJob
        isUSBImageJob = false
        isBusy = true
        showsProgress = true
        isError = false
        resultMessage = nil
        busyTitle = "Waiting for administrator approval…"
        copiedBytes = 0
        totalBytes = s.size
        progress = 0
        speed = 0
        lastSample = nil

        let dir = PrivilegedRunner.makeJobDir()
        let statusURL = dir.appendingPathComponent("status")
        let stopURL = dir.appendingPathComponent("stop")
        activeStopURL = stopURL
        PrivilegedRunner.activeStopFile = stopURL

        let verify = verifyAfterCopy
        lastStatusState = ""
        let script = PrivilegedRunner.cloneScript(
            source: s.rawDeviceNode,
            target: t.rawDeviceNode,
            helper: PrivilegedRunner.helperPath(),
            statusFile: statusURL,
            stopFile: stopURL,
            verifyAfterCopy: verify
        )

        log("Source: \(s.name) (\(s.rawDeviceNode), \(s.sizeText))")
        log("\(usbJob ? "USB stick" : "Target"): \(t.name) (\(t.rawDeviceNode), \(t.sizeText))")
        log("Verify after copy: \(verify ? "on" : "off").")
        log("Waiting for administrator approval…")

        let pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { break }
                if let status = CloneStatus(url: statusURL) {
                    self?.apply(status)
                }
            }
        }

        Task {
            do {
                let result = try await PrivilegedRunner.runScript(script, workDir: dir)
                pollTask.cancel()
                if let status = CloneStatus(url: statusURL) { apply(status) }
                if !result.output.isEmpty { log(result.output) }
                if result.exitCode == 0 {
                    progress = 1
                    copiedBytes = totalBytes
                    if usbJob {
                        busyTitle = verify ? "Verification passed" : "USB copy finished"
                        let ejectHint = " Click Eject Target before you remove the USB stick."
                        let note = " This is a plain copy of the source drive. The app does not add boot files or make the stick start a Mac."
                        if verify {
                            log("Verification passed. Source and USB stick are identical.")
                            resultMessage = "USB stick copy finished. Verification passed: the source and the USB stick are identical, bit for bit." + note + ejectHint
                        } else {
                            log("USB stick copy finished.")
                            resultMessage = "USB stick copy finished. The USB stick holds a complete block-by-block copy of the source drive." + note + ejectHint
                        }
                    } else {
                        busyTitle = verify ? "Verification passed" : "Copy finished"
                        let ejectHint = t.isInternal ? "" : " Click Eject Target before you remove it from the dock."
                        if verify {
                            log("Verification passed. Source and target are identical.")
                            resultMessage = "Clone finished. Verification passed: the source and the target drives are identical, bit for bit." + ejectHint
                        } else {
                            log("Clone finished.")
                            resultMessage = "Clone finished. The target drive holds a complete block-by-block copy of the source drive." + ejectHint
                        }
                    }
                    isError = false
                } else if result.exitCode == 4 {
                    busyTitle = ""
                    if usbJob {
                        log("Verification failed: the USB stick does not match the source.")
                        resultMessage = "Verification failed: the USB stick does not match the source. Do not use this copy. See the activity log for the first byte that differs."
                    } else {
                        log("Verification failed: the target does not match the source.")
                        resultMessage = "Verification failed: the target does not match the source. Do not use this copy. See the activity log for the first byte that differs."
                    }
                    isError = true
                } else if result.exitCode == 3 {
                    busyTitle = ""
                    if usbJob {
                        log("USB stick copy cancelled.")
                        resultMessage = "Cancelled. The USB stick does not hold a complete copy."
                    } else {
                        log("Clone cancelled.")
                        resultMessage = verify
                            ? "Cancelled. The target drive is not a verified copy of the source drive."
                            : "Clone cancelled. The target drive does not hold a complete copy."
                    }
                    isError = false
                } else {
                    busyTitle = ""
                    log("\(usbJob ? "USB stick copy" : "Clone") failed with exit code \(result.exitCode).")
                    let dock = s.isExternalUSB || t.isExternalUSB
                    let hint = dock
                        ? "Check the docking station cable, its power supply and that both drives sit fully in their slots."
                        : "Check the drive cable and connection."
                    if usbJob {
                        resultMessage = "Copying to the USB stick failed. The USB stick does not hold a complete copy. \(hint) Then click Scan Again and try again. See the activity log."
                    } else {
                        resultMessage = "Clone failed. The target drive does not hold a complete copy. \(hint) Then click Scan Again and try again. See the activity log."
                    }
                    isError = true
                }
            } catch {
                pollTask.cancel()
                busyTitle = ""
                handle(error)
            }
            activeStopURL = nil
            PrivilegedRunner.activeStopFile = nil
            try? FileManager.default.removeItem(at: dir)
            isImageJob = false
            isUSBJob = false
            isUSBImageJob = false
            isBusy = false
            showsProgress = false
            scan()
        }
    }

    // MARK: - Copy an image file (.dmg / .iso) to a USB stick

    func performUSBImageCopy() {
        guard !isBusy, usbBlockReason == nil, let image = usbSourceImage, let t = target else { return }

        isImageJob = false
        isUSBJob = true
        isUSBImageJob = true
        isBusy = true
        showsProgress = true
        isError = false
        resultMessage = nil
        busyTitle = "Waiting for administrator approval…"
        copiedBytes = 0
        totalBytes = usbImageBytes ?? Self.fileSize(of: image) ?? 0
        progress = 0
        speed = 0
        lastSample = nil
        lastStatusState = ""

        let dir = PrivilegedRunner.makeJobDir()
        let statusURL = dir.appendingPathComponent("status")
        let stopURL = dir.appendingPathComponent("stop")
        activeStopURL = stopURL
        PrivilegedRunner.activeStopFile = stopURL

        let verify = verifyAfterCopy
        let script = PrivilegedRunner.usbImageScript(
            imagePath: image.path,
            target: t.rawDeviceNode,
            helper: PrivilegedRunner.helperPath(),
            statusFile: statusURL,
            stopFile: stopURL,
            verifyAfterCopy: verify
        )

        log("Image file: \(image.path)")
        log("USB stick: \(t.name) (\(t.rawDeviceNode), \(t.sizeText))")
        log("Mode: flash the image byte for byte to the USB stick.")
        log("Verify after flash: \(verify ? "on" : "off").")
        log("Waiting for administrator approval…")

        let pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { break }
                if let status = CloneStatus(url: statusURL) {
                    self?.apply(status)
                }
            }
        }

        Task {
            do {
                let result = try await PrivilegedRunner.runScript(script, workDir: dir)
                pollTask.cancel()
                if let status = CloneStatus(url: statusURL) { apply(status) }
                if !result.output.isEmpty { log(result.output) }
                if result.exitCode == 0 {
                    progress = 1
                    copiedBytes = totalBytes
                    busyTitle = verify ? "Verification passed" : "USB flash finished"
                    let ejectHint = " Click Eject Target before you remove the USB stick."
                    let liveHint = " A bootable .iso or .dmg makes a bootable live USB stick."
                    if verify {
                        log("Flash verified. Image and USB stick are identical.")
                        resultMessage = "USB flash finished. Verification passed: the image and the USB stick are identical, bit for bit." + liveHint + ejectHint
                    } else {
                        log("USB flash finished.")
                        resultMessage = "USB flash finished. Every byte of the image was written to the USB stick." + liveHint + ejectHint
                    }
                    isError = false
                } else if result.exitCode == 4 {
                    busyTitle = ""
                    log("Verification failed: the USB stick does not match the image file.")
                    resultMessage = "Verification failed: the USB stick does not match the image file. Do not use this USB stick. See the activity log for the first byte that differs."
                    isError = true
                } else if result.exitCode == 3 {
                    busyTitle = ""
                    log("USB flash cancelled.")
                    resultMessage = "Flash cancelled. The USB stick does not hold a complete image."
                    isError = false
                } else if result.exitCode == 6 {
                    busyTitle = ""
                    log("Could not open the image file: \(image.path)")
                    resultMessage = "Could not open the image file. Check that it is a valid .iso or .dmg file, then try again. See the activity log."
                    isError = true
                } else {
                    busyTitle = ""
                    log("Flashing the image to the USB stick failed with exit code \(result.exitCode).")
                    if result.output.localizedCaseInsensitiveContains("smaller than the source") {
                        resultMessage = "The USB stick is too small for this image. Use a USB stick that is the same size or larger."
                    } else {
                        resultMessage = "Flashing the image to the USB stick failed. The USB stick does not hold a complete image. Check the USB stick connection and that it sits fully in its slot. Then click Scan Again and try again. See the activity log."
                    }
                    isError = true
                }
            } catch {
                pollTask.cancel()
                busyTitle = ""
                handle(error)
            }
            activeStopURL = nil
            PrivilegedRunner.activeStopFile = nil
            try? FileManager.default.removeItem(at: dir)
            isImageJob = false
            isUSBJob = false
            isUSBImageJob = false
            isBusy = false
            showsProgress = false
            scan()
        }
    }

    func cancelClone() {
        guard let stopURL = activeStopURL else { return }
        busyTitle = "Cancelling…"
        if isImageJob {
            log("Stop requested. Waiting for the save to stop…")
        } else if isUSBJob {
            log(isUSBImageJob ? "Stop requested. Waiting for the USB flash to stop…" : "Stop requested. Waiting for the USB stick copy to stop…")
        } else {
            log("Stop requested. Waiting for the backup to stop…")
        }
        try? "stop".write(to: stopURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Save to image file

    func performSaveImage() {
        guard !isBusy, saveBlockReason == nil, let s = source, let destination = imageDestination else { return }
        let format = imageFormat
        let qemu = format.needsConversion ? PrivilegedRunner.qemuTool() : nil
        if format.needsConversion && qemu == nil { return }

        isImageJob = true
        isUSBJob = false
        isUSBImageJob = false
        isBusy = true
        showsProgress = true
        isError = false
        resultMessage = nil
        busyTitle = "Waiting for administrator approval…"
        copiedBytes = 0
        totalBytes = s.size
        progress = 0
        speed = 0
        lastSample = nil
        lastStatusState = ""

        let dir = PrivilegedRunner.makeJobDir()
        let statusURL = dir.appendingPathComponent("status")
        let stopURL = dir.appendingPathComponent("stop")
        activeStopURL = stopURL
        PrivilegedRunner.activeStopFile = stopURL

        let verify = verifyAfterCopy
        let script = PrivilegedRunner.saveImageScript(
            source: s.rawDeviceNode,
            destination: destination.path,
            format: format,
            qemu: qemu,
            helper: PrivilegedRunner.helperPath(),
            statusFile: statusURL,
            stopFile: stopURL,
            verifyAfterCopy: verify,
            ownerUID: getuid(),
            ownerGID: getgid()
        )
        let rawPart = PrivilegedRunner.rawPartPath(destination: destination.path, format: format)

        log("Source: \(s.name) (\(s.rawDeviceNode), \(s.sizeText))")
        log("Image file: \(destination.path)")
        log("Format: \(format.title).")
        if format.needsConversion {
            log("Converter: \(qemu?.label ?? "qemu-img"). A raw copy is made first, then converted.")
        }
        log("Verify after copy: \(verify ? "on" : "off").")
        log("Waiting for administrator approval…")

        let pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { break }
                if let status = CloneStatus(url: statusURL) {
                    self?.apply(status)
                }
            }
        }

        Task {
            do {
                let result = try await PrivilegedRunner.runScript(script, workDir: dir)
                pollTask.cancel()
                if let status = CloneStatus(url: statusURL), status.state != "converting" { apply(status) }
                if !result.output.isEmpty { log(result.output) }
                let name = destination.lastPathComponent
                if result.exitCode == 0 {
                    progress = 1
                    copiedBytes = totalBytes
                    busyTitle = verify ? "Verification passed" : "Image saved"
                    let vmHint = format.needsConversion ? " Add \(name) to your virtual machine as an existing virtual disk." : ""
                    if verify {
                        log("Verification passed. The saved data is identical to the source drive.")
                        log("Image saved: \(destination.path)")
                        resultMessage = "Image saved. Verification passed: the saved data is identical to the source drive, bit for bit." + vmHint
                    } else {
                        log("Image saved: \(destination.path)")
                        resultMessage = "Image saved. The file holds a complete block-by-block copy of the source drive." + vmHint
                    }
                    isError = false
                } else if result.exitCode == 4 {
                    busyTitle = ""
                    log("Verification failed: the saved data does not match the source drive.")
                    let left = format.needsConversion ? " The partial raw copy is at \(rawPart) and can be deleted." : " You can delete the incomplete file: \(destination.path)"
                    resultMessage = "Verification failed: the saved data does not match the source drive. Do not use this image. See the activity log for the first byte that differs." + left
                    isError = true
                } else if result.exitCode == 3 {
                    busyTitle = ""
                    log("Save cancelled.")
                    let left = FileManager.default.fileExists(atPath: rawPart)
                        ? " You can delete the incomplete file: \(rawPart)"
                        : ""
                    resultMessage = "Save cancelled. The image is not a complete copy." + left
                    isError = false
                } else if result.exitCode == 5 {
                    busyTitle = ""
                    log("Conversion to \(format.shortName) failed. The raw copy was kept at \(rawPart).")
                    resultMessage = "Could not convert the image to \(format.title). The raw copy was kept at \(rawPart). You can convert it later with qemu-img, or save again as Raw disk image (.img). See the activity log."
                    isError = true
                } else {
                    busyTitle = ""
                    log("Save failed with exit code \(result.exitCode).")
                    let dock = s.isExternalUSB
                        ? "Check the docking station cable, its power supply and that the drive sits fully in its slot. "
                        : "Check the source drive connection. "
                    resultMessage = "Save failed. The image is not complete. \(dock)Also check that the destination folder is writable and has enough free space. Then try again. See the activity log."
                    isError = true
                }
            } catch {
                pollTask.cancel()
                busyTitle = ""
                handle(error)
            }
            activeStopURL = nil
            PrivilegedRunner.activeStopFile = nil
            try? FileManager.default.removeItem(at: dir)
            isImageJob = false
            isBusy = false
            showsProgress = false
        }
    }

    private func apply(_ status: CloneStatus) {
        // Conversion to a virtual machine format: the progress bar stays full.
        if status.state == "converting" {
            lastStatusState = status.state
            copiedBytes = totalBytes
            progress = 1
            speed = 0
            lastSample = nil
            if busyTitle != "Cancelling…" {
                busyTitle = "Converting to \(imageFormat.shortName) virtual disk…"
            }
            return
        }
        // A new phase (copy finished, verification started) starts a new speed sample.
        if status.state != lastStatusState {
            if status.state == "verifying" || (status.state == "copying" && lastStatusState != "") {
                speed = 0
                lastSample = nil
                copiedBytes = 0
            }
            lastStatusState = status.state
        }
        if status.total > 0 { totalBytes = status.total }
        if status.copied != copiedBytes {
            let now = Date()
            if let last = lastSample {
                let dt = now.timeIntervalSince(last.date)
                if dt >= 0.4 {
                    let instant = Double(status.copied - last.bytes) / dt
                    if instant >= 0 {
                        speed = speed == 0 ? instant : speed * 0.65 + instant * 0.35
                    }
                    lastSample = (now, status.copied)
                }
            } else {
                lastSample = (now, status.copied)
            }
            copiedBytes = status.copied
        }
        if totalBytes > 0 {
            progress = min(1, max(0, Double(copiedBytes) / Double(totalBytes)))
        }
        switch status.state {
        case "copying":
            if busyTitle != "Cancelling…" {
                if isImageJob {
                    busyTitle = "Saving image file…"
                } else if isUSBJob {
                    busyTitle = isUSBImageJob ? "Flashing image to USB stick…" : "Copying to USB stick…"
                } else {
                    busyTitle = "Copying drive…"
                }
            }
        case "verifying":
            if busyTitle != "Cancelling…" {
                if isImageJob {
                    busyTitle = "Verifying image (reading source and image file)…"
                } else if isUSBJob {
                    busyTitle = isUSBImageJob ? "Verifying USB flash (reading image and USB stick)…" : "Verifying USB copy (reading both drives)…"
                } else {
                    busyTitle = "Verifying copy (reading both drives)…"
                }
            }
        case "done":
            if isImageJob {
                busyTitle = verifyAfterCopy ? "Copy finished. Starting verification…" : "Copy finished"
            } else {
                busyTitle = verifyAfterCopy ? "Copy finished. Starting verification…" : "Copy finished"
            }
        case "mismatch":
            busyTitle = "Verification failed"
        case "cancelled":
            busyTitle = "Cancelling…"
        default:
            break
        }
    }

    // MARK: - Display helpers

    private func bytesText(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    var copiedText: String { bytesText(copiedBytes) }
    var totalText: String { bytesText(totalBytes) }

    var speedText: String {
        guard speed > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
    }

    var etaText: String? {
        guard speed > 0, totalBytes > copiedBytes else { return nil }
        let seconds = Double(totalBytes - copiedBytes) / speed
        if !seconds.isFinite || seconds > 86400 * 7 { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min \(secs) s" }
        return "\(secs) s"
    }

    // MARK: - Progress preview (debug helper)

    /// Simulated clone progress, started by `DriveCloner --preview-progress`.
    /// It shows how the progress bar and the time-left text look during a real
    /// clone, without touching any drive.
    func startProgressPreview() {
        guard !isBusy, previewTask == nil else { return }
        workMode = .clone
        isImageJob = false
        isUSBJob = false
        isUSBImageJob = false
        isBusy = true
        showsProgress = true
        isError = false
        resultMessage = nil
        busyTitle = "Copying drive…"
        totalBytes = 64 * 1024 * 1024 * 1024
        copiedBytes = 0
        progress = 0
        speed = 0
        previewTask = Task { [weak self] in
            var verifying = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { break }
                guard let model = self else { break }
                let baseSpeed = verifying ? 140_000_000.0 : 220_000_000.0
                model.speed = baseSpeed * Double.random(in: 0.9...1.1)
                let step = Int64(model.speed * 0.25 * 12)
                model.copiedBytes = min(model.totalBytes, model.copiedBytes + step)
                model.progress = Double(model.copiedBytes) / Double(model.totalBytes)
                if model.copiedBytes >= model.totalBytes {
                    if !verifying {
                        verifying = true
                        model.busyTitle = "Verifying copy (reading both drives)…"
                        model.copiedBytes = 0
                        model.progress = 0
                        model.speed = 0
                    } else {
                        model.previewTask = nil
                        model.isBusy = false
                        model.showsProgress = false
                        model.busyTitle = ""
                        model.speed = 0
                        model.resultMessage = "Preview finished. This was a simulated clone; no drive was changed."
                        break
                    }
                }
            }
        }
    }
}
