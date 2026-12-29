# Mac 2.3.1 Preview 1

Based on v2.3.0. Requires macOS 15 or later. Use a separate QA session. No Developer ID or notarization. This preview uses simulated USB storage only. No physical device was used for acceptance.

The app checks the public GitHub Releases list at startup and daily. Disable automatic checks or preview results in the app menu under 软件更新. GitHub receives an ordinary HTTPS request without account credentials, local paths or media. Busy queues, reading, child processes and pending disk operations defer the check. Successful checks offer a link to the exact GitHub release page for a compatible ZIP. The software does not download, execute or install updates. There is no independent trusted release verification key configured. Verify the checksum before opening any manual download. Keep your working version. Respect macOS security warnings.

## Reproduce the preview

Run from a clean checkout, with Xcode, Python 3.12, numpy 2.2.6, Pillow 11.3.0, soundfile 0.13.1, mutagen 1.47.0 and full FFmpeg for synthetic fixtures. The isolated build accepts a SHA-256 pinned B05R input for each architecture. Only Helpers, Frameworks and Resources are reused. The GUI, version metadata and outer ad hoc signature are rebuilt. Run the two invocations serially in a clean graphical session. Native Intel validation requires an Intel machine. A successful x86_64 run on Apple Silicon indicates Rosetta only.

    bash preview/build.sh /path/to/HuaiDJ-B05R-arm64-QA.zip arm64
    bash preview/build.sh /path/to/HuaiDJ-B05R-x86_64-QA.zip x86_64

For source builds of the helpers see the companion media source archive, including FFmpeg 9.0.3, LAME 3.100, zlib 1.3.1, checksums and build scripts. Run preview/scripts/pins.py on the final signed media layout before compiling engine and detector. Both helpers depend on generated SHA-256 constants. Build with .NET 10 single-file self-contained publish for osx-arm64 or osx-x64 and Cargo 1.89 with the locked dependencies. The engine and detector sources in this tree are identical to the B05R inputs before pin generation. Replacing a library requires rebuilding both helpers. No old release media tools are used.

Offline update regression on Linux or macOS with Swift 6.1 in Swift 5 language mode:

    swiftc -swift-version 5 -parse-as-library macOS/ReleaseCheck.swift tests/ReleaseCheckTest.swift -o /tmp/huaidj-update-check
    /tmp/huaidj-update-check
