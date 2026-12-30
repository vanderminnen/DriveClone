# Drive Cloner

A small macOS app that makes a complete block-by-block copy of a hard drive or
solid state drive. It copies every block, including the partition table and the
boot files. It does not look at file systems, so it copies macOS, Windows and
Linux drives the same way.

Runs on Apple silicon and Intel Macs (macOS 13 or later).

## What the app does

- **Scans for drives**: lists every internal and external physical drive with
  its name, size, bus and partition map. The drive this Mac started from is
  marked. Drives on USB (for example in a docking station) get an
  **External USB** badge and show their USB serial number, so two drives of
  the same model can be told apart.
- **Partitions and volumes in a tree**: under each drive, its partitions and
  volumes are shown as indented sub-items, like sub-folders. Each row shows
  the type, the size and where it is mounted. The arrow next to a drive shows
  or hides its sub-items. Picking the drive (or any sub-item) picks the whole
  drive, so every partition and volume is copied in one go.
- **Source and target**: pick one drive to copy from and one drive to copy to.
- **Format target**: erase the target with a partition map and format of your
  choice (GUID Partition Map or Master Boot Record; Free Space, ExFAT,
  MS-DOS FAT32 or APFS). This is optional: a clone overwrites the whole target
  drive anyway.
- **Eject target**: safely eject an external target drive before you remove
  it from the dock.
- **Clone**: writes `/dev/rdisksource` onto `/dev/rdisktarget` with a 4 MiB
  buffer. A progress panel shows a progress bar, the percent done, the bytes
  copied, the speed and the time left. The same panel shows the verification
  progress after the copy, and the save progress in image file mode. The
  helper keeps the Mac and its disks from idle sleep while it copies.
- **Start and stop**: after you choose the source and the target (or the
  image file), the main button **Start Backup** (or **Save Image**) starts the
  work and asks you to confirm. While the work runs, the same button area
  shows **Stop Backup** (or **Stop Save**), also on the Escape key. It stops
  the copy, the verification, or the conversion to a virtual disk format as
  soon as possible. A stopped backup is not a complete copy.
- **Verify after copy** (on by default, can be switched off): after the copy,
  the helper reads the source and the target again and compares every byte.
  You get a pass message with proof, or a fail message that names the first
  byte that differs. Verification is a full read of both drives, so it takes
  about as long as reading the source drive once.
- **Save to image file** (instead of cloning to a second drive): writes the
  whole source drive into one file in a folder you choose, in a format for
  virtual machines: raw `.img`, QEMU/UTM `.qcow2`, VMware/VirtualBox `.vmdk`,
  VirtualBox `.vdi` or Hyper-V `.vhdx`. **Verify after save** works like
  **Verify after copy**. See "Save to an image file" below.
- **Safety checks**: a drive cannot be its own target. The boot drive cannot
  be a target. A target smaller than the source is refused. A confirmation
  shows before anything is erased.

The app asks for an administrator password each time it formats, clones or
saves an image, because raw access to a drive needs root.

## Build and run

Needs the Xcode Command Line Tools (`xcode-select --install`).

```sh
bash build_app.sh
open build/DriveCloner.app
```

`build_app.sh` builds for this Mac, cross-builds the other architecture
(arm64 or x86_64) and combines both into one universal app,
`build/DriveCloner.app`, signed ad hoc for local use. It works with the
Command Line Tools alone; if the cross-build fails, the app is built for this
Mac's architecture only and the script says so. The app contains:

- `Contents/MacOS/DriveCloner` – the app
- `Contents/Resources/clonehelper` – the small root helper that does the raw
  copy and reports progress
- `Contents/Resources/qemulaunch` – a tiny launcher that runs the `qemu-img`
  library inside UTM.app, for the virtual machine image formats

To see what the scanner finds without opening the window:

```sh
build/DriveCloner.app/Contents/MacOS/DriveCloner --scan
```

To see how the progress bar and the time-left text look during a copy, without
using a drive:

```sh
open -a build/DriveCloner.app --args --preview-progress
```

This simulated copy changes nothing.

## Make an installer for macOS

```sh
bash make_installer.sh
```

This builds the app and packs it with an Applications link into
`build/DriveCloner-1.0.dmg`. Open the file and drag **DriveCloner** onto
**Applications**. The app is signed ad hoc, not with an Apple Developer
certificate. On another Mac, right-click the app and choose **Open** the
first time.

Drive Cloner runs on macOS only. It uses macOS tools (`diskutil`, `osascript`,
SwiftUI) and cannot run on Windows or Linux.

## How the copy works

1. You pick source and target and click **Start Backup**, then confirm.
2. macOS asks for an administrator password.
3. The helper runs `diskutil unmountDisk force` on the target.
4. `clonehelper` starts `caffeinate -i -m -s -w <pid>` so the Mac and its disks
   do not idle-sleep and drop a USB dock during a long copy.
5. `clonehelper` opens the source read-only and the target for writing, checks
   that the target is not smaller, and copies all blocks in 4 MiB pieces.
6. The target is flushed with `fsync` before the copy is reported as done.
7. If **Verify after copy** is on, `clonehelper verify` opens both drives
   read-only and reads them in 4 MiB pieces side by side. It compares each
   piece with `memcmp`. A difference stops the check and reports the byte
   offset; otherwise the app shows **Verification passed**.

The copy is a raw copy of the whole device. It has no idea about files or file
systems, so nothing is skipped and nothing is translated.

## Limits you should know

- **Cloning the running boot drive**: this is allowed, with a warning. The
  system keeps writing to its boot drive while the copy runs, so the copy can
  be inconsistent. For a clean copy, start the Mac from a different disk (for
  example a second macOS installation on an external drive) and clone from
  there, or shut down and connect the drive to another Mac.
- **Apple silicon booting**: Apple silicon Macs only start from a macOS
  installation that macOS itself set up (signed system volume, boot policy).
  A raw copy of a macOS drive to an external disk is a full copy of the data,
  but the Mac may not offer it in Startup Disk, and may not boot from it
  without extra steps. Apple's supported way to move a macOS install to a new
  drive is to install macOS on it and use Migration Assistant.
- **Intel Macs**: a raw copy of an APFS macOS drive to an equal or larger
  drive is usually bootable. You may need to hold Option at startup to pick
  it, or bless it with `bless`/Startup Disk.
- **Windows and Linux drives**: a raw copy keeps the partition table and boot
  files. A UEFI Windows or Linux install usually boots from the copy. A legacy
  BIOS/MBR Windows install may need the boot drive order fixed.
- **Drive size**: the target must be at least as large as the source. Some
  "same size" drives from different makers differ by a few sectors, so check
  the size shown in the app.
- **Live source disk access**: on a running macOS, a root process can read a
  connected whole disk. Reading the internal disk of an Apple silicon Mac, or
  a disk with encrypted content, may be refused or give unreadable data. The
  app shows the error from the helper if this happens.
- **Target connection**: use a good USB 3 / Thunderbolt dock or adapter. A
  failing connection shows up as a read or write error; the clone then stops
  and reports failure.

## Save to an image file (for virtual machines)

Switch **What to do** to **Save to image file**. You see the same source
drive list and, instead of a target drive, an image file panel:

1. Pick the source drive.
2. Pick a **Format** (see the table below).
3. Click **Choose File…** and pick the folder and name for the image file.
   The panel shows the drive size and the free space in that folder.
4. Click **Save Image** and confirm. Enter the administrator password.

The app saves the drive like this:

1. `clonehelper` copies every block of the source drive into a raw copy in the
   destination folder. For a non-raw format this is a temporary file named
   `<image>.raw-part`.
2. If **Verify after save** is on, `clonehelper verify` reads the source drive
   and the raw copy again and compares every byte.
3. For `.qcow2`, `.vmdk`, `.vdi` or `.vhdx`, `qemu-img convert` turns the
   verified raw copy into the chosen virtual disk format. The raw part is
   deleted after a successful conversion. If the conversion fails, the raw
   part is kept so you can convert it later.

The saved file is a complete disk with the same bytes as the source drive,
including the partition table and the boot files. Use it as an **existing
virtual disk** in a virtual machine.

**Stop Save** stops the work at any point: the copy, the verification, or the
conversion to a virtual disk format. A stopped save is not a complete image.

### Formats and the virtual machine apps that use them

| Format | Use it in | Notes |
| --- | --- | --- |
| Raw disk image `.img` | UTM, QEMU | Always available, no extra tool. In UTM: new VM, then Existing drive, then pick the `.img` file. In QEMU: `-drive file=disk.img,format=raw`. |
| `.qcow2` | UTM, QEMU | Converted with `qemu-img`. Empty areas of the drive are not stored, so the file can be smaller than the drive. |
| `.vmdk` | VMware Fusion, VMware Workstation, VirtualBox | Converted with `qemu-img`. |
| `.vdi` | VirtualBox | Converted with `qemu-img`. In VirtualBox: new VM, then Use an existing virtual hard disk file, then pick the `.vdi` file. |
| `.vhdx` | Hyper-V, Windows virtual machines | Converted with `qemu-img`. |

The converted formats need `qemu-img`:

- If QEMU is installed with Homebrew (`brew install qemu`), the app finds
  `qemu-img` in `/opt/homebrew/bin` or `/usr/local/bin`.
- If QEMU is not installed but UTM.app is, the app uses the `qemu-img` library
  that comes inside UTM.app, through the small `qemulaunch` helper.
- If neither is found, the format picker still lists all formats. When you
  click **Save Image**, the app stops before the save starts and shows a plain
  message: install UTM first from `mac.getutm.app`, then try again. Raw disk
  image (.img) works without UTM.

The app needs the drive size in free space for a raw image, and about twice
the drive size for a converted format, because the raw copy and the converted
file exist at the same time.

### Will the image boot in a virtual machine?

The image holds the exact bytes of the source drive, so it boots if the
virtual machine matches what the drive holds:

- **The processor must match.** A copy of an Intel/AMD disk (Windows or Linux)
  needs a virtual machine with an Intel/AMD (x86_64) processor. On an Apple
  silicon Mac, UTM can emulate an x86_64 PC (slow), and VirtualBox is not
  available. A disk from an Apple silicon Mac needs an ARM virtual machine.
- **Firmware and disk controller.** A drive with a GUID Partition Map (GPT)
  and a UEFI boot loader (most Windows 10 and 11 installs, most Linux
  installs) needs UEFI boot in the virtual machine and a disk controller the
  system has drivers for (SATA/AHCI or NVMe; Linux installs often need SATA
  instead of virtio). An old MBR/BIOS Windows install needs legacy BIOS boot.
- **Windows on other hardware.** A Windows copy from a real PC can start in a
  virtual machine but may stop with a blue screen or ask for repair, because
  it expects the old motherboard and its storage drivers. A Linux copy
  usually boots. Windows 11 may ask for TPM 2.0 and Secure Boot; turn those
  on in the virtual machine settings.
- **macOS copies are the hard case.** A raw copy of a macOS boot disk is
  usually not bootable as a virtual machine disk: macOS expects Apple
  hardware and the boot setup that macOS made for that Mac. On an Apple
  silicon Mac, use UTM's macOS virtual machine (it installs macOS from an
  Apple restore image), not a copy of the Mac's disk. On an Intel Mac,
  VMware Fusion can start a macOS copy when the copy matches what Fusion
  supports; that is not guaranteed.
- **Use a clean copy.** Do not save the disk this Mac is running from if you
  need a consistent image. Copy the drive while it is not in use, as
  described under Limits.

Not tested here: a real boot of a saved image inside a virtual machine. This
Mac is an Intel Mac and no bootable Windows or Linux source disk was
available. Tested here: the raw save, the verification, and the conversion of
the raw copy to `.qcow2`, `.vmdk`, `.vdi` and `.vhdx` with UTM's `qemu-img`,
each compared back to the source and found identical.

### What about .iso?

An `.iso` file is an optical disc image (CD/DVD). It cannot hold a whole
bootable hard drive with a partition table. A drive copy must be a disk image
(`.img`) or a virtual machine disk (`.qcow2`, `.vmdk`, `.vdi`, `.vhdx`). So
the app does not write `.iso` files.

### Put a raw image on a drive later

To put a raw `.img` back on a physical drive, use Disk Utility's Restore, or in
Terminal (replace `diskN` with the target drive number from `diskutil list`;
this erases the target drive):

```sh
sudo diskutil unmountDisk force /dev/diskN
sudo dd if=/path/to/disk.img of=/dev/rdiskN bs=4m
```

A `.qcow2`, `.vmdk`, `.vdi` or `.vhdx` file is for virtual machines. Convert
it to raw first with `qemu-img convert -f vmdk -O raw file.vmdk disk.img` (or
`-f qcow2`, `-f vdi`, `-f vhdx`), then use the `dd` command above.

## Using a USB docking station (FIDECO YPZ04-S2HC)

The FIDECO YPZ04-S2HC is a two-bay dock with a USB 3.0 connection and its own
one-button copy function. When the dock is connected to a Mac, macOS shows each
drive in it as its own external USB drive. The app works with the dock like
this:

- Both drives appear in the lists with a blue **External USB** badge. Their
  USB serial number is shown under the drive name so you can tell two
  same-model drives apart.
- Click **Scan Again** after you insert or swap a drive. The dock can take a
  few seconds before a new drive shows up.
- Put the source drive in one bay and the target drive in the other. The app
  does not care which bay is which. The dock's own copy button copies from
  bay 1 (source) to bay 2 (target) without the Mac, so do not press it while
  the app copies.
- Use the dock's power adapter for 3.5-inch drives. Connect the dock to a
  USB 3 port with its own cable.
- The helper keeps the Mac from idle sleep and the disks from idle sleep while
  it copies. Closing the lid of a laptop can still put it to sleep; keep the
  lid open during a long copy.
- If a copy fails, the app tells you to check the dock cable, its power and
  that each drive sits fully in its slot. Then click **Scan Again** and try
  again.
- When the clone or format is done, click **Eject Target** before you remove
  the drive from the dock.

## Bootable USB

The app runs from macOS. A Mac can only boot from a USB stick that contains a
complete macOS installation, and such an installation is made by the macOS
installer (`createinstallmedia`) or by installing macOS onto the stick from
another Mac — this app does not make a bootable macOS USB.

Ways to use the app for a machine that should not, or cannot, boot normally:

1. **Clone from a running Mac.** Connect the source drive (or the target
   drive) through a USB or Thunderbolt adapter to a working Mac and run the
   app. This covers the common case: a Mac that starts fine and gets a new,
   larger drive.
2. **Clone from a second macOS on an external drive.** Install macOS onto an
   external USB or Thunderbolt drive, copy `DriveCloner.app` to it, start the
   Mac from it (Intel: hold Option; Apple silicon: hold the power button and
   pick the drive, after enabling external boot in Startup Security Utility),
   then clone from there. This gives a clean copy of a boot drive because the
   source drive is not running.
3. **A Linux live USB** can boot Intel Macs only, not Apple silicon Macs, and
   this app is a macOS app, so it does not apply.

## Project layout

```
Package.swift
Sources/DriveCloner/          SwiftUI app
  DriveClonerApp.swift        app entry, --scan mode, quit handling
  ContentView.swift           UI: drive lists, progress, log, format sheet
  AppModel.swift              state, validation, clone/format jobs, polling
  DiskScanner.swift           diskutil plist parsing, boot disk detection
  PrivilegedRunner.swift      admin script runner (osascript), commands
  Models.swift                DiskInfo, FormatSpec, CloneStatus, Shell.quote
Sources/clonehelper/main.swift  root helper: raw copy, status file, stop file
Sources/qemulaunch/main.c     launcher that runs UTM's qemu-img library
build_app.sh                  builds and packages DriveCloner.app
make_installer.sh             builds the macOS installer build/DriveCloner-1.0.dmg
Resources/AppIcon.icns        app icon (grey and neon green, optional for the build)
```
