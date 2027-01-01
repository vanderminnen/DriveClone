import SwiftUI
import Foundation

/// One disk or volume that diskutil can check or repair.
struct DiskToolTarget: Identifiable, Hashable, Sendable {
    let id: String          // e.g. "disk0" or "disk1s5"
    let name: String
    let detail: String
    let isWholeDisk: Bool

    var deviceNode: String { "/dev/" + id }

    /// Builds the list of whole drives, partitions and volumes for the picker.
    static func targets(from disks: [DiskInfo]) -> [DiskToolTarget] {
        var list: [DiskToolTarget] = []
        for disk in disks {
            list.append(DiskToolTarget(
                id: disk.id,
                name: "\(disk.name) — whole drive",
                detail: "\(disk.id) · \(disk.sizeText) · \(disk.locationText) · partition map",
                isWholeDisk: true
            ))
            for partition in disk.partitions {
                list.append(DiskToolTarget(
                    id: partition.id,
                    name: partition.name,
                    detail: "\(partition.id) · \(partition.detailText)",
                    isWholeDisk: false
                ))
                for volume in partition.volumes {
                    list.append(DiskToolTarget(
                        id: volume.id,
                        name: volume.name,
                        detail: "\(volume.id) · \(volume.detailText)",
                        isWholeDisk: false
                    ))
                }
            }
        }
        return list
    }
}

enum DiskToolAction: Sendable {
    case verify
    case repair
}

// MARK: - Disk information and SMART health

enum DiskInfoError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let text): return text
        }
    }
}

enum SmartHealth {
    case verified
    case failing
    case notSupported
    case unknown(String?)

    init(raw: String?) {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = value.lowercased()
        if lower.contains("fail") {
            self = .failing
        } else if lower.contains("verified") || lower == "ok" || lower.contains("good") {
            self = .verified
        } else if lower.contains("not supported") || lower.contains("unsupported") || lower.contains("not applicable") {
            self = .notSupported
        } else if lower.isEmpty {
            self = .unknown(nil)
        } else {
            self = .unknown(value)
        }
    }

    var title: String {
        switch self {
        case .verified: return "SMART health: Verified"
        case .failing: return "SMART health: Failing"
        case .notSupported: return "SMART health: Not supported"
        case .unknown(let value):
            if let value = value, !value.isEmpty { return "SMART health: \(value)" }
            return "SMART health: Unknown"
        }
    }

    var detail: String {
        switch self {
        case .verified:
            return "diskutil reports no SMART problem on this drive. This is a health check, not a guarantee that the drive will not fail."
        case .failing:
            return "diskutil reports a SMART failure. Back up your data now and replace this drive."
        case .notSupported:
            return "This drive or its connection does not report SMART health to macOS."
        case .unknown:
            return "diskutil did not give a SMART status for this drive."
        }
    }

    var icon: String {
        switch self {
        case .verified: return "checkmark.circle.fill"
        case .failing: return "exclamationmark.triangle.fill"
        case .notSupported: return "questionmark.circle.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .verified: return .green
        case .failing: return .red
        case .notSupported: return .secondary
        case .unknown: return .secondary
        }
    }

    var isFailing: Bool {
        if case .failing = self { return true }
        return false
    }
}

struct DiskInfoReport {
    let values: [String: Any]

    static func load(for target: DiskToolTarget) async throws -> DiskInfoReport {
        let result = try await PrivilegedRunner.runToolStdout("/usr/sbin/diskutil", ["info", "-plist", target.id])
        guard result.exitCode == 0 else {
            let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DiskInfoError.failed(text.isEmpty ? "diskutil could not read information for \(target.id)." : text)
        }
        guard let data = result.output.data(using: .utf8),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else {
            throw DiskInfoError.failed("diskutil returned disk information in an unknown format.")
        }
        return DiskInfoReport(values: dict)
    }

    private func text(_ key: String) -> String? {
        guard let value = values[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func flag(_ key: String) -> Bool? {
        (values[key] as? NSNumber)?.boolValue
    }

    private func number(_ key: String) -> Int64? {
        (values[key] as? NSNumber)?.int64Value
    }

    var name: String {
        text("VolumeName") ?? text("MediaName") ?? text("IORegistryEntryName") ?? "Disk"
    }

    var smart: SmartHealth {
        SmartHealth(raw: text("SMARTStatus"))
    }

    private var sizeText: String? {
        guard let bytes = number("TotalSize") ?? number("Size") ?? number("IOKitSize"), bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var typeText: String? {
        let wholeDisk = flag("WholeDisk") ?? false
        if wholeDisk {
            guard let content = text("Content") else { return nil }
            return "Partition map: \(Self.partitionMapName(content))"
        }
        if let fileSystem = text("FilesystemName") {
            return "File system: \(fileSystem)"
        }
        if let content = text("Content") {
            return "Partition type: \(Self.partitionTypeName(content))"
        }
        return nil
    }

    private var connectionText: String? {
        var parts: [String] = []
        if let bus = text("BusProtocol") ?? text("Protocol") { parts.append(bus) }
        if let internalDrive = flag("Internal") {
            parts.append(internalDrive ? "Internal" : "External")
        }
        if flag("RemovableMedia") == true {
            parts.append("Removable media")
        }
        if let virtual = text("VirtualOrPhysical"), virtual.lowercased() == "virtual" {
            parts.append("Virtual")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var mediaText: String? {
        guard let solid = flag("SolidState") else { return nil }
        return solid ? "Solid state drive" : "Not solid state"
    }

    /// Rows shown in the Disk Utilities window. Empty values are left out.
    var rows: [(label: String, value: String)] {
        var result: [(String, String)] = []
        result.append(("Name", name))
        if let device = text("DeviceNode") ?? text("DeviceIdentifier") {
            result.append(("Device", device))
        }
        if let size = sizeText { result.append(("Size", size)) }
        if let type = typeText { result.append(("Type", type)) }
        if let connection = connectionText { result.append(("Connection", connection)) }
        if let media = mediaText { result.append(("Media", media)) }
        if let mount = text("MountPoint"), mount != "/" {
            result.append(("Mounted at", mount))
        }
        if let uuid = text("VolumeUUID") ?? text("DiskUUID") {
            result.append(("UUID", uuid))
        }
        return result
    }

    private static func partitionMapName(_ content: String) -> String {
        switch content {
        case "GUID_partition_scheme": return "GUID Partition Map"
        case "FDisk_partition_scheme": return "Master Boot Record"
        case "Apple_partition_scheme": return "Apple Partition Map"
        default: return content.replacingOccurrences(of: "_", with: " ")
        }
    }

    private static func partitionTypeName(_ content: String) -> String {
        switch content.uppercased() {
        case "C12A7328-F81F-11D2-BA4B-00A0C93EC93B": return "EFI system partition"
        case "7C3457EF-0000-11AA-AA11-00306543ECAC": return "APFS container"
        case "41504653-0000-11AA-AA11-00306543ECAC": return "APFS volume"
        case "48465300-0000-11AA-AA11-00306543ECAC": return "HFS+"
        case "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7": return "Microsoft basic data"
        default: return content
        }
    }
}

@MainActor
final class DiskToolsModel: ObservableObject {
    let targets: [DiskToolTarget]
    @Published var selectedID: String
    @Published var isRunning = false
    @Published var statusText = ""
    @Published var output = ""
    @Published var resultText: String?
    @Published var isError = false
    @Published var showsRepairConfirm = false
    @Published var info: DiskInfoReport?
    @Published var infoLoading = false
    @Published var infoError: String?
    private var infoTask: Task<Void, Never>?

    init(targets: [DiskToolTarget], initialID: String?) {
        self.targets = targets
        if let initialID = initialID, targets.contains(where: { $0.id == initialID }) {
            selectedID = initialID
        } else {
            selectedID = targets.first?.id ?? ""
        }
    }

    var selectedTarget: DiskToolTarget? {
        targets.first { $0.id == selectedID }
    }

    var verifyTitle: String {
        selectedTarget?.isWholeDisk == true ? "Verify Partition Map" : "Verify Volume"
    }

    var repairTitle: String {
        selectedTarget?.isWholeDisk == true ? "Repair Partition Map…" : "Repair Volume…"
    }

    /// Reads diskutil info for the selected disk or volume, including its
    /// SMART health status. Runs as the current user; no administrator prompt.
    func loadInfo() {
        infoTask?.cancel()
        guard let target = selectedTarget else {
            info = nil
            infoError = nil
            infoLoading = false
            return
        }
        let wantedID = selectedID
        info = nil
        infoError = nil
        infoLoading = true
        infoTask = Task {
            do {
                let report = try await DiskInfoReport.load(for: target)
                guard !Task.isCancelled, selectedID == wantedID else { return }
                info = report
            } catch {
                guard !Task.isCancelled, selectedID == wantedID else { return }
                infoError = error.localizedDescription
            }
            if selectedID == wantedID { infoLoading = false }
        }
    }

    func startVerify() {
        run(.verify)
    }

    func requestRepair() {
        guard !isRunning, selectedTarget != nil else { return }
        showsRepairConfirm = true
    }

    func confirmRepair() {
        showsRepairConfirm = false
        run(.repair)
    }

    private func run(_ action: DiskToolAction) {
        guard !isRunning, let t = selectedTarget else { return }
        isRunning = true
        resultText = nil
        output = ""
        isError = false
        statusText = "Waiting for administrator approval…"
        let command = PrivilegedRunner.diskUtilityCommand(action: action, target: t)
        Task {
            let dir = PrivilegedRunner.makeJobDir()
            defer {
                try? FileManager.default.removeItem(at: dir)
                isRunning = false
                statusText = ""
                loadInfo()
            }
            do {
                let result = try await PrivilegedRunner.runScript(command, workDir: dir)
                output = result.output
                if result.exitCode == 0 {
                    isError = false
                    resultText = action == .verify
                        ? "Check finished. No problems were found."
                        : "Repair finished. Read the details below."
                } else {
                    isError = true
                    if action == .verify {
                        resultText = "The check found a problem or could not finish. Read the details below, then try Repair."
                    } else {
                        resultText = "Repair could not finish. If the volume is in use (for example the startup disk), start the Mac from another macOS disk and try again. Read the details below."
                    }
                }
            } catch {
                isError = true
                resultText = error.localizedDescription
                output = error.localizedDescription
            }
        }
    }
}

struct DiskToolsSheet: View {
    @StateObject private var tools: DiskToolsModel

    init(targets: [DiskToolTarget], initialID: String?) {
        _tools = StateObject(wrappedValue: DiskToolsModel(targets: targets, initialID: initialID))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Check a disk or volume for problems, or try to repair it. For a whole drive the app checks the partition map. For a partition or volume it checks the file system.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if tools.targets.isEmpty {
                Text("No disks found. Connect a disk and click Scan Again.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Disk or volume").foregroundColor(.secondary)
                        Picker("Disk or volume", selection: $tools.selectedID) {
                            ForEach(tools.targets) { target in
                                Text("\(target.name) (\(target.detail))").tag(target.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 520)
                        .disabled(tools.isRunning)
                    }
                }

                infoSection

                HStack(spacing: 10) {
                    Button(tools.verifyTitle) { tools.startVerify() }
                        .disabled(tools.isRunning)
                    Button(tools.repairTitle) { tools.requestRepair() }
                        .disabled(tools.isRunning)
                    if tools.isRunning {
                        ProgressView().controlSize(.small)
                        Text(tools.statusText).font(.callout).foregroundColor(.secondary)
                    }
                }

                Text("Verify only reads the disk. Repair can change it; keep a backup first. If the volume is in use (for example the startup disk), repair may not run. In that case, start the Mac from another macOS disk and try again.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Defragment and Repair Permissions are not offered. macOS 15 has no diskutil defrag or repairPermissions command. APFS and solid state drives do not need defragmenting. Verify and Repair check the file system and its permissions.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let result = tools.resultText {
                    NoticeRow(icon: tools.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                              color: tools.isError ? .red : .green,
                              text: result)
                }

                if !tools.output.isEmpty || tools.isRunning {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            if tools.output.isEmpty {
                                Text(tools.statusText.isEmpty ? "Working…" : tools.statusText)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundColor(.secondary)
                            } else {
                                Text(tools.output)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(8)
                    }
                    .frame(minHeight: 80, maxHeight: 140)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                } else {
                    Spacer(minLength: 0)
                }
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            tools.loadInfo()
        }
        .onChange(of: tools.selectedID) { _ in
            tools.loadInfo()
        }
        .alert("Repair \(tools.selectedTarget?.name ?? "the disk")?", isPresented: $tools.showsRepairConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Repair", role: .destructive) { tools.confirmRepair() }
        } message: {
            Text("Repair tries to fix problems on this \(tools.selectedTarget?.isWholeDisk == true ? "partition map" : "volume"). It can change data on the disk. Keep a backup first. This cannot be undone.")
        }
    }

    // MARK: - Disk information

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Disk information").font(.caption.weight(.semibold))
                Spacer()
                if tools.infoLoading {
                    ProgressView().controlSize(.small)
                }
                Button("Refresh Info") { tools.loadInfo() }
                    .controlSize(.small)
                    .disabled(tools.infoLoading || tools.isRunning)
            }

            if tools.infoLoading && tools.info == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading disk information…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .center)
            } else if let error = tools.infoError {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
            } else if let info = tools.info {
                smartBanner(info.smart)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(info.rows.indices, id: \.self) { index in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(info.rows[index].label)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .frame(width: 80, alignment: .leading)
                            Text(info.rows[index].value)
                                .font(.caption)
                                .textSelection(.enabled)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } else {
                Text("No disk information.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
    }

    private func smartBanner(_ health: SmartHealth) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: health.icon)
                .foregroundColor(health.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(health.title)
                    .font(.callout.weight(.semibold))
                    .foregroundColor(health.isFailing ? .red : .primary)
                Text(health.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(health.color.opacity(0.10)))
    }
}
