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

## CI comparison path

`python3 bootstrap.py` is for a clean temporary Darwin checkout. It constructs static comparison CLIs using pinned FFmpeg 9.0.3, LAME and zlib source, generates the media integrity manifest and C#/Rust hashes for the static layout, and publishes the isolated .NET helper into stage/Helpers. Offline source input is supported via MEDIA_SOURCE_DIR pointing at the extracted source/ directory. Full ffmpeg on PATH is used only to generate test signals. CLI checks retain stage/HuaiDJ and stage/tools compatibility. Run `bash macOS/build.sh` for desktop comparison with RUNNER_TEMP set to a fresh, private directory. The existing dispatch workflow is not a release pipeline. Do not distribute CI comparison ZIPs or upload them as private preview assets.

### Release checks after build 23101

The app caches the last validated public list and check time locally for 24 hours. Manual checks revalidate early using the server ETag where available. A 304 requires a previous list and validator. Concurrent checks share one request. Offline and failed checks keep the last success time. A rate-limited 403 or 429 persists the retry deadline across restarts, including for manual checks. Use the later of Retry-After and an exhausted quota's X-RateLimit-Reset. Without a usable deadline, wait at least one minute and double on repeated limits up to 64 minutes. Other 403 responses indicate a failed check.

The offline Swift test above exercises the same coordinator with a temporary preferences suite, simulated responses and a controllable clock. No credentials, installations or public releases are needed. Header semantics follow [GitHub REST rate limits](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api).
