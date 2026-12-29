set -eu
base=$PWD
export HOME=$PWD ZIG_GLOBAL_CACHE_DIR="$PWD/cache-zig"
zig=$PWD/zig/ziglang/zig
arch=$1
mkdir -p "mac-$arch"
cd "mac-$arch"
D=$PWD
cat >cc <<END
#!/bin/sh
exec "$zig" cc -target "$arch-macos.13.0" -Wno-error=implicit-function-declaration -s "\$@"
END
chmod +x cc
if [ ! -e lib/libmp3lame.a ]; then
tar xf ../source/lame.tar.gz
cd lame-3.100
CC="$D/cc" AR="$zig ar" RANLIB="$zig ranlib" CFLAGS="-Os" ./configure --host="$arch-apple-darwin" --build=x86_64-pc-linux-gnu --disable-shared --disable-frontend --disable-decoder --disable-gtktest --prefix="$D"
make -j2 install
cd ..
fi
if [ ! -e lib/libz.a ]; then
tar xf ../source/z.tar.gz
cd zlib-1.3.1
"$D/cc" -Os -c adler32.c compress.c crc32.c deflate.c infback.c inffast.c inflate.c inftrees.c trees.c uncompr.c zutil.c
"$zig" ar rcs "$D/lib/libz.a" *.o
cp zlib.h zconf.h "$D/include/"
cd ..
fi
