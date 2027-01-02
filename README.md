# Drive Cloner

A small macOS app that makes a complete block-by-block copy of a hard drive or
solid state drive. It copies every block, including the partition table and the
boot files. It does not look at file systems, so it copies macOS, Windows and
Linux drives the same way.

Runs on Apple silicon and Intel Macs (macOS 13 or later).

## Tabs

The window has five tabs at the top:

1. **Disk Clone**: copy one drive to another drive.
2. **Disk Image**: save a drive in one image file for a virtual machine.
3. **USB Stick**: copy a drive or flash a `.iso` / `.dmg` image to a USB stick.
4. **Disk Repair**: verify or repair a disk or volume, and see disk information
   and SMART health.
5. **Downloads**: download Linux ISOs, Windows ISOs, or macOS installers.

## What the app does

- **Scans for drives**: lists every internal and external physical drive,
  including USB sticks and USB drives, with its name, size, bus and partition
  map. A USB drive is found even when some disk details are slow to answer.
  The drive this Mac started from is marked. Drives on USB (for example in a
  docking station) get an **External USB** badge and show their USB serial
  number, so two drives of the same model can be told apart.
- **Partitions and volumes in a tree**: under each drive, its partitions and
  volumes are shown as indented sub-items, like sub-folders. Each row shows
  the type, the size and where it is mounted. File systems from macOS (APFS,
  HFS+), Windows (NTFS, FAT32, FAT16, exFAT) and Linux (ext2/3/4, swap, LVM,
  RAID, and other types) are named in plain words. The arrow next to a drive
  shows or hides its sub-items. Picking the drive (or any sub-item) picks the
  whole drive, so every partition and volume is copied in one go.
- **Source and target**: pick one drive to copy from and one drive to copy to.
- **Format target**: erase the target with a partition map and format of your
  choice (GUID Partition Map or Master Boot Record; Free Space, ExFAT,
  MS-DOS FAT32 or APFS). This is optional: a clone overwrites the whole target
  drive anyway.
- **Eject target**: safely eject an external target drive before you remove
  it from the dock.
- **Disk repair**: open the **Disk Repair** tab to check or repair a disk. Pick
  a whole drive to check or repair its partition map, or pick a partition or
  volume to check or repair its file system. The window also shows **Disk
  information** from `diskutil info` and the **SMART health status** of the
  drive. SMART shows **Verified** when the drive reports no problem, **Failing**
  with a red warning when the drive reports a problem, or **Not supported** when
  the drive or its connection does not report SMART health. You can also click
  **Refresh Info**. **Verify** (like First Aid) only
  reads the disk and shows the `diskutil` report. **Repair** asks for
  confirmation and your administrator password, then lets `diskutil` try to
  fix the problems. Disk utilities also work when no target drive is picked.
  macOS 15 has no `diskutil` command to defragment a disk or repair file
  permissions: `repairPermissions` was removed. APFS and solid state drives
  do not need defragmenting. Verify and Repair check the file system and its
  permissions. If a volume is in use (for example the startup disk), repair
  may not run. In that case, start the Mac from another macOS disk and try
  again.
- **Browse files and copy them**: right-click a drive in the drive list and
  choose **Browse Files…**. Pick a mounted volume, or click **Mount
  Read-Only** for an unmounted volume. Select a file or folder and click
  **Copy Selected…**. Pick another drive, a mounted NAS, or a network server
  folder in the folder picker. Copying keeps the source drive unchanged. If a
  name already exists in the destination, the app asks before it replaces it.
  If a server is not in the folder picker, connect to it in Finder first
  (Command-K).
- **Copy or flash to a USB stick**: open the **USB Stick** tab. Pick an
  external USB stick as the target. The source can be a drive
  or a `.iso` / `.dmg` image file. Then click **Copy to USB Stick** (or
  **Flash Image to USB Stick**). The stick must be at least as large as the
  source drive or the image. The app writes every byte to the stick (like
  `dd`) and verifies it by default. A bootable `.iso` or `.dmg` makes a
  bootable live USB stick. See "USB stick copy" below.
- **Download images**: open the **Downloads** tab, or click **Download
  Image…** in the USB Stick tab. The **Linux ISOs (OpenSource)** section has
  two lists. **Latest ISO
  links** shows recent releases from DistroWatch's public releases page that
  have a direct `.iso` link. Pick one and the app downloads it from the
  distribution's own link into a folder you choose, then sets it as the USB
  image file. **Top 100 distros** shows the DistroWatch Page Hit Ranking top
  100 for the last 12 months. It checks the linux.wtf Catalog API (an
  independent public catalog, not a DistroWatch service) for direct ISO
  links. Distros with a direct link can be downloaded in the app. For the
  other distros, the app shows that no direct ISO link exists. The
  **Windows ISOs (Microsoft)** tab offers official English Windows 11 (x64
  and Arm64) and Windows 10 (x64) ISOs. The app asks Microsoft's own download
  service for a fresh link when you click **Download ISO**, because Microsoft
  links expire. If Microsoft changes its service, the tab has a button to
  open Microsoft's download page. A Windows ISO is a large installer image,
  not a live desktop. The **macOS installers (Mist)** tab uses the `mist`
  command-line tool from Mist (`mist-cli`) to list macOS installers and can
  save one as a DMG in a folder you choose. Mist and `mist-cli` are separate
  free tools from ninxsoft and are not included with Drive Cloner; the
  window links to them and explains how to check again. A Mist DMG holds a
  macOS installer app, not a live USB image: do not flash it raw to a USB
  stick to boot it. Use Apple's `createinstallmedia` or Mist's bootable
  installer option for a bootable macOS USB stick.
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
  virtual machines: raw `.img`, raw `.iso`, QEMU/UTM `.qcow2`,
  VMware/VirtualBox `.vmdk`, VirtualBox `.vdi` or Hyper-V `.vhdx`. **Verify
  after save** works like **Verify after copy**. See "Save to an image file"
  below.
- **Safety checks**: a drive cannot be its own target. The boot drive cannot
  be a target. A target smaller than the source is refused. A confirmation
  shows before anything is erased.

The app asks for an administrator password each time it formats, clones or
saves an image, because raw access to a drive needs root.

## Check for updates

Open the **Drive Cloner** menu and click **Check for Updates…**. The app asks
GitHub for the newest release. If a newer version exists, click
**Download and Install**. The app downloads the DMG with a progress bar,
checks its SHA-256 hash against the hash published on GitHub, and then
installs it in Applications. If the hash does not match, the app does not
install the file. This needs an internet connection.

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
- **Mounted disk images**: mounted `.dmg` files and other disk images are not
  shown in the drive lists, so a mounted image cannot be picked as a source or
  target. If an image is mounted but its file was moved or deleted, the scan
  puts a note in the Activity log that names the disk and the missing file.
- **Target connection**: use a good USB 3 / Thunderbolt dock or adapter. A
  failing connection shows up as a read or write error; the clone then stops
  and reports failure.

## Save to an image file (for virtual machines)

Open the **Disk Image** tab. You see the source drive list and, instead of a
target drive, an image file panel:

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
| Raw disk image `.iso` | UTM, QEMU, tools that ask for `.iso` | Always available, no extra tool. This is the same raw copy as `.img`, saved with a `.iso` file name. It holds the whole drive, not an ISO 9660 optical disc. |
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
  image (.img or .iso) works without UTM.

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

An ISO 9660 `.iso` file is an optical disc image (CD/DVD). It cannot hold a
whole bootable hard drive with a partition table. Drive Cloner's `.iso`
format is different: it saves the same raw disk image as `.img`, with a
`.iso` file name. It holds the whole drive (partition table, boot files,
every partition), and it is not an ISO 9660 optical disc.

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

## USB stick copy

Open the **USB Stick** tab to write a source to an external USB stick or USB
drive. This tab lists only external USB drives in the target column. Pick
the source at the left:

- **Drive**: copy a whole drive, the same raw copy as **Clone**.
- **Image file (.iso / .dmg)**: click **Choose Image…** and pick a `.iso`
  (for example a Linux live ISO) or a `.dmg` file. The app flushes the image
  to the USB stick byte for byte, the same way `dd` does. An `.iso` file is
  read directly. A `.dmg` file is mounted read-only as a disk device while it
  flashes, then unmounted again. This makes a bootable live USB stick when the
  `.iso` or `.dmg` is a bootable image (most Linux distro ISOs are).

The USB stick must be at least as large as the source drive or the image,
because the app copies every block. It asks for confirmation, erases the
whole stick and verifies the copy when **Verify after copy** is on. When it
is done, the USB stick holds the same bytes as the source or image,
including the partition table and any boot files that were in it.

The USB stick is flashed with the image unchanged. It starts a computer in
the same way as that image: a bootable Linux `.iso` or a bootable `.dmg`
makes a bootable live USB stick. The app does not add boot files to an image
that cannot boot, does not install macOS and does not change boot settings.
To boot a Linux live USB on an Intel Mac, shut down, connect the stick, then
hold Option at startup and pick the USB drive. Apple silicon Macs usually do
not boot Linux live USBs. A USB stick starts a Mac only if the source drive
or image can already start that Mac. That depends on the source and on the Mac:

- **Windows or Linux (UEFI)**: a bootable UEFI install on the source drive
  usually boots from the copy. A legacy BIOS/MBR Windows copy may need the
  boot order fixed.
- **Intel Macs**: a raw copy of an APFS macOS drive to an equal or larger USB
  drive is usually bootable. Hold Option at startup to pick it, or bless it
  with `bless` / Startup Disk.
- **Apple silicon Macs**: a raw copy of a macOS drive usually does not boot.
  Apple silicon only starts from a macOS installation that macOS set up
  itself (signed system volume, boot policy). Use Apple's installer or
  Migration Assistant for that.
- **This Mac's running drive**: files can change while the copy runs, so the
  copy can be inconsistent. Quit other apps first, or copy from a second
  macOS installation.

The DriveCloner app itself cannot boot a Mac on its own. To run Drive Cloner
from a USB stick, the stick needs a complete macOS installation: make a
macOS installer USB with Apple's `createinstallmedia` (from an **Install
macOS** app), or install macOS onto the stick from another Mac, then copy
`DriveCloner.app` to the stick. Start the Mac from it (Intel: hold Option;
Apple silicon: hold the power button and pick the drive, after enabling
external boot in Startup Security Utility). A Linux live USB boots Intel Macs
only.

Other ways to use the app for a machine that should not, or cannot, boot
normally:

1. **Clone from a running Mac.** Connect the source drive (or the target
   drive) through a USB or Thunderbolt adapter to a working Mac and run the
   app. This covers the common case: a Mac that starts fine and gets a new,
   larger drive.
2. **Clone from a second macOS on an external drive.** Install macOS onto an
   external USB or Thunderbolt drive, copy `DriveCloner.app` to it, start the
   Mac from it, then clone from there. This gives a clean copy of a boot drive
   because the source drive is not running.

## Project layout

```
Package.swift
Sources/DriveCloner/          SwiftUI app
  DriveClonerApp.swift        app entry, --scan mode, quit handling
  ContentView.swift           UI: tabs, drive lists, progress, log, format sheet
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
