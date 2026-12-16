#!/bin/sh
# Build musl and OpenSSL from verified sources using the host Linux GCC.
set -eu
cd "$(dirname "$0")/.."
root=$PWD/build
jobs=${JOBS:-4}
case "$(uname -m)" in
    x86_64) ssl_target=linux-x86_64 ;;
    aarch64|arm64) ssl_target=linux-aarch64 ;;
    *) echo "Unsupported Linux architecture" >&2; exit 1 ;;
esac

mkdir -p "$root/downloads"
cd "$root/downloads"
fetch() {
    if [ ! -f "$1" ]; then
        curl -q -fsSL --proto '=https' --retry 3 "$2" -o "$1.part"
        mv "$1.part" "$1"
    fi
    printf '%s  %s\n' "$3" "$1" | sha256sum -c -
    tar -xzf "$1"
}

fetch musl-1.2.5.tar.gz \
    https://deb.debian.org/debian/pool/main/m/musl/musl_1.2.5.orig.tar.gz \
    a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4
(
    cd musl-1.2.5
    ./configure --prefix="$root/musl" --disable-shared
    make -s -j"$jobs"
    make -s install
)

fetch openssl-3.5.10.tar.gz \
    https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz \
    809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
cd openssl-3.5.10
CC="$root/musl/bin/musl-gcc" ./Configure "$ssl_target" -Os --openssldir=/etc/ssl \
    no-shared no-tests no-module no-dso no-engine no-async no-secure-memory no-comp no-zlib no-ktls
make -s -j"$jobs" build_libs
mkdir -p "$root/ssl"
cp libcrypto.a libssl.a "$root/ssl/"
