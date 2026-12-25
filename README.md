# HuaiDJ Toolbox

English · [简体中文](README.zh-CN.md) · [Release v2.3.0](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.3.0) · [SHA-256](SHA256SUMS-2.3.0.txt)

Prepare tracks for a DJ player: convert copies, screen suspect audio, and rehearse USB operations on a simulated drive.

## Download 2.3.0

### Windows x64

[**HuaiDJ-Toolbox-2.3.0-Windows-x64.zip**](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.3.0/HuaiDJ-Toolbox-2.3.0-Windows-x64.zip) — 225,136,301 bytes · 29 files · portable ZIP, no installer.

SHA-256 of the ZIP:

```text
6047302875a3a47f0dbe635b250402650c16fc1843f7506835f084c896dcdc13  HuaiDJ-Toolbox-2.3.0-Windows-x64.zip
```

The package also carries a `SHA256SUMS.txt` for its bundled files (29/29 pass in the release run); `HuaiDJ.Converter.exe` SHA-256 `21c3bec920163d108980a121b6690c301b574590d40f9a4de64556122a35aafc`.

### macOS 13+ · Apple Silicon and Intel

Download the build for your Mac's chip. From the Apple menu at the top-left of the screen, open **About This Mac**: a **Chip** row such as Apple M1, M2, M3 or M4 means Apple Silicon; a **Processor** row naming Intel means Intel.

| Build | Download | Bytes | SHA-256 of the ZIP |
| --- | --- | ---: | --- |
| Apple Silicon (arm64) | [HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.3.0/HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip) | 69,879,994 | `811659085aecfbb7e3b7cbe8bf51fde7b36b77f4a8a31cdfbbb595b5afc95b8b` |
| Intel (x86_64) | [HuaiDJ-Toolbox-2.3.0-Mac-Intel.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.3.0/HuaiDJ-Toolbox-2.3.0-Mac-Intel.zip) | 85,393,589 | `c141bb2a89a17fc16d045a28207e13b8d704f845b699eaba1ac0751ea6a2c0f0` |

Both Mac ZIPs extract to `HuaiDJ.app`. They are **ad-hoc signed, not notarized**, and were **built and tested in GitHub-hosted macOS 15 CI runners (arm64 and x86_64), not on a physical Mac**.

`Get-FileHash` prints the digest in upper case and `shasum -a 256` prints it in lower case; compare ignoring case. The same values are in [SHA256SUMS-2.3.0.txt](SHA256SUMS-2.3.0.txt).

2.3.0 is available for **Windows x64, macOS Apple Silicon and macOS Intel**.

![Audio-quality check in the Chinese Windows interface: the file my rekordbox mix.wav is shown with the verdict 无法判断 (cannot determine)](docs/images/quality-2.2.2.png)

*Chinese Windows interface screenshot from the 2.2.2 offscreen suite (kept because these views are unchanged in 2.3.0). A normal audio file whose name contains “rekordbox” is checked instead of being refused; this test track's verdict is “无法判断” (cannot determine).*

![USB tools in simulation mode: the FAT32 format confirmation dialog for a 1 TB virtual disk](docs/images/usb-simulation-2.2.2.png)

*Chinese Windows interface screenshot from the 2.2.2 offscreen suite (kept because the simulation dialog is unchanged in 2.3.0). The dialog names a simulated 1 TB disk as the target, not a real USB drive. A simulation never proves that a real drive is safe to remove.*

## Requirements

### Windows x64

- About 562 MB free after extraction (the ZIP is 225 MB, 29 files).
- No .NET install, system Node.js or installer: the .NET runtime, ffmpeg/ffprobe, the quality-check helper and official Node.js v24.18.0 are bundled.
- Keep the whole extracted folder together; do not copy `HuaiDJ.Converter.exe` on its own.
- The Windows build is unsigned; SmartScreen may warn. Check the SHA-256 and the download source first.
- Tested on one Windows x64 host only; the minimum Windows version was not separately verified.

### macOS 13 or later

- **Apple Silicon (arm64) or Intel (x86_64):** download the matching ZIP. The archive extracts to `HuaiDJ.app`; keep the whole app bundle together.
- The app bundles the Swift shell, the shared C# audio helper (self-contained .NET), the Rust quality-check helper and ffmpeg/ffprobe. No separate .NET, Rust or Node.js install is needed.
- The Mac builds use ad-hoc signatures (`codesign --sign -`) and are **not notarized**. Gatekeeper may refuse the first launch; only open the app after checking the SHA-256 and the download source.
- Built and tested only in GitHub-hosted macOS 15 runners (arm64 and x86_64); **not physically tested on a Mac**. Other macOS versions, real USB/deck hardware and interactive desktop use are unverified.

## First run

### Windows

In PowerShell, from the folder where the ZIP was downloaded:

```powershell
Get-FileHash .\HuaiDJ-Toolbox-2.3.0-Windows-x64.zip -Algorithm SHA256
Expand-Archive .\HuaiDJ-Toolbox-2.3.0-Windows-x64.zip -DestinationPath .
.\HuaiDJ-Toolbox-2.3.0-Windows-x64\HuaiDJ.Converter.exe
```

The digest printed by `Get-FileHash` must match the SHA-256 above (it is printed in upper case). The archive extracts to `HuaiDJ-Toolbox-2.3.0-Windows-x64\`; keep all of its files and folders together. First success: the **坏DJ转换工具箱** window opens on **音频转换** (Convert), with **音质检测** (Check) and **U 盘工具** (USB tools) in the top bar.

1. Press Ctrl+O and add a disposable audio file (not your only copy).
2. Under **音频转换**, choose a player, pick a new output folder with **更改** (Change), then click **转换** (Convert).
3. When the row shows **已完成** (Done), open **打开结果** (Open results) or **查看输出文件** (View output file) and compare the copy with the original. Source files are not modified.

### macOS

Verify the ZIP, extract it and open the app:

```bash
shasum -a 256 ~/Downloads/HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip
ditto -x -k ~/Downloads/HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip ~/Desktop
open ~/Desktop/HuaiDJ.app
```

Use the Intel ZIP on an Intel Mac. First success is the **坏DJ转换工具箱** window on **音频转换** (Convert) with **音质检测** (Check) and **U 盘工具** (USB tools) in the top bar. Add audio with ⌘O, convert with ⌥1, check with ⌥2 and open USB tools with ⌥3. If Gatekeeper blocks the first launch, check the SHA-256 first; only then use Finder's Control-click → Open for this ad-hoc-signed build.

## Three tools

| Page | What it does |
| --- | --- |
| 音频转换 · Convert | Choose a player and export copies to a new folder. The original is left unchanged. |
| 音质检测 · Check | Read the short verdict first; a result may be “无法判断” (cannot determine). Use it to screen, not to prove provenance. |
| U 盘工具 · USB | Rehearse format and eject on a simulated device or temporary image. 2.3.0 also lists real single-partition USB drives for check / safe eject / preview and quick FAT32 format (admin); multi-partition drives are not listed. Real format and eject are still unverified. |

## What's new in 2.3.0

- **Windows local decryption**: NCM, QQ QMC/QTag/MusicEx, Kugou KGM/VPR/KGG and Kuwo KWM. NCM import reads only the file header; decryption happens per track at conversion.
- **macOS 2.3.0 adds NCM**: pure C# local decryption. Dragging in an NCM reads header info only; conversion decrypts and writes title/artist/album/cover back. The Mac build has no QQ/Kugou/Kuwo crypto.
- **Unified file-name/tag rules**: outputs keep the “Artist - Title” original name; missing tags are filled from the file name; AIFF exports are re-read to verify title/artist/album.
- **Multi-track files are no longer silently truncated**: a file with 2 or more audio tracks is refused at the read stage (“single-track only”) with no output.
- **Windows quality check uses the K1–K9 forensics kernel** (`huaidj-quality-forensics`): results merge into the existing five-field “说明”; transcoding/upsampling/enhancement clues upgrade the verdict to “需复核”; K8 is skipped when there is no paired sample. Still screening evidence only — it never proves a file is truly lossless or from a master.
- **Windows real USB tools keep real paths only**: auto-detect single-partition USB, check / safe eject, or preview and quick-format to FAT32 (admin required); no more forced playback-device selection.
- **Second launch forwards**: launching the app again with a file while it is running forwards to the existing window's import queue.
- **Bundled integrity**: Node, the USB scripts, ffmpeg/ffprobe, RekordRipperHelper, QualityCheck and HuaiFat all carry fixed SHA-256 checks (29/29 pass in the release run).

## What's new in 2.2.2

- **Self-contained Windows package.** The ZIP carries the single-file .NET app, ffmpeg/ffprobe, `QualityCheck.exe`, USB scripts, licenses and the official Node.js v24.18.0 win-x64 runtime. No .NET or system Node.js install is needed. Player recommendations start only `tools\runtime\node.exe` from the app folder; they do not search `Program Files` or `PATH`, and fail with an error if the bundled runtime is missing instead of falling back.
- **Renamed libraries are refused.** If the audio's folder or any parent folder contains `master.db`, `master.db-wal`, `master.db-shm`, `rekordbox.xml` or `export.pdb`, the path is refused even when the folder itself was renamed. Only directory entry names are checked; database contents are never opened.
- **Normal audio named “rekordbox” is allowed again.** Files such as `my rekordbox mix.wav` are accepted. Symbolic links and junctions are resolved and both the spelled path and the real target are checked: aliases to ordinary audio pass, aliases into a protected path are refused.
- **Restored test coverage.** The Windows WPF integration suite (38 checks) and the USB simulation checks (29) run again; the offscreen suite drives the real window flow and the real `QualityCheck.exe` subprocess. The restored macOS QA harness (queue/media probe, simulated USB checks and UI snapshots), parity checks, RC4/WmaCheck/matrix suites and the 17-sample quality04 suite compile and pass in GitHub macOS 15 CI for arm64 and x86_64.
- **macOS 2.2.2 packages.** Apple Silicon and Intel builds are assembled from the fix4-r2 source by `macOS/build.sh` on GitHub-hosted macOS 15 runners: Swift/C and the Rust helper compiled, the self-contained C# helper published, ad-hoc signed, deep-verified, zipped and re-read.
- **Offscreen arguments are a whitelist.** Only `--offscreen <dest> [<input> [--smoke|--suite|--simulation]]` is accepted; other arguments exit with code 2. `--suite` and `--simulation` exist only in test builds, and the release package rejects them with exit code 2.
- **No longer included:** the 2.2.1 manual check for legacy WAV attachments.

## Verified scope

The 2.3.0 verification from the release run (summarized; the 2.2.2 evidence tables below remain as historical record):

- **Windows:** 7 output formats × 8 extra input formats matrix passed; real NCM (FLAC/MP3 payload) and synthetic QMC smoke passed; synthetic NCM regression passed; a dual-track MP4 is explicitly refused with 0 output; 100 NCM imports render the queue in about 1–2 s; the new QualityCheck emits K1–K9 results on WAV/MP3 and keeps the five fields.
- **macOS:** GitHub Actions arm64 and x86_64 `scope=all` synthetic CLI regression passed (547 matrix, RC4, WmaCheck, unified naming/AIFF, synthetic NCM); `scope=desktop` native build, ad-hoc signing and LaunchCheck passed. Related runs: all `51733390096` / `51733398931`, desktop `51733406687` / `51733414485`, launch `51737471809` / `51737481347`.
- **Bundled integrity:** Windows in-package `SHA256SUMS.txt` 29/29 passed; `HuaiDJ.Converter.exe` SHA-256 `21c3bec920163d108980a121b6690c301b574590d40f9a4de64556122a35aafc`.

Neither platform is acceptance for physical hardware, a real desktop session, a real library, a clean OS or Apple signing/notarization. Historical 2.2.2 evidence: an independent review of the 2.2.2 Windows build (fix4-r2) passed the **offline, self-contained packaging and evidence chain** only; the two macOS 2.2.2 packages were built and tested on GitHub-hosted macOS 15 runners only.

Verified on one Windows x64 host with synthetic audio and virtual disk images (2.2.2):

| Area | Result |
| --- | --- |
| Independent review | PASS: static 125/125, dynamic 44/44, `verify_fix4.py` 67/67, DELIVERABLES 141/141 |
| Offscreen WPF suite | 38/38: real WPF window flow and real `QualityCheck.exe` child process; renamed-library refusal shown in the UI; 1 TB virtual FAT32 format / cancel / refuse / eject |
| USB simulation | 29 PASS; 55 workflow cases with 1 TB and 1 TiB sparse FAT32 images; 0 physical disk requests |
| Boundaries, CLI, audio | Boundary v2 probes (Allows 54/54, SourcePath 23/23, AudioFiles 17/17); Windows CLI 30/30; Mac shared-core CLI 41/41 on the Windows host; 17 audio samples, 5 same-path retries and cancel |
| Package integrity | 27/27 extracted files match; 26/26 bundled `SHA256SUMS` entries pass; clean-room rebuild produced byte-identical DLL and EXE |
| Bundled Node.js | Official v24.18.0 win-x64; controlled “no system Node” runs; renaming the bundled runtime makes the chain fail with no fallback |

Built and tested in GitHub-hosted macOS 15 CI runners, not physical Macs (2.2.2):

| Area | Apple Silicon run 51324700276 (`macos-15`) | Intel run 51324718674 (`macos-15-intel`) |
| --- | --- | --- |
| Build | Swift/C and Rust helper compiled; self-contained C# helper published; `HuaiDJ.app` 2.2.2 assembled for arm64 | Same for x86_64 |
| Signature and package | Ad-hoc signed; `codesign --verify --deep --strict` passed; ZIP re-extracted and re-verified; `LaunchCheck` GUI PASS (Finder launch, one main window, second open keeps the same PID, clean exit) | Same on x86_64 |
| QA harness | `USB PASS: simulations only`; `QUEUE PASS` (metadata, conversion, duplicate-add, parallel, guard, cancellation, report, rename, review, UI snapshots) | Same on x86_64 |
| Parity and suites | `PARITY PASS` (tags/roles/date/cover, AAC 44.1/48k, boundary v2); quality04 17 samples + 5 same-path retries + GUI stdin cancel; RC4, WmaCheck and matrix suites exit 0 | Same on x86_64 |
| Receipt | `MAC RECEIPT arm64 ab8448f5… 69877763` | `MAC RECEIPT x86_64 cdd30423… 85394695` |

Not verified (still open for 2.3.0):

- Physical Mac hardware and hands-on Finder/GUI use: the Mac apps ran only in GitHub-hosted macOS 15 runners.
- Real USB drives, real formatting or eject, real player/drive compatibility. The tested Aigo U350 is dual-partition (29 GB FAT32 + 0.29 GB hidden) with a PIONEER rekordbox library, and the 2.3.0 scanner only lists single-partition drives, so it is not shown. No real drive was erased.
- Kugou/Kuwo real samples and QQ MusicEx/KGG needing explicit keys were not tested (per the user's request, not a priority).
- Hands-on WPF desktop interaction, DPI and multi-monitor behavior.
- A real rekordbox library.
- A clean OS/VM beyond the controlled same-host clean-room run.
- Apple code signing/notarization or an installer.
- Windows versions other than the test host; older builds were not re-tested this round.

## Limits and warnings

> [!WARNING]
> **Only simulated USB devices and temporary images were fully tested. A simulation never proves that a real drive is safe to remove.** Formatting erases the selected partition; eject affects the entire device. Do not try this on your only copy; verify the target and back up before any real-disk use. Real USB drives, real formatting and real deck compatibility are not verified for this release.

- **Three tools only.** Audio conversion, audio-quality check and USB tools. There is no audition, notes review or CSV re-import, and no direct rekordbox database access; the library guard only inspects directory entry names.
- **Decryption scope.** Windows supports NCM, QQ QMC/QTag/MusicEx, Kugou KGM/VPR/KGG and Kuwo KWM; the Mac build supports NCM only (no QQ/Kugou/Kuwo crypto). Real Kugou/Kuwo samples and key-requiring QQ variants are untested.
- **Conversion cannot recover missing detail.** Turning a lossy file into a lossless one does not improve its quality. Compare the copy with the source; only new files are written.
- **A quality check is screening, not proof.** The verdict can be “无法判断” (cannot determine), and it does not prove where a file came from. The K1–K9 forensics kernel only upgrades clues into “需复核”; it never proves true lossless or master provenance. The device recommendations are 13 hardcoded models, and K1–K9 currently runs only in the Windows QualityCheck.
- **The library guard is name-based.** Folders named exactly `PIONEER`, `PIONEER DJ`, `PioneerDJ` or `AlphaTheta`, names containing `rekordbox`, database extensions and the five marker file names are refused. If the marker files were renamed too, the library cannot be recognised by name alone. Other name variants are not blocked by name.
- **Unsigned/ad-hoc, portable builds.** Windows may show a SmartScreen prompt; the Mac apps are ad-hoc signed and not notarized, so Gatekeeper may block the first launch. Check the SHA-256 and source first.
- **Removing or rolling back.** Close the app and delete the folder you extracted (`HuaiDJ.app` on macOS); there is no installer or system-level install. Exported copies stay where you saved them. For the older release see the next section.

## Previous release (2.2.2)

Version 2.2.2 is kept for rollback. 2.3.0 supersedes it on both Windows and macOS; the 2.2.2 assets were not re-tested in this round.

| Platform | Download |
| --- | --- |
| macOS 13+, Apple Silicon | [HuaiDJ-Toolbox-2.2.2-Mac-Apple-Silicon.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.2/HuaiDJ-Toolbox-2.2.2-Mac-Apple-Silicon.zip) |
| macOS 13+, Intel | [HuaiDJ-Toolbox-2.2.2-Mac-Intel.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.2/HuaiDJ-Toolbox-2.2.2-Mac-Intel.zip) |
| Windows x64, superseded by 2.3.0 | [HuaiDJ-Toolbox-2.2.2-Windows-x64.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.2/HuaiDJ-Toolbox-2.2.2-Windows-x64.zip) |

[2.2.2 release notes](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.2) · [2.2.2 source](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.2) · [SHA256SUMS-2.2.2.txt](SHA256SUMS-2.2.2.txt) · Older 2.2.1 assets: [release page](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.1) · [SHA256SUMS-2.2.1.txt](SHA256SUMS-2.2.1.txt)

The 2.2.x Mac apps use ad-hoc signatures without Apple notarization; the 2.2.1 Windows build needs a local Node.js install.

## Help and contributing

- **Report a problem:** [open an issue](https://github.com/huaidj/huaidj-toolbox-mac-ci/issues). Include your Windows or macOS version, Mac chip if relevant, package version and steps that reproduce with synthetic audio or a temporary image. Do not attach private music, logs or real library data.
- **Source scope:** main holds the current macOS build project (`macOS/`, `engine/`, `detector/`, `tests/`) and the shared core; CI builds the Mac packages from branch `release/toolbox-2.3.0-unified`. The Windows build is distributed here as a binary; the older source is tagged [v2.2.2](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.2) / [v2.2.1](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.1).
- **Contributing:** focused fixes and documentation pull requests are welcome. Keep the three-tool scope, use synthetic fixtures and state what you actually ran.
- **Interface language:** the app UI is Chinese. The English and Simplified Chinese READMEs cover the same content.

## License

HuaiDJ Toolbox is licensed under the GNU General Public License v3.0; see [LICENSE](LICENSE). The Windows ZIP bundles ffmpeg/ffprobe, the .NET runtime, Node.js v24.18.0 and other components under their own licenses and notices; see `licenses\` and `THIRD_PARTY_NOTICES.md` inside the package. The Mac ZIPs bundle ffmpeg/ffprobe and .NET runtime components under their respective licenses.

© 2026 坏DJ
