import SwiftUI
import Foundation
import AppKit

/// A volume or partition on a disk that the file browser can show.
struct BrowseRoot: Identifiable, Hashable, Sendable {
    let id: String          // device identifier, e.g. "disk1s5"
    let name: String
    let detail: String
    let deviceID: String
    var mountPoint: String?

    var url: URL? {
        guard let mountPoint = mountPoint, !mountPoint.isEmpty else { return nil }
        return URL(fileURLWithPath: mountPoint, isDirectory: true)
    }

    var isMounted: Bool { url != nil }

    /// Builds the list of volumes and partitions on a disk for browsing.
    static func roots(for disk: DiskInfo) -> [BrowseRoot] {
        var list: [BrowseRoot] = []
        for partition in disk.partitions {
            if partition.volumes.isEmpty {
                list.append(BrowseRoot(
                    id: partition.id,
                    name: partition.name,
                    detail: partition.detailText,
                    deviceID: partition.id,
                    mountPoint: partition.mountPoint
                ))
            } else {
                for volume in partition.volumes {
                    list.append(BrowseRoot(
                        id: volume.id,
                        name: volume.name,
                        detail: volume.detailText,
                        deviceID: volume.id,
                        mountPoint: volume.mountPoint
                    ))
                }
            }
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }
}

/// One file or folder in the current folder.
struct BrowseItem: Identifiable, Hashable, Sendable {
    let url: URL
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let size: Int64?
    let modified: Date?

    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var iconName: String { isDirectory ? "folder.fill" : "doc.fill" }

    var sizeText: String? {
        guard !isDirectory, let size = size else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var dateText: String {
        guard let modified = modified else { return "" }
        return modified.formatted(date: .abbreviated, time: .shortened)
    }
}

enum FileBrowserError: LocalizedError {
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .readFailed(let message):
            return "Could not read this folder: \(message)"
        }
    }
}

enum FileCopyOutcome: Sendable {
    case success(String)
    case failure(String)
}

@MainActor
final class FileBrowserModel: ObservableObject {
    let disk: DiskInfo

    @Published var roots: [BrowseRoot]
    @Published var selectedRootID: String
    @Published var currentURL: URL?
    @Published var items: [BrowseItem] = []
    @Published var selection: Set<String> = []
    @Published var showHiddenFiles = false
    @Published var isLoading = false
    @Published var errorText: String?
    @Published var isMounting = false
    @Published var mountError: String?
    @Published var isCopying = false
    @Published var copyMessage: String?
    @Published var copyIsError = false
    @Published var showsReplaceConfirm = false
    @Published var replaceMessage = ""

    private var pendingSources: [URL] = []
    private var pendingDestination: URL?
    private var pendingReplace = false
    private var loadGeneration = 0
    private var didStart = false
    private let onDiskChanged: (() -> Void)?

    init(disk: DiskInfo, onDiskChanged: (() -> Void)? = nil) {
        self.disk = disk
        self.onDiskChanged = onDiskChanged
        let list = BrowseRoot.roots(for: disk)
        self.roots = list
        let initial = list.first(where: { $0.isMounted }) ?? list.first
        self.selectedRootID = initial?.id ?? ""
        self.currentURL = initial?.url
    }

    var selectedRoot: BrowseRoot? {
        roots.first { $0.id == selectedRootID }
    }

    var selectedItems: [BrowseItem] {
        items.filter { selection.contains($0.id) }
    }

    var singleSelectedItem: BrowseItem? {
        let chosen = selectedItems
        return chosen.count == 1 ? chosen.first : nil
    }

    var canGoUp: Bool {
        guard let current = currentURL, let root = selectedRoot?.url else { return false }
        return isInside(current.deletingLastPathComponent(), root: root)
            && current.standardizedFileURL.path != root.standardizedFileURL.path
    }

    var pathText: String {
        guard let url = currentURL else { return "" }
        return url.path
    }

    var selectionSummary: String {
        let count = selectedItems.count
        if count == 0 { return "Select a file or folder." }
        return "\(count) selected"
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        if let root = selectedRoot, let url = root.url {
            loadDirectory(url)
        }
    }

    func selectRoot(_ id: String) {
        guard !isCopying, !isMounting, selectedRootID != id else { return }
        selectedRootID = id
        selection = []
        errorText = nil
        mountError = nil
        copyMessage = nil
        copyIsError = false
        if let root = selectedRoot, let url = root.url {
            loadDirectory(url)
        } else {
            loadGeneration += 1
            currentURL = nil
            items = []
            isLoading = false
            errorText = nil
        }
    }

    func reload() {
        guard let url = currentURL, !isCopying else { return }
        loadDirectory(url)
    }

    func showHiddenFilesChanged() {
        guard !isLoading, !isCopying, let url = currentURL else { return }
        loadDirectory(url)
    }

    private func loadDirectory(_ url: URL) {
        loadGeneration += 1
        let generation = loadGeneration
        currentURL = url
        selection = []
        isLoading = true
        errorText = nil
        let showHidden = showHiddenFiles
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Self.readItems(at: url, showHidden: showHidden)
            }.value
            guard generation == loadGeneration else { return }
            isLoading = false
            switch result {
            case .success(let list):
                items = list
                errorText = nil
            case .failure(let error):
                items = []
                errorText = error.localizedDescription
            }
        }
    }

    private nonisolated static func readItems(at url: URL, showHidden: Bool) -> Result<[BrowseItem], FileBrowserError> {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        do {
            var urls = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: [])
            if !showHidden {
                urls = urls.filter { !$0.lastPathComponent.hasPrefix(".") }
            }
            let items = urls.map { itemURL -> BrowseItem in
                let values = try? itemURL.resourceValues(forKeys: keys)
                return BrowseItem(
                    url: itemURL,
                    isDirectory: values?.isDirectory ?? false,
                    isSymbolicLink: values?.isSymbolicLink ?? false,
                    size: values?.fileSize.map { Int64($0) },
                    modified: values?.contentModificationDate
                )
            }
            let sorted = items.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return .success(sorted)
        } catch {
            return .failure(.readFailed(error.localizedDescription))
        }
    }

    private func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        if rootPath == "/" { return path.hasPrefix("/") }
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    func goUp() {
        guard !isCopying, let current = currentURL, let root = selectedRoot?.url else { return }
        let parent = current.deletingLastPathComponent()
        guard isInside(parent, root: root),
              parent.standardizedFileURL.path != current.standardizedFileURL.path else { return }
        loadDirectory(parent)
    }

    func open(_ item: BrowseItem) {
        guard !isCopying, !isLoading else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.url.path, isDirectory: &isDir), isDir.boolValue else { return }
        loadDirectory(item.url)
    }

    func mountReadOnly(_ rootID: String) {
        guard !isMounting, !isCopying else { return }
        isMounting = true
        mountError = nil
        copyMessage = nil
        copyIsError = false
        Task {
            do {
                let result = try await PrivilegedRunner.runTool("/usr/sbin/diskutil", ["mount", "readOnly", rootID])
                guard result.exitCode == 0 else {
                    isMounting = false
                    let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    mountError = text.isEmpty
                        ? "Could not mount this volume read-only. Mount it in Finder or Disk Utility, then open Browse Files again."
                        : "Could not mount this volume read-only. \(text)"
                    return
                }
                let mountPoint = try await Self.mountPoint(for: rootID)
                guard let mountPoint = mountPoint else {
                    isMounting = false
                    mountError = "The volume mounted, but the app could not find its mount point. Open it in Finder, then open Browse Files again."
                    return
                }
                if let index = roots.firstIndex(where: { $0.id == rootID }) {
                    roots[index].mountPoint = mountPoint
                }
                isMounting = false
                onDiskChanged?()
                selectedRootID = rootID
                loadDirectory(URL(fileURLWithPath: mountPoint, isDirectory: true))
            } catch {
                isMounting = false
                mountError = "Could not mount this volume read-only: \(error.localizedDescription)"
            }
        }
    }

    private static func mountPoint(for deviceID: String) async throws -> String? {
        let result = try await PrivilegedRunner.runToolStdout("/usr/sbin/diskutil", ["info", "-plist", deviceID])
        guard result.exitCode == 0,
              let data = result.output.data(using: .utf8),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any],
              let raw = dict["MountPoint"] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func chooseCopyDestination() {
        guard !isCopying, !isMounting else { return }
        let sources = selectedItems.map { $0.url }
        guard !sources.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.title = "Copy to Folder"
        panel.message = "Choose another drive, a mounted NAS, or a network server folder."
        panel.prompt = "Copy Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let fm = FileManager.default
        var conflicts: [String] = []
        for source in sources {
            let sourceURL = source.standardizedFileURL
            let folderURL = folder.standardizedFileURL
            let target = folderURL.appendingPathComponent(sourceURL.lastPathComponent).standardizedFileURL
            if target.path == sourceURL.path {
                copyMessage = "The source and the destination are the same. Choose a different folder."
                copyIsError = true
                return
            }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir), isDir.boolValue,
               folderURL.path == sourceURL.path || folderURL.path.hasPrefix(sourceURL.path + "/") {
                copyMessage = "You cannot copy a folder into itself. Choose a different folder."
                copyIsError = true
                return
            }
            if fm.fileExists(atPath: target.path) {
                conflicts.append(sourceURL.lastPathComponent)
            }
        }

        if conflicts.isEmpty {
            startCopy(sources, to: folder, replace: false)
        } else {
            pendingSources = sources
            pendingDestination = folder
            pendingReplace = true
            replaceMessage = conflicts.count == 1
                ? "“\(conflicts[0])” already exists in \(folder.path). Replace it?"
                : "\(conflicts.count) items already exist in \(folder.path). Replace them?"
            showsReplaceConfirm = true
        }
    }

    func cancelPendingCopy() {
        pendingSources = []
        pendingDestination = nil
        pendingReplace = false
        showsReplaceConfirm = false
    }

    func confirmReplaceAndCopy() {
        showsReplaceConfirm = false
        guard let destination = pendingDestination, !pendingSources.isEmpty else { return }
        let sources = pendingSources
        let replace = pendingReplace
        pendingSources = []
        pendingDestination = nil
        pendingReplace = false
        startCopy(sources, to: destination, replace: replace)
    }

    private func startCopy(_ sources: [URL], to folder: URL, replace: Bool) {
        guard !isCopying else { return }
        isCopying = true
        copyMessage = nil
        copyIsError = false
        selection = []
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> FileCopyOutcome in
                let fm = FileManager.default
                var copied = 0
                for source in sources {
                    let destination = folder.appendingPathComponent(source.lastPathComponent)
                    do {
                        if fm.fileExists(atPath: destination.path) {
                            if replace {
                                try fm.removeItem(at: destination)
                            } else {
                                return .failure("“\(source.lastPathComponent)” already exists in the destination.")
                            }
                        }
                        try fm.copyItem(at: source, to: destination)
                        copied += 1
                    } catch {
                        return .failure("Could not copy “\(source.lastPathComponent)”: \(error.localizedDescription)")
                    }
                }
                let label = copied == 1 ? "1 item" : "\(copied) items"
                return .success("Copied \(label) to \(folder.path).")
            }.value
            isCopying = false
            switch outcome {
            case .success(let message):
                copyMessage = message
                copyIsError = false
            case .failure(let message):
                copyMessage = "\(message) Check free space and folder permissions, then try again."
                copyIsError = true
            }
        }
    }
}

// MARK: - Browse Files sheet

struct FileBrowserSheet: View {
    let disk: DiskInfo
    @StateObject private var model: FileBrowserModel
    @Environment(\.dismiss) private var dismiss

    init(disk: DiskInfo, onDiskChanged: @escaping () -> Void = {}) {
        self.disk = disk
        _model = StateObject(wrappedValue: FileBrowserModel(disk: disk, onDiskChanged: onDiskChanged))
    }

    private var volumeBinding: Binding<String> {
        Binding(
            get: { model.selectedRootID },
            set: { model.selectRoot($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconTile(systemName: "folder.fill", color: .accentColor, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Browse Files").font(.title3.weight(.semibold))
                    Text("\(disk.name) · \(disk.sizeText)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .disabled(model.isCopying)
            }

            Text("Look at the files on this drive. Copy selected files or folders to another drive, a server, or a mounted NAS. Copying does not change or erase the source drive.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.roots.isEmpty {
                NoticeRow(icon: "info.circle", color: .secondary, text: "This drive has no volumes to browse. Format it or mount a volume first.")
                Spacer(minLength: 0)
            } else {
                HStack(spacing: 8) {
                    Text("Volume").font(.caption).foregroundColor(.secondary)
                    Picker("Volume", selection: volumeBinding) {
                        ForEach(model.roots) { root in
                            Text(root.isMounted ? root.name : "\(root.name) (not mounted)").tag(root.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 300, alignment: .leading)
                    .disabled(model.isCopying || model.isMounting)
                    Spacer()
                    Toggle("Show hidden files", isOn: $model.showHiddenFiles)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .disabled(model.isLoading || model.isCopying)
                }

                if let root = model.selectedRoot {
                    if let url = root.url {
                        mountedContent(root: root, url: url)
                    } else {
                        unmountedContent(root)
                    }
                } else {
                    NoticeRow(icon: "info.circle", color: .secondary, text: "Pick a volume to browse.")
                }
            }
        }
        .padding(16)
        .frame(width: 860, height: 640)
        .task { model.start() }
        .onChange(of: model.showHiddenFiles) { _ in
            model.showHiddenFilesChanged()
        }
        .alert("Replace Existing Items?", isPresented: $model.showsReplaceConfirm) {
            Button("Cancel", role: .cancel) { model.cancelPendingCopy() }
            Button("Replace", role: .destructive) { model.confirmReplaceAndCopy() }
        } message: {
            Text(model.replaceMessage)
        }
        .interactiveDismissDisabled(model.isCopying)
    }

    @ViewBuilder
    private func mountedContent(root: BrowseRoot, url: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.goUp()
                } label: {
                    Label("Up", systemImage: "arrow.up")
                }
                .disabled(!model.canGoUp || model.isLoading || model.isCopying)
                Text(model.pathText.isEmpty ? url.path : model.pathText)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.pathText)
                Spacer()
                Button {
                    model.reload()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading || model.isCopying)
            }

            if model.isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading files…").font(.callout).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 300, alignment: .center)
            } else if let error = model.errorText {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
                Button("Try Again") { model.reload() }
                Spacer(minLength: 0)
            } else if model.items.isEmpty {
                Text("This folder is empty.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 300, alignment: .center)
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.iconName)
                                .foregroundColor(item.isDirectory ? .accentColor : .secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if item.isSymbolicLink {
                                    Text("Link")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            if let size = item.sizeText {
                                Text(size)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                            }
                            Text(item.dateText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .frame(width: 130, alignment: .trailing)
                        }
                        .tag(item.id)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                }
                .frame(minHeight: 300, maxHeight: .infinity)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                .disabled(model.isCopying)
            }

            if !model.isLoading && model.errorText == nil && !model.items.isEmpty {
                HStack(spacing: 8) {
                    Button("Open Folder") {
                        if let item = model.singleSelectedItem {
                            model.open(item)
                        }
                    }
                    .disabled(model.isCopying || !(model.singleSelectedItem?.isDirectory ?? false))
                    Button("Copy Selected…") {
                        model.chooseCopyDestination()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isCopying || model.selection.isEmpty)
                    if model.isCopying {
                        ProgressView().controlSize(.small)
                        Text("Copying…").font(.callout).foregroundColor(.secondary)
                    }
                    Spacer()
                    Text(model.selectionSummary)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if let message = model.copyMessage {
                NoticeRow(icon: model.copyIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                          color: model.copyIsError ? .red : .green, text: message)
            }

            Text("Copy Selected opens a folder picker. Pick another drive, a mounted NAS, or a server folder. If the server is not in the picker, connect to it in Finder first (Command-K), then try again.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func unmountedContent(_ root: BrowseRoot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NoticeRow(icon: "externaldrive", color: .secondary, text: "\(root.name) is not mounted. The app can try to mount it read-only so you can browse its files. This does not change the disk.")
            HStack(spacing: 8) {
                Button {
                    model.mountReadOnly(root.id)
                } label: {
                    if model.isMounting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Mounting…")
                        }
                    } else {
                        Label("Mount Read-Only", systemImage: "eye")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isMounting || model.isCopying)
                Spacer()
            }
            if let error = model.mountError {
                NoticeRow(icon: "exclamationmark.triangle.fill", color: .red, text: error)
            }
            Text("Some volumes cannot be mounted read-only, for example encrypted volumes. Mount those in Disk Utility or Finder, then open Browse Files again.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }
}
