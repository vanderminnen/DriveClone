import Foundation

/// Runs shell commands as administrator.
///
/// The command is written to a small script in the job folder. macOS asks the
/// user for an administrator password through osascript, then runs the script
/// as root. The script always ends with an "__EXIT__<code>" line so the real
/// exit code of the work can be read from the output.
enum PrivilegedRunner {
    struct RunResult: Sendable {
        let exitCode: Int32
        let output: String
    }

    enum RunnerError: LocalizedError {
        case osascriptFailed(String)
        case userCancelled

        var errorDescription: String? {
            switch self {
            case .osascriptFailed(let message): return message
            case .userCancelled: return "Administrator approval was cancelled. Nothing was changed."
            }
        }
    }

    /// Stop-file of the running clone job. Written when the app quits so the
    /// root helper stops copying instead of continuing without a window.
    static var activeStopFile: URL?

    // MARK: - Job folders

    static func makeJobDir() -> URL {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent("drivecloner-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        return dir
    }

    // MARK: - Helper binary

    /// Folder that holds clonehelper and qemulaunch: the app's Resources folder
    /// for the bundled app, or the build folder for a plain `swift run`.
    static func helperDirectory() -> URL {
        if let resources = Bundle.main.resourceURL {
            let candidate = resources.appendingPathComponent("clonehelper").path
            if FileManager.default.isExecutableFile(atPath: candidate) { return resources }
        }
        return URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    }

    static func helperPath() -> String {
        helperDirectory().appendingPathComponent("clonehelper").path
    }

    // MARK: - qemu-img (for virtual machine formats)

    /// A way to run qemu-img on this Mac.
    struct QemuTool: Sendable {
        let label: String          // shown to the user, e.g. "qemu-img from UTM"
        let commandPrefix: String  // shell text that runs qemu-img
    }

    /// Finds qemu-img: a real program (Homebrew, MacPorts), or the library
    /// that ships inside UTM.app, run through our small qemulaunch helper.
    static func qemuTool() -> QemuTool? {
        let fm = FileManager.default
        let programs = [
            "/opt/homebrew/bin/qemu-img",
            "/usr/local/bin/qemu-img",
            "/opt/local/bin/qemu-img",
            "/usr/bin/qemu-img"
        ]
        for path in programs where fm.isExecutableFile(atPath: path) {
            return QemuTool(label: "qemu-img", commandPrefix: Shell.quote(path))
        }
        let frameworks = "/Applications/UTM.app/Contents/Frameworks"
        let library = frameworks + "/qemu-img.framework/Versions/A/qemu-img"
        let launcher = helperDirectory().appendingPathComponent("qemulaunch").path
        if fm.fileExists(atPath: library), fm.isExecutableFile(atPath: launcher) {
            let prefix = "DYLD_FRAMEWORK_PATH=\(Shell.quote(frameworks)) QEMU_IMG_LIB=\(Shell.quote(library)) \(Shell.quote(launcher))"
            return QemuTool(label: "qemu-img from UTM", commandPrefix: prefix)
        }
        return nil
    }

    // MARK: - Commands

    /// Formats a whole drive with diskutil. Destroys all data on the drive.
    static func eraseCommand(spec: FormatSpec, deviceNode: String) -> String {
        "/usr/sbin/diskutil eraseDisk \(Shell.quote(spec.format)) \(Shell.quote(spec.name)) \(spec.scheme) \(Shell.quote(deviceNode))"
    }

    /// Builds a diskutil verify or repair command for a whole disk (partition
    /// map) or for a partition or volume (file system).
    static func diskUtilityCommand(action: DiskToolAction, target: DiskToolTarget) -> String {
        let verb: String
        switch action {
        case .verify: verb = target.isWholeDisk ? "verifyDisk" : "verifyVolume"
        case .repair: verb = target.isWholeDisk ? "repairDisk" : "repairVolume"
        }
        return "/usr/sbin/diskutil \(verb) \(Shell.quote(target.deviceNode))"
    }

    /// Unmounts the target drive, runs the raw copy helper and, when asked,
    /// runs the verify helper on the same two drives.
    /// The script exits with the code of the last step that ran:
    /// copy exit code, or verify exit code (0 = identical, 4 = differ).
    static func cloneScript(source: String, target: String, helper: String,
                            statusFile: URL, stopFile: URL, verifyAfterCopy: Bool) -> String {
        let quotedHelper = Shell.quote(helper)
        let common = "\(Shell.quote(source)) \(Shell.quote(target)) \(Shell.quote(statusFile.path)) \(Shell.quote(stopFile.path))"
        var lines: [String] = []
        lines.append("/usr/sbin/diskutil unmountDisk force \(Shell.quote(target))")
        lines.append("\(quotedHelper) copy \(common)")
        lines.append("rc=$?")
        if verifyAfterCopy {
            lines.append("if [ $rc -eq 0 ]; then")
            lines.append("    \(quotedHelper) verify \(common)")
            lines.append("    rc=$?")
            lines.append("fi")
        }
        lines.append("exit $rc")
        return lines.joined(separator: "\n")
    }

    /// Flashes a disk image file (.iso or .dmg) to a USB stick device.
    ///
    /// An .iso file is written byte for byte (the same as `dd`). A .dmg file
    /// is attached read-only as a disk device first, written from that device,
    /// and detached again when the script ends (on success or on error).
    /// A bootable ISO or DMG makes a bootable live USB stick.
    /// Exit codes: 0 = flashed, 2 = copy or verify error, 3 = cancelled,
    /// 4 = verification failed, 6 = the image file could not be opened.
    static func usbImageScript(imagePath: String, target: String, helper: String,
                               statusFile: URL, stopFile: URL, verifyAfterCopy: Bool) -> String {
        let quotedHelper = Shell.quote(helper)
        let quotedTarget = Shell.quote(target)
        let quotedStatus = Shell.quote(statusFile.path)
        let quotedStop = Shell.quote(stopFile.path)
        let quotedImage = Shell.quote(imagePath)
        let ext = (imagePath as NSString).pathExtension.lowercased()
        var lines: [String] = []
        lines.append("/usr/sbin/diskutil unmountDisk force \(quotedTarget)")
        let sourceExpr: String
        if ext == "dmg" {
            // </dev/null stops hdiutil from waiting on a license prompt.
            lines.append("attach_out=$(/usr/bin/hdiutil attach -nomount -readonly -noverify \(quotedImage) </dev/null 2>&1)")
            lines.append("attach_rc=$?")
            lines.append("if [ $attach_rc -ne 0 ]; then")
            lines.append("    printf '%s\\n' \"$attach_out\"")
            lines.append("    exit 6")
            lines.append("fi")
            lines.append("disk_dev=$(printf '%s\\n' \"$attach_out\" | awk '/^\\/dev\\/disk[0-9]+/ {print $1; exit}')")
            lines.append("if [ -z \"$disk_dev\" ]; then")
            lines.append("    printf '%s\\n' \"$attach_out\"")
            lines.append("    exit 6")
            lines.append("fi")
            // Always detach the image when the script ends, even after a stop or error.
            lines.append("trap '/usr/bin/hdiutil detach \"$disk_dev\" >/dev/null 2>&1 || true' 0")
            lines.append("src_dev=$(printf '%s' \"$disk_dev\" | sed 's|/dev/disk|/dev/rdisk|')")
            sourceExpr = "\"$src_dev\""
        } else {
            sourceExpr = quotedImage
        }
        lines.append("\(quotedHelper) copy \(sourceExpr) \(quotedTarget) \(quotedStatus) \(quotedStop)")
        lines.append("rc=$?")
        if verifyAfterCopy {
            lines.append("if [ $rc -eq 0 ]; then")
            lines.append("    \(quotedHelper) verify \(sourceExpr) \(quotedTarget) \(quotedStatus) \(quotedStop)")
            lines.append("    rc=$?")
            lines.append("fi")
        }
        lines.append("exit $rc")
        return lines.joined(separator: "\n")
    }

    /// Saves the source drive into an image file at `destination`.
    ///
    /// - Raw: the file itself is the target of the raw copy.
    /// - Virtual machine formats: the raw copy goes to `<destination>.raw-part`,
    ///   then qemu-img converts it to the chosen format and the raw part is
    ///   removed. If the conversion fails, the raw part is kept.
    ///
    /// The root-written files are given back to the user (ownerUID:ownerGID).
    /// A stop request is honoured during the copy, the verification and the
    /// conversion.
    ///
    /// Exit codes: 0 = saved, 2 = copy or verify error, 3 = cancelled,
    /// 4 = verification failed, 5 = conversion to the VM format failed.
    static func saveImageScript(source: String, destination: String, format: ImageFormat,
                                qemu: QemuTool?, helper: String,
                                statusFile: URL, stopFile: URL, verifyAfterCopy: Bool,
                                ownerUID: uid_t, ownerGID: gid_t) -> String {
        let quotedHelper = Shell.quote(helper)
        let quotedDestination = Shell.quote(destination)
        let quotedRaw = Shell.quote(rawPartPath(destination: destination, format: format))
        let quotedStatus = Shell.quote(statusFile.path)
        let quotedStop = Shell.quote(stopFile.path)
        let owner = "\(ownerUID):\(ownerGID)"
        let rawArgs = "\(Shell.quote(source)) \(quotedRaw) \(quotedStatus) \(quotedStop)"

        var lines: [String] = []
        lines.append("\(quotedHelper) copy \(rawArgs)")
        lines.append("rc=$?")
        // Give the (possibly partial) raw file to the user who started the job.
        lines.append("if [ -f \(quotedRaw) ]; then /usr/sbin/chown \(owner) \(quotedRaw); fi")
        if verifyAfterCopy {
            lines.append("if [ $rc -eq 0 ]; then")
            lines.append("    \(quotedHelper) verify \(rawArgs)")
            lines.append("    rc=$?")
            lines.append("fi")
        }
        if format.needsConversion, let qemu = qemu {
            lines.append("if [ $rc -eq 0 ]; then")
            // Tell the app that the slow conversion step has started.
            lines.append("    printf 'state=converting\\ncopied=0\\ntotal=0\\n' > \(quotedStatus)")
            // Run the conversion in the background so a stop request can
            // end it early. Without a stop request this just waits for it.
            lines.append("    \(qemu.commandPrefix) convert -f raw -O \(format.rawValue) \(quotedRaw) \(quotedDestination) &")
            lines.append("    qpid=$!")
            lines.append("    while kill -0 \"$qpid\" 2>/dev/null; do")
            lines.append("        if [ -f \(quotedStop) ]; then")
            lines.append("            kill \"$qpid\" 2>/dev/null")
            lines.append("            sleep 0.3")
            lines.append("            kill -9 \"$qpid\" 2>/dev/null")
            lines.append("            break")
            lines.append("        fi")
            lines.append("        sleep 0.3")
            lines.append("    done")
            lines.append("    wait \"$qpid\"")
            lines.append("    rc=$?")
            lines.append("    if [ -f \(quotedDestination) ]; then /usr/sbin/chown \(owner) \(quotedDestination); fi")
            lines.append("    if [ -f \(quotedStop) ]; then")
            lines.append("        rm -f \(quotedDestination)")
            lines.append("        if [ $rc -eq 0 ] || [ $rc -gt 128 ]; then rc=3; fi")
            lines.append("    elif [ $rc -eq 0 ]; then")
            lines.append("        rm -f \(quotedRaw)")
            lines.append("    else")
            lines.append("        rc=5")
            lines.append("    fi")
            lines.append("fi")
        }
        lines.append("exit $rc")
        return lines.joined(separator: "\n")
    }

    /// Path of the raw copy made before conversion. For the raw format the
    /// final file is the raw copy.
    static func rawPartPath(destination: String, format: ImageFormat) -> String {
        format.needsConversion ? destination + ".raw-part" : destination
    }

    // MARK: - Running

    /// Runs `body` as root in a shell. Returns the exit code of the last
    /// command in `body` and all output it wrote.
    static func runScript(_ body: String, workDir: URL) async throws -> RunResult {
        let scriptURL = workDir.appendingPathComponent("run.sh")
        let script = "#!/bin/sh\n(\n" + body + "\n) 2>&1\nprintf '\\n__EXIT__%d\\n' $?\n"
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let appleScript = "do shell script \"/bin/sh \(scriptURL.path)\" with administrator privileges"
        let raw = try await runOsascript(appleScript)
        return parse(raw)
    }

    /// Runs a tool as the current user, with no administrator prompt. Used for
    /// actions that do not need root, such as ejecting an external drive.
    static func runTool(_ path: String, _ arguments: [String]) async throws -> RunResult {
        try await runProcess(path, arguments, combineError: true)
    }

    /// Runs a tool and returns only its standard output. Used when the output
    /// is parsed (for example hdiutil -plist), so warnings on stderr do not
    /// get mixed into the data.
    static func runToolStdout(_ path: String, _ arguments: [String]) async throws -> RunResult {
        try await runProcess(path, arguments, combineError: false)
    }

    private static func runProcess(_ path: String, _ arguments: [String], combineError: Bool) async throws -> RunResult {
        try await Task.detached(priority: .userInitiated) { () -> RunResult in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            try process.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let outText = String(decoding: outData, as: UTF8.self)
            let errText = String(decoding: errData, as: UTF8.self)
            let output = combineError
                ? [outText, errText].filter { !$0.isEmpty }.joined(separator: "\n")
                : outText
            return RunResult(exitCode: process.terminationStatus,
                             output: output.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }

    static func parse(_ raw: String) -> RunResult {
        var lines = raw.components(separatedBy: "\n")
        var exitCode: Int32 = 1
        if let markerIndex = lines.lastIndex(where: { $0.hasPrefix("__EXIT__") }) {
            let digits = lines[markerIndex].replacingOccurrences(of: "__EXIT__", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            exitCode = Int32(digits) ?? 1
            lines.removeSubrange(markerIndex..<lines.endIndex)
        }
        let output = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return RunResult(exitCode: exitCode, output: output)
    }

    private static func runOsascript(_ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            let lock = NSLock()
            var outData = Data()
            var errData = Data()

            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { return }
                lock.lock()
                outData.append(data)
                lock.unlock()
            }
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { return }
                lock.lock()
                errData.append(data)
                lock.unlock()
            }

            process.terminationHandler = { finished in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let outTail = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errTail = errPipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock()
                outData.append(outTail)
                errData.append(errTail)
                let outText = String(decoding: outData, as: UTF8.self)
                let errText = String(decoding: errData, as: UTF8.self)
                lock.unlock()

                if finished.terminationStatus != 0 {
                    let message = errText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if message.contains("User canceled") || message.contains("-128") {
                        continuation.resume(throwing: RunnerError.userCancelled)
                    } else {
                        let shown = message.isEmpty ? "osascript failed with code \(finished.terminationStatus)" : message
                        continuation.resume(throwing: RunnerError.osascriptFailed(shown))
                    }
                } else {
                    continuation.resume(returning: outText)
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
