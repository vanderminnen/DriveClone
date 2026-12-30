import SwiftUI

struct DiskBadge: Identifiable {
    let text: String
    let color: Color
    var id: String { text }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            modePicker
            HStack(alignment: .top, spacing: 38) {
                driveColumn(title: "1. Source drive",
                            subtitle: "The drive to copy from.",
                            isTarget: false,
                            icon: sourceColumnIcon,
                            color: .blue)
                if model.saveMode {
                    saveColumn
                } else {
                    driveColumn(title: "2. Target drive",
                                subtitle: "The drive to copy to. Everything on it is erased.",
                                isTarget: true,
                                icon: targetColumnIcon,
                                color: .green)
                }
            }
            .overlay(alignment: .center) {
                ZStack {
                    Circle()
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .frame(width: 34, height: 34)
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .offset(y: 12)
                .allowsHitTesting(false)
            }
            messages
            if model.showsProgress || !model.isBusy {
                progressView
            }
            controls
            logView
            footer
        }
        .padding(14)
        .frame(minWidth: 880, minHeight: 660)
        .onAppear {
            model.scan()
            if ProcessInfo.processInfo.arguments.contains("--preview-progress") {
                model.startProgressPreview()
            }
        }
        .sheet(isPresented: $model.showFormatSheet) {
            FormatSheet().environmentObject(model)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Drive Cloner").font(.title2.weight(.semibold))
                Text("Make a complete block-by-block copy of a drive, including its boot files.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if model.isScanning {
                ProgressView().controlSize(.small)
            }
        }
    }

    // MARK: - Mode picker

    private var modePicker: some View {
        HStack(spacing: 10) {
            Text("What to do")
                .font(.callout)
                .foregroundColor(.secondary)
            Picker("What to do", selection: Binding(
                get: { model.saveMode },
                set: { model.setSaveMode($0) }
            )) {
                Label("Clone to a drive", systemImage: "arrow.right.circle").tag(false)
                Label("Save to image file", systemImage: "doc.fill").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 400)
            .disabled(model.isBusy)
            Spacer()
        }
    }

    // MARK: - Image file column

    private var saveColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            columnHeader(icon: "doc.fill", color: .indigo, title: "2. Image file",
                         subtitle: "Save a complete copy of the source drive in one file. Use it as the disk of a virtual machine.")
            VStack(alignment: .leading, spacing: 8) {
                if let destination = model.imageDestination {
                    HStack(alignment: .center, spacing: 8) {
                        IconTile(systemName: "doc.fill", color: .indigo, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(destination.lastPathComponent)
                                .font(.body.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(destination.deletingLastPathComponent().path)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }
                    if let s = model.source {
                        HStack(spacing: 6) {
                            Text("Drive size: \(s.sizeText)")
                            if let free = model.freeSpaceText {
                                Text("·")
                                Text("Free in folder: \(free)")
                            }
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                } else {
                    HStack(spacing: 8) {
                        IconTile(systemName: "doc.badge.plus", color: .secondary, size: 30)
                        Text("No image file chosen yet.")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    Text("Format")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Picker("Format", selection: Binding(
                        get: { model.imageFormat },
                        set: { model.setImageFormat($0) }
                    )) {
                        ForEach(ImageFormat.allCases) { format in
                            Text(format.title).tag(format)
                        }
                    }
                    .labelsHidden()
                    .disabled(model.isBusy)
                    Spacer(minLength: 0)
                }

                Text(model.imageFormat.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let missing = model.converterInstallMessage {
                    Text(missing)
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                HStack {
                    Button {
                        model.chooseImageDestination()
                    } label: {
                        Label(model.imageDestination == nil ? "Choose File…" : "Change File…", systemImage: "folder")
                    }
                    .disabled(model.isBusy)
                    Spacer(minLength: 0)
                }

                Text("Not an ISO file: an ISO only holds an optical disc. A disk image holds the whole drive (partition table, boot files, every partition) and boots in a virtual machine with the same kind of processor.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 218, maxHeight: 218, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Drive columns

    /// Symbol for a drive: internal or external.
    private func diskIcon(_ disk: DiskInfo) -> String {
        disk.isInternal ? "internaldrive.fill" : "externaldrive.fill"
    }

    private var sourceColumnIcon: String {
        model.source.map { diskIcon($0) } ?? "internaldrive.fill"
    }

    private var targetColumnIcon: String {
        model.target.map { diskIcon($0) } ?? "internaldrive.fill"
    }

    private func columnHeader(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .center, spacing: 9) {
            IconTile(systemName: icon, color: color, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func driveColumn(title: String, subtitle: String, isTarget: Bool, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            columnHeader(icon: icon, color: color, title: title, subtitle: subtitle)
            ScrollView {
                VStack(spacing: 6) {
                    if model.disks.isEmpty {
                        Text(model.isScanning ? "Scanning for drives…" : "No drives found. Connect a drive and click Scan Again.")
                            .font(.callout)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 28)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(model.disks) { disk in
                        DiskGroupRow(
                            disk: disk,
                            isSelected: selectedID(isTarget: isTarget) == disk.id,
                            isEnabled: !(isTarget && disk.isBootDisk),
                            badges: badges(for: disk, isTarget: isTarget),
                            isExpanded: !collapsedDisks.contains(disk.id),
                            onToggle: { toggleExpanded(disk.id) },
                            onSelect: {
                                if isTarget { model.selectTarget(disk) } else { model.selectSource(disk) }
                            }
                        )
                    }
                }
                .padding(4)
            }
            .frame(height: 250)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectedID(isTarget: Bool) -> String? {
        isTarget ? model.targetID : model.sourceID
    }

    /// Shows or hides the partitions and volumes under a drive.
    private func toggleExpanded(_ id: String) {
        if collapsedDisks.contains(id) {
            collapsedDisks.remove(id)
        } else {
            collapsedDisks.insert(id)
        }
    }

    private func badges(for disk: DiskInfo, isTarget: Bool) -> [DiskBadge] {
        var list: [DiskBadge] = []
        if disk.isExternalUSB {
            list.append(DiskBadge(text: "External USB", color: .blue))
        }
        if disk.isBootDisk {
            list.append(DiskBadge(text: "This Mac's boot disk", color: .orange))
        }
        if isTarget {
            if let s = model.source, s.id == disk.id {
                list.append(DiskBadge(text: "Same as source", color: .red))
            } else if let s = model.source, disk.size < s.size {
                list.append(DiskBadge(text: "Too small", color: .red))
            }
        }
        return list
    }

    // MARK: - Messages

    private var messages: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let error = model.scanError {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
            }
            if let warning = model.sourceWarning {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .orange, text: warning)
            }
            if let note = model.targetNote {
                NoticeRow(icon: "info.circle", color: .secondary, text: note)
            }
            if let block = model.startBlockReason {
                NoticeRow(icon: "info.circle", color: .secondary, text: block)
            }
            if let result = model.resultMessage {
                NoticeRow(icon: model.isError ? "xmark.octagon.fill" : "checkmark.circle.fill",
                          color: model.isError ? .red : .green,
                          text: result)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Progress

    // The progress panel is always present, so the window does not jump when
    // a clone or save starts. While work runs it shows a bar, the percent, the
    // bytes done, the speed and the time left.
    private var progressView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.isBusy
                     ? (model.busyTitle.isEmpty ? "Working…" : model.busyTitle)
                     : "Progress")
                    .font(.callout.weight(.medium))
                    .foregroundColor(model.isBusy ? .primary : .secondary)
                Spacer()
                if model.isBusy {
                    Text("\(Int((model.progress * 100).rounded()))%")
                        .font(.title3.weight(.semibold).monospacedDigit())
                }
            }
            ProgressView(value: model.isBusy ? min(max(model.progress, 0), 1) : 0)
            HStack(spacing: 8) {
                if model.isBusy {
                    Text("\(model.copiedText) of \(model.totalText)")
                    Spacer()
                    Text(model.speedText)
                    Text("·")
                    Text(timeLeftText).fontWeight(.medium)
                } else {
                    Text(model.saveMode
                         ? "Shows how far the save is and how much time is left."
                         : "Shows how far the clone is and how much time is left.")
                    Spacer()
                }
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
    }

    private var timeLeftText: String {
        if model.progress >= 1 { return "Almost done" }
        if let eta = model.etaText { return "Time left: \(eta)" }
        return "Time left: working it out…"
    }

    // MARK: - Controls

    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                model.scan()
            } label: {
                Label("Scan Again", systemImage: "arrow.clockwise")
            }
            .disabled(model.isBusy || model.isScanning)

            if !model.saveMode {
                Button {
                    model.showFormatSheet = true
                } label: {
                    Label("Format Target…", systemImage: "eraser")
                }
                .disabled(model.isBusy || (model.target?.isBootDisk ?? true))

                Button {
                    model.ejectTarget()
                } label: {
                    Label("Eject Target", systemImage: "eject")
                }
                .disabled(!model.canEjectTarget)
            }

            Spacer()

            Toggle(model.saveMode ? "Verify after save" : "Verify after copy", isOn: $model.verifyAfterCopy)
                .toggleStyle(.checkbox)
                .disabled(model.isBusy)
                .help(model.saveMode
                      ? "After saving, read the source drive and the image file again and compare every byte."
                      : "After the copy, read the source and the target again and compare every byte. Takes as long as a full read of both drives.")

            if model.isBusy && model.showsProgress {
                Button(model.saveMode ? "Stop Save" : "Stop Backup") {
                    model.cancelClone()
                }
                .keyboardShortcut(.cancelAction)
                .help(model.saveMode
                      ? "Stop the save. The partial file is not a complete image."
                      : "Stop the backup. The target drive will not hold a complete copy.")
            } else if model.isBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(model.busyTitle.isEmpty ? "Working…" : model.busyTitle)
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
            } else if model.saveMode {
                Button {
                    if model.converterInstallMessage != nil {
                        showsUTMAlert = true
                    } else {
                        showsSaveConfirm = true
                    }
                } label: {
                    Label("Save Image", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.saveBlockReason != nil && model.converterInstallMessage == nil)
                .keyboardShortcut(.defaultAction)
                .alert(saveAlertTitle, isPresented: $showsSaveConfirm) {
                    Button("Cancel", role: .cancel) {}
                    Button("Save Image") {
                        model.performSaveImage()
                    }
                } message: {
                    Text(saveAlertMessage)
                }
            } else {
                Button {
                    showsCloneConfirm = true
                } label: {
                    Label("Start Backup", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.cloneBlockReason != nil)
                .keyboardShortcut(.defaultAction)
                .alert(cloneAlertTitle, isPresented: $showsCloneConfirm) {
                    Button("Cancel", role: .cancel) {}
                    Button("Erase and Back Up", role: .destructive) {
                        model.performClone()
                    }
                } message: {
                    Text("Everything on the target drive will be erased and replaced by a copy of the source drive. This cannot be undone.")
                }
            }
        }
        .alert("Install UTM first", isPresented: $showsUTMAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.converterInstallMessage ?? "")
        }
    }

    private var cloneAlertTitle: String {
        "Start the backup to \(model.target?.name ?? "the target drive")?"
    }

    private var saveAlertTitle: String {
        "Save \(model.source?.name ?? "the source drive") as \(model.imageDestination?.lastPathComponent ?? "an image file")?"
    }

    private var saveAlertMessage: String {
        let size = model.source?.sizeText ?? ""
        let format = model.imageFormat
        let folder = model.imageDestination?.deletingLastPathComponent().path ?? "the destination folder"
        if format.needsConversion {
            return "The app makes a raw copy of the drive (\(size)), then converts it to \(format.title). Both files are in \(folder) at the same time, so it needs about twice \(size) free."
        }
        return "The app writes a raw disk image of the drive (\(size)) to \(folder). It needs \(size) free space. If a file with this name exists, it is replaced."
    }

    // The Start Backup and Save Image buttons show a confirmation alert. SwiftUI
    // needs bindings, so they are kept here.
    @State private var showsCloneConfirm = false
    @State private var showsSaveConfirm = false
    @State private var showsUTMAlert = false
    @State private var collapsedDisks: Set<String> = []

    // MARK: - Log

    private var logView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Activity").font(.caption.weight(.semibold)).foregroundColor(.secondary)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.log.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("logBottom")
                    }
                    .padding(8)
                }
                .frame(height: 88)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                .onChange(of: model.log.count) { _ in
                    proxy.scrollTo("logBottom", anchor: .bottom)
                }
            }
        }
    }

    private var footer: some View {
        Text("Drive Cloner copies every block of the source drive, including the partition table and boot files. You can write the copy to another drive, or save it as a disk image file for a virtual machine. Runs on Apple silicon and Intel Macs. macOS and Windows/Linux drives are copied the same way.")
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Icon tile

/// A small rounded square with a symbol in it. It makes drives and files easy
/// to tell apart at a glance.
struct IconTile: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27)
                .fill(color.opacity(0.16))
            Image(systemName: systemName)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundColor(color)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Notice row

struct NoticeRow: View {
    let icon: String
    let color: Color
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).foregroundColor(color)
            Text(text)
                .font(.callout)
                .foregroundColor(color == .secondary ? .secondary : color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Drive row

/// One drive in the list. Its partitions and volumes appear under it as
/// sub-items, like sub-folders. Picking the drive picks all of them, and
/// picking a sub-item also picks the whole drive.
struct DiskGroupRow: View {
    let disk: DiskInfo
    let isSelected: Bool
    let isEnabled: Bool
    let badges: [DiskBadge]
    let isExpanded: Bool
    let onToggle: () -> Void
    let onSelect: () -> Void

    private var hasChildren: Bool { !disk.partitions.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 2) {
                Button(action: onToggle) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.secondary)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasChildren)
                .opacity(hasChildren ? 1 : 0)
                .help(isExpanded ? "Hide the partitions and volumes of this drive." : "Show the partitions and volumes of this drive.")

                Button(action: onSelect) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                            .font(.title3)
                            .foregroundColor(isSelected ? .accentColor : .secondary)
                            .padding(.top, 1)
                        IconTile(systemName: disk.isInternal ? "internaldrive.fill" : "externaldrive.fill",
                                 color: disk.isInternal ? .secondary : .blue,
                                 size: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(disk.name)
                                .font(.body.weight(.semibold))
                                .lineLimit(1)
                            Text("\(disk.sizeText) · \(disk.locationText) · \(disk.contentText)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            if isSelected && hasChildren {
                                Text("Whole drive selected: every partition and volume is copied.")
                                    .font(.caption)
                                    .foregroundColor(.accentColor)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if hasChildren && !isExpanded {
                                Text(disk.partitionSummary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            if let serial = disk.serialText {
                                Text("Serial: \(serial)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            if !badges.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(badges) { badge in
                                        Text(badge.text)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(badge.color.opacity(0.18))
                                            .foregroundColor(badge.color)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(9)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isSelected ? Color.accentColor.opacity(0.6) : Color.clear)
                    )
                    .opacity(isEnabled ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
            }

            if isExpanded && hasChildren {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(disk.partitions) { partition in
                        DiskChildRow(
                            icon: "rectangle.split.2x1",
                            title: partition.name,
                            detail: partition.detailText,
                            isSelected: isSelected,
                            isEnabled: isEnabled,
                            level: 1,
                            onSelect: onSelect
                        )
                        ForEach(partition.volumes) { volume in
                            DiskChildRow(
                                icon: "folder.fill",
                                title: volume.name,
                                detail: volume.detailText,
                                isSelected: isSelected,
                                isEnabled: isEnabled,
                                level: 2,
                                onSelect: onSelect
                            )
                        }
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }
}

// MARK: - Partition and volume row

/// A partition or volume under a drive. Clicking it selects the whole drive.
struct DiskChildRow: View {
    let icon: String
    let title: String
    let detail: String
    let isSelected: Bool
    let isEnabled: Bool
    let level: Int
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                    .foregroundColor(isSelected ? .accentColor : .secondary)
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 15)
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .padding(.trailing, 8)
            .padding(.leading, level >= 2 ? 16 : 0)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .padding(.leading, 26)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .help("Selects the whole drive, including every partition and volume.")
    }
}

// MARK: - Format sheet

struct FormatSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var schemeIndex = 0
    @State private var formatIndex = 0
    @State private var showsConfirm = false

    private let schemeTitles = ["GUID Partition Map", "Master Boot Record"]
    private let schemeIDs = ["GPT", "MBR"]
    private let allFormats = ["Free Space", "ExFAT", "MS-DOS FAT32", "APFS"]

    private var formats: [String] {
        if schemeIndex == 1 { return Array(allFormats.prefix(3)) }
        return allFormats
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Format Target Drive").font(.title3.weight(.semibold))
            if let t = model.target {
                Text("\(t.name) · \(t.sizeText) · \(t.deviceNode)")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Partition map").foregroundColor(.secondary)
                    Picker("", selection: $schemeIndex) {
                        ForEach(0..<schemeTitles.count, id: \.self) { index in
                            Text(schemeTitles[index]).tag(index)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 250)
                }
                GridRow {
                    Text("Format").foregroundColor(.secondary)
                    Picker("", selection: $formatIndex) {
                        ForEach(0..<formats.count, id: \.self) { index in
                            Text(formats[index]).tag(index)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 250)
                }
            }
            .onChange(of: schemeIndex) { _ in
                if formatIndex >= formats.count {
                    formatIndex = 0
                }
            }

            NoticeRow(icon: "exclamationmark.triangle.fill", color: .orange,
                      text: "Formatting erases all data on the target drive. A clone overwrites the whole drive anyway, so formatting is optional.")
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Erase Target…") { showsConfirm = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        }
        .padding(20)
        .frame(width: 470)
        .alert("Erase \(model.target?.name ?? "target drive")?", isPresented: $showsConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Erase Target", role: .destructive) {
                let spec = FormatSpec(scheme: schemeIDs[schemeIndex],
                                      format: formats[min(formatIndex, formats.count - 1)],
                                      name: "CloneTarget")
                dismiss()
                model.performFormat(spec)
            }
        } message: {
            Text("All data on this drive will be erased. This cannot be undone.")
        }
    }
}
