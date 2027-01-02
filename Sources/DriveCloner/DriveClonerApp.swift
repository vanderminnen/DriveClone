import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Ask the root helper to stop if a copy is still running.
        if let stopURL = PrivilegedRunner.activeStopFile {
            try? "stop".write(to: stopURL, atomically: true, encoding: .utf8)
        }
    }
}

@main
struct DriveClonerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    init() {
        // Debug helper: `DriveCloner --scan` prints the detected drives and exits.
        if CommandLine.arguments.contains("--scan") {
            do {
                let result = try DiskScanner.scan()
                print("boot disk: \(result.bootDiskID ?? "unknown")")
                for notice in result.notices { print("notice: \(notice)") }
                for disk in result.disks {
                    let volumes = disk.volumes.joined(separator: ",")
                    print("\(disk.id) | \(disk.name) | \(disk.sizeText) | \(disk.locationText) | \(disk.contentText) | boot=\(disk.isBootDisk) | writable=\(disk.isWritable) | volumes=[\(volumes)]")
                    for partition in disk.partitions {
                        print("  + \(partition.id) | \(partition.name) | \(partition.detailText)")
                        for volume in partition.volumes {
                            print("      - \(volume.id) | \(volume.name) | \(volume.detailText)")
                        }
                    }
                }
            } catch {
                print("scan failed: \(error.localizedDescription)")
                exit(1)
            }
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 920, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    UpdateChecker.check()
                }
            }
        }
    }
}
