set -euo pipefail
cd source
sha256sum -c SHA256SUMS
export GNUPGHOME=$(mktemp -d)
gpg --batch --import ffmpeg-devel.asc
gpg --batch --status-fd=1 --verify ffmpeg-9.0.3.tar.xz.asc ffmpeg-9.0.3.tar.xz | grep '^\[GNUPG:\] VALIDSIG FCF986EA15E6E293A5644F10B4322F04D67658D8 '
