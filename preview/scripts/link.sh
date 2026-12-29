#!/bin/bash
set -euo pipefail
export HOME=$PWD ZIG_GLOBAL_CACHE_DIR="$PWD/cache-zig"
root=$PWD
a=$1
p="$PWD/output/$a/HuaiDJ.app/Contents"
t=$p/Helpers/tools
l=$p/Frameworks
mkdir -p "$t" "$l"
if [[ $a == linux ]]; then
 cd "mac-linux/ffmpeg-9.0.3"
else
 cd "mac-$a/ffmpeg-9.0.3"
fi
grep -q '#include "libavfilter/framepool.c"' libswscale/framepool.c
cp libswscale/libswscale.a scale-nodup.a
if [[ $a == linux ]]; then ar d scale-nodup.a framepool.o; else "$root/zig/ziglang/zig" ar d scale-nodup.a framepool.o; fi
libs=(libavdevice/libavdevice.a libavfilter/libavfilter.a libavformat/libavformat.a libavcodec/libavcodec.a libswresample/libswresample.a scale-nodup.a libavutil/libavutil.a)
if [[ $a == linux ]]; then
 name=libHuaiAV-9.so
 gcc -shared -s -Wl,-Bsymbolic -Wl,-soname,"$name" -Wl,-z,defs -o "$l/$name" -Wl,--whole-archive "${libs[@]}" -Wl,--no-whole-archive -L"$root/pic/lib" -lmp3lame -lm -latomic -lz -pthread
 link=(gcc -s '-Wl,-rpath,$ORIGIN/../../Frameworks' -lm -pthread)
else
 name=libHuaiAV-9.dylib
 loads=()
 for lib in "${libs[@]}" ../lib/libmp3lame.a ../lib/libz.a; do loads+=("-Wl,-force_load,$lib"); done
 ../cc -Wl,-headerpad,0x400 -dynamiclib -Wl,-install_name,@rpath/$name -o "$l/$name" "${loads[@]}"
 link=(../cc -L../lib -Wl,-headerpad,0x400 -Wl,-rpath,@loader_path/../../Frameworks)
fi
common=(fftools/cmdutils.o fftools/opt_common.o fftools/textformat/*.o)
"${link[@]}" -o "$t/ffmpeg" "${common[@]}" fftools/ffmpeg*.o fftools/{sync_queue,thread_queue}.o fftools/graph/*.o fftools/resources/*.o "$l/$name" -lm -lz
"${link[@]}" -o "$t/ffprobe" "${common[@]}" fftools/ffprobe.o "$l/$name" -lm -lz
file "$t/"* "$l/$name"

if [[ $a == x86_64 ]]; then
 d="$root/output/$a/padded"
 mkdir -p "$d"
 ext=("${libs[@]}" -L../lib -lm -pthread -lz -lmp3lame -lz)
 ../cc -Wl,-headerpad,0x400 -o "$d/ffmpeg" "${common[@]}" fftools/ffmpeg*.o fftools/{sync_queue,thread_queue}.o fftools/graph/*.o fftools/resources/*.o "${ext[@]}"
 ../cc -Wl,-headerpad,0x400 -o "$d/ffprobe" "${common[@]}" fftools/ffprobe.o "${ext[@]}"
fi
