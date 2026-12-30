// clonehelper
//
// Raw block-by-block copy and verify helper. Runs as root (started by DriveCloner).
//
// Usage:
//   clonehelper copy <source> <target> <status-file> <stop-file>
//   clonehelper verify <source> <target> <status-file> <stop-file>
//
// Exit codes (copy):
//   0  copy finished
//   2  error
//   3  cancelled (stop file found, or signal received)
//
// Exit codes (verify):
//   0  source and target are identical
//   2  error
//   3  cancelled
//   4  source and target differ
//
// The status file is rewritten atomically while the work runs:
//   state=copying|verifying|done|mismatch|cancelled|error
//   copied=<bytes>
//   total=<bytes>

import Foundation
import Darwin

// Darwin ioctl request numbers (from <sys/disk.h>). The Swift importer does not
// expose these macros, so the computed values are used directly.
//   DKIOCGETBLOCKSIZE = _IOR('d', 24, uint32_t) = 0x40046418
//   DKIOCGETBLOCKCOUNT = _IOR('d', 25, uint64_t) = 0x40086419
private let dkGetBlockSize: UInt = 0x40046418
private let dkGetBlockCount: UInt = 0x40086419

private let chunkSize = 4 * 1024 * 1024

// Set by the signal handler. Checked between chunks.
private var gStop: sig_atomic_t = 0

private func handleSignal(_ sig: Int32) {
    gStop = 1
}

private let sourcePath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
private let targetPath = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : ""
private let statusPath = CommandLine.arguments.count > 4 ? CommandLine.arguments[4] : ""
private let stopPath = CommandLine.arguments.count > 5 ? CommandLine.arguments[5] : ""

private func writeStatus(_ state: String, _ copied: Int64, _ total: Int64) {
    guard !statusPath.isEmpty else { return }
    let text = "state=\(state)\ncopied=\(copied)\ntotal=\(total)\n"
    let tmpPath = statusPath + ".tmp"
    let fd = open(tmpPath, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    if fd < 0 { return }
    _ = text.withCString { pointer in
        write(fd, pointer, strlen(pointer))
    }
    close(fd)
    rename(tmpPath, statusPath)
}

private func deviceSize(_ fd: Int32) -> Int64 {
    var blockCount: UInt64 = 0
    var blockSize: UInt32 = 0
    if ioctl(fd, dkGetBlockCount, &blockCount) == 0,
       ioctl(fd, dkGetBlockSize, &blockSize) == 0,
       blockCount > 0, blockSize > 0 {
        let total = blockCount * UInt64(blockSize)
        if total <= UInt64(Int64.max) {
            return Int64(total)
        }
    }
    var info = stat()
    if fstat(fd, &info) == 0, info.st_size > 0 {
        return Int64(info.st_size)
    }
    return 0
}

private func stopRequested() -> Bool {
    if gStop != 0 { return true }
    if stopPath.isEmpty { return false }
    return access(stopPath, F_OK) == 0
}

private func formatError(_ message: String, copied: Int64, total: Int64) -> Never {
    writeStatus("error", copied, total)
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(2)
}

// Reads up to `count` bytes, looping over short reads and EINTR.
// Returns the number of bytes read (less than count only at end of data),
// or -1 on error with errno set.
private func readFull(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
    var total = 0
    while total < count {
        var n: Int
        repeat {
            n = read(fd, buffer.advanced(by: total), count - total)
        } while n < 0 && errno == EINTR
        if n < 0 { return -1 }
        if n == 0 { break }
        total += n
    }
    return total
}

/// Reads the source and the target again and compares them byte by byte.
/// Returns only by exiting: 0 = identical, 2 = error, 3 = cancelled, 4 = differ.
private func runVerify() -> Never {
    let sourceFD = open(sourcePath, O_RDONLY)
    if sourceFD < 0 {
        formatError("Cannot open the source \(sourcePath): \(String(cString: strerror(errno)))", copied: 0, total: 0)
    }
    let sourceSize = deviceSize(sourceFD)
    if sourceSize <= 0 {
        formatError("Cannot read the size of the source \(sourcePath).", copied: 0, total: 0)
    }
    let targetFD = open(targetPath, O_RDONLY)
    if targetFD < 0 {
        formatError("Cannot open the target \(targetPath): \(String(cString: strerror(errno)))", copied: 0, total: sourceSize)
    }
    let targetSize = deviceSize(targetFD)
    _ = fcntl(sourceFD, F_NOCACHE, 1)
    _ = fcntl(targetFD, F_NOCACHE, 1)

    // An image file must have exactly the size of the source. A target drive
    // may be larger than the source; only the source range is compared.
    var targetInfo = stat()
    let targetIsFile = fstat(targetFD, &targetInfo) == 0 && (targetInfo.st_mode & S_IFMT) == S_IFREG
    if targetIsFile && targetSize != sourceSize {
        let message = "Verification failed: the image file is \(targetSize) bytes, but the source is \(sourceSize) bytes."
        writeStatus("mismatch", 0, sourceSize)
        print(message)
        exit(4)
    }
    if !targetIsFile && targetSize > 0 && targetSize < sourceSize {
        let message = "Verification failed: the target is smaller than the source (\(targetSize) bytes instead of \(sourceSize) bytes)."
        writeStatus("mismatch", 0, sourceSize)
        print(message)
        exit(4)
    }

    let sourceBuffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 4096)
    let targetBuffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 4096)
    defer {
        sourceBuffer.deallocate()
        targetBuffer.deallocate()
    }

    writeStatus("verifying", 0, sourceSize)
    let started = Date()
    var checked: Int64 = 0
    var lastStatus = Date.distantPast

    while checked < sourceSize {
        if stopRequested() {
            close(sourceFD)
            close(targetFD)
            writeStatus("cancelled", checked, sourceSize)
            print("Verification cancelled after \(checked) of \(sourceSize) bytes.")
            exit(3)
        }

        let want = Int(min(Int64(chunkSize), sourceSize - checked))

        let sourceRead = readFull(sourceFD, sourceBuffer, want)
        if sourceRead < 0 {
            formatError("Read error on the source at byte \(checked): \(String(cString: strerror(errno)))", copied: checked, total: sourceSize)
        }
        let targetRead = readFull(targetFD, targetBuffer, want)
        if targetRead < 0 {
            formatError("Read error on the target at byte \(checked): \(String(cString: strerror(errno)))", copied: checked, total: sourceSize)
        }

        let common = min(sourceRead, targetRead)
        if common > 0 && memcmp(sourceBuffer, targetBuffer, common) != 0 {
            let sourceBytes = sourceBuffer.assumingMemoryBound(to: UInt8.self)
            let targetBytes = targetBuffer.assumingMemoryBound(to: UInt8.self)
            var index = 0
            while index < common && sourceBytes[index] == targetBytes[index] { index += 1 }
            let offset = checked + Int64(index)
            let message = String(
                format: "Verification failed: the drives differ at byte %lld (source 0x%02x, target 0x%02x).",
                offset, Int(sourceBytes[index]), Int(targetBytes[index])
            )
            writeStatus("mismatch", offset, sourceSize)
            print(message)
            exit(4)
        }

        // One drive ended before the other, or before the source size.
        if sourceRead < want || targetRead < want {
            let offset = checked + Int64(common)
            let message = "Verification failed: the drives differ at byte \(offset) (one drive ended early)."
            writeStatus("mismatch", offset, sourceSize)
            print(message)
            exit(4)
        }

        checked += Int64(sourceRead)

        let now = Date()
        if now.timeIntervalSince(lastStatus) >= 0.2 {
            writeStatus("verifying", checked, sourceSize)
            lastStatus = now
        }
    }

    close(sourceFD)
    close(targetFD)
    let elapsed = max(Date().timeIntervalSince(started), 0.001)
    writeStatus("done", sourceSize, sourceSize)
    print(String(format: "Verification passed: %lld bytes are identical on the source and the target (%.1f seconds).",
                 sourceSize, elapsed))
    exit(0)
}

// MARK: - Arguments

let command = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
guard CommandLine.arguments.count == 6, command == "copy" || command == "verify" else {
    FileHandle.standardError.write(
        "Usage: clonehelper copy|verify <source> <target> <status-file> <stop-file>\n".data(using: .utf8)!
    )
    exit(64)
}

signal(SIGTERM, handleSignal)
signal(SIGINT, handleSignal)
signal(SIGHUP, handleSignal)
signal(SIGPIPE, SIG_IGN)

// Keep the Mac and its disks awake while copying. A USB docking station can
// drop a drive when the Mac or the disk goes to sleep during a long copy.
// caffeinate exits by itself when this process exits.
private func preventSleep() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
    process.arguments = ["-i", "-m", "-s", "-w", String(getpid())]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
}

preventSleep()

if command == "verify" {
    runVerify()
}

// MARK: - Open devices

let sourceFD = open(sourcePath, O_RDONLY)
if sourceFD < 0 {
    formatError("Cannot open the source \(sourcePath): \(String(cString: strerror(errno)))", copied: 0, total: 0)
}

let sourceSize = deviceSize(sourceFD)
if sourceSize <= 0 {
    formatError("Cannot read the size of the source \(sourcePath).", copied: 0, total: 0)
}

// The target is either a drive (character device) or an image file. A drive
// is opened as it is; an image file is created, or emptied when it exists.
var existingTarget = stat()
let targetIsDevice = stat(targetPath, &existingTarget) == 0 && (existingTarget.st_mode & S_IFMT) == S_IFCHR
let targetFD: Int32
if targetIsDevice {
    targetFD = open(targetPath, O_WRONLY)
} else {
    targetFD = open(targetPath, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
}
if targetFD < 0 {
    formatError("Cannot open the target \(targetPath): \(String(cString: strerror(errno)))", copied: 0, total: sourceSize)
}

if targetIsDevice {
    let targetSize = deviceSize(targetFD)
    if targetSize > 0 && targetSize < sourceSize {
        formatError(
            "The target is smaller than the source. Target: \(targetSize) bytes, source: \(sourceSize) bytes.",
            copied: 0, total: sourceSize
        )
    }
}

// Do not let the file system cache hold the whole copy in memory.
_ = fcntl(sourceFD, F_NOCACHE, 1)
_ = fcntl(targetFD, F_NOCACHE, 1)

if stopRequested() {
    close(sourceFD)
    close(targetFD)
    writeStatus("cancelled", 0, sourceSize)
    print("Cancelled before copying.")
    exit(3)
}

writeStatus("copying", 0, sourceSize)

// MARK: - Copy loop

let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 4096)
defer { buffer.deallocate() }

var copied: Int64 = 0
let started = Date()
var lastStatus = Date.distantPast

while copied < sourceSize {
    if stopRequested() {
        close(sourceFD)
        close(targetFD)
        writeStatus("cancelled", copied, sourceSize)
        print("Cancelled after \(copied) of \(sourceSize) bytes.")
        exit(3)
    }

    let want = Int(min(Int64(chunkSize), sourceSize - copied))

    var readCount: Int
    repeat {
        readCount = read(sourceFD, buffer, want)
    } while readCount < 0 && errno == EINTR

    if readCount < 0 {
        formatError(
            "Read error at byte \(copied): \(String(cString: strerror(errno)))",
            copied: copied, total: sourceSize
        )
    }
    if readCount == 0 { break }

    var written = 0
    while written < readCount {
        var writeCount: Int
        repeat {
            writeCount = write(targetFD, buffer.advanced(by: written), readCount - written)
        } while writeCount < 0 && errno == EINTR

        if writeCount < 0 {
            formatError(
                "Write error at byte \(copied + Int64(written)): \(String(cString: strerror(errno)))",
                copied: copied, total: sourceSize
            )
        }
        written += writeCount
    }

    copied += Int64(readCount)

    let now = Date()
    if now.timeIntervalSince(lastStatus) >= 0.2 {
        writeStatus("copying", copied, sourceSize)
        lastStatus = now
    }
}

if copied < sourceSize {
    formatError(
        "The source ended early at byte \(copied) of \(sourceSize).",
        copied: copied, total: sourceSize
    )
}

// Flush all data to the target before reporting success.
if fsync(targetFD) != 0 && errno != EINVAL && errno != ENOTSUP {
    formatError(
        "Could not flush the target: \(String(cString: strerror(errno)))",
        copied: copied, total: sourceSize
    )
}

close(sourceFD)
close(targetFD)

let elapsed = max(Date().timeIntervalSince(started), 0.001)
writeStatus("done", copied, sourceSize)
print(String(format: "Copied %lld bytes in %.1f seconds (%.1f MB/s).",
             copied, elapsed, Double(copied) / elapsed / 1_000_000))
exit(0)
