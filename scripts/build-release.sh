#!/bin/sh
# Build ./nimg for the current host. An optional target guards against a
# runner architecture change producing a mislabelled release archive.
set -eu
cd "$(dirname "$0")/.."

host=$(uname -s)-$(uname -m)
case "$host" in
    Linux-x86_64) target=linux-x86_64 ;;
    Linux-aarch64|Linux-arm64) target=linux-arm64 ;;
    Darwin-arm64) target=darwin-arm64 ;;
    Darwin-x86_64) target=darwin-x86_64 ;;
    *) echo "Unsupported release host: $host" >&2; exit 1 ;;
esac
if [ "${1:-$target}" != "$target" ]; then
    echo "Cannot build $1 on $host" >&2
    exit 1
fi

set -- -d:useOpenssl3 --dynlibOverride:ssl --dynlibOverride:crypto \
    --nimcache:"build/nimcache-$target"
case "$target" in
    linux-*)
        if [ ! -x build/musl/bin/musl-gcc ] ||
           [ ! -f build/ssl/libssl.a ] || [ ! -f build/ssl/libcrypto.a ]; then
            sh scripts/build-static-deps.sh
        fi
        cc=build/musl/bin/musl-gcc
        set -- "$@" --cc:gcc --gcc.exe:"$cc" --gcc.linkerexe:"$cc" \
            --passL:-static --passL:-s --passL:build/ssl/libssl.a \
            --passL:build/ssl/libcrypto.a --passL:-lpthread --passL:-ldl --passL:-lm
        ;;
    darwin-*)
        ssl=$(brew --prefix openssl@3)/lib
        set -- "$@" --passL:"$ssl/libssl.a" --passL:"$ssl/libcrypto.a" \
            --passL:-Wl,-framework,Security,-framework,CoreFoundation --passL:-lz
        ;;
esac
nimble build -d:release -y "$@"

case "$target" in
    linux-*)
        headers=$(readelf -l -d ./nimg)
        if printf '%s\n' "$headers" | grep -Eq 'INTERP|NEEDED'; then
            echo "Expected a static Linux binary" >&2
            exit 1
        fi
        ;;
    darwin-*)
        libs=$(otool -L ./nimg)
        printf '%s\n' "$libs" | awk '
            NR > 1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {
                print "Unexpected macOS dependency: " $1
                exit 1
            }
        '
        codesign --force --sign - ./nimg
        codesign --verify --strict ./nimg
        ;;
esac
./nimg --version
