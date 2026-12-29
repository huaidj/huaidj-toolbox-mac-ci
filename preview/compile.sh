set -euo pipefail
a=$1
root=$PWD
export HOME=$PWD ZIG_GLOBAL_CACHE_DIR="$PWD/cache-zig"
zig=$PWD/zig/ziglang/zig
mkdir -p mac-$a
cd mac-$a
D=$PWD
tar xf ../source/ffmpeg-9.0.3.tar.xz
cd ffmpeg-9.0.3
if [[ $a == linux ]]; then
 D="$root/pic"
 args=()
else
 sed -i "/add_ldflags -Wl,-dynamic,-search_paths_first/d" configure
 args=(--enable-cross-compile --arch="$a" --target-os=darwin --disable-stripping --cc="$D/cc" --ar="$zig ar" --ranlib="$zig ranlib" --extra-ldflags="-L$D/lib -Wl,-headerpad,0x400")
fi
./configure "${args[@]}" --extra-cflags="-I$D/include" --extra-ldflags="-L$D/lib" $(cat "$root/options")
grep -E 'CONFIG_(GPL|NONFREE|VERSION3) 0' config.h
make -j2 V=1 ffmpeg ffprobe
