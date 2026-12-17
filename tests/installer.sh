#!/bin/sh
# Exercise install.sh with real archives and no network access.
set -eu
installer=$(CDPATH="" cd "$(dirname "$0")/.." && pwd)/install.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/nimg-test.XXXXXXXX")
trap 'rm -rf "$work"' 0
trap 'exit 1' HUP INT TERM
cd "$work"
export HOME="$work/home" TMPDIR="$work/tmp" FIXTURE="$work"
export OS=Linux ARCH=x86_64
unset NIMG_VERSION NIMG_INSTALL_DIR XDG_BIN_HOME
mkdir bin "$TMPDIR"

# An isolated PATH ensures a missing mock cannot invoke a real downloader.
for tool in sh awk chmod cp gzip mkdir mktemp mv rm tar; do
    ln -s "$(command -v "$tool")" "bin/$tool"
done
cat > bin/uname <<'EOF'
#!/bin/sh
case "$1" in -s) echo "$OS" ;; -m) echo "$ARCH" ;; *) exit 1 ;; esac
EOF
cat > bin/curl <<'EOF'
#!/bin/sh
set -eu
case "${0##*/}" in
    curl) while [ "$1" != -o ]; do shift; done ;;
    wget) [ "$1" = -qO ] ;;
esac
echo "$3" >> "$FIXTURE/urls"
cp "$FIXTURE/${3##*/}" "$2"
EOF
cat > bin/codesign <<'EOF'
#!/bin/sh
[ "$1" = --verify ] && [ "$2" = --strict ] && [ -s "$3" ] || exit 1
echo verified > "$FIXTURE/signature"
[ "${BAD_SIGNATURE:-0}" = 0 ]
EOF
chmod +x bin/uname bin/curl bin/codesign

cat > nimg <<'EOF'
#!/bin/sh
[ "$1" = --version ] && echo 'nimg 1.2.3'
EOF
tar -czf nimg-linux-x86_64.tar.gz nimg
cp nimg-linux-x86_64.tar.gz nimg-linux-arm64.tar.gz
cp nimg-linux-x86_64.tar.gz nimg-darwin-arm64.tar.gz
cp nimg-linux-x86_64.tar.gz nimg-darwin-x86_64.tar.gz
if command -v sha256sum >/dev/null; then
    sha256sum nimg-*.tar.gz > good
    ln -s "$(command -v sha256sum)" bin/sha256sum
else
    shasum -a 256 nimg-*.tar.gz > good
fi
if command -v shasum >/dev/null; then
    ln -s "$(command -v shasum)" bin/shasum
fi
cp good SHA256SUMS

run_install() {
    : > urls
    PATH="$work/bin" sh "$installer" > log 2>&1
}

check_install() {
    run_install || { cat log >&2; exit 1; }
    [ -x "$dir/nimg" ]
    cmp nimg "$dir/nimg"
    base=https://github.com/takumi3488/niceimage/releases/$1
    printf '%s\n' "$base/nimg-$2.tar.gz" "$base/SHA256SUMS" > expected
    diff expected urls
}

reject() {
    echo previous > "$dir/nimg"
    if run_install || ! grep -Fq "$1" log; then
        printf 'Expected failure containing %s\n' "$1" >&2
        cat log >&2
        exit 1
    fi
    [ "$(cat "$dir/nimg")" = previous ]
    for file in "$dir"/.nimg.* "$TMPDIR"/nimg.*; do
        [ ! -e "$file" ]
    done
}

dir=$HOME/.local/bin
mkdir -p "$dir"
echo original > "$dir/nimg"
ln "$dir/nimg" original
check_install latest/download linux-x86_64
[ "$(cat original)" = original ]  # The old inode survived the update.
[ ! -e signature ]

mv bin/curl bin/wget
if [ -x bin/shasum ]; then rm -f bin/sha256sum; fi
dir="$work/custom path"
export XDG_BIN_HOME="$dir" ARCH=aarch64 NIMG_VERSION=1.2.3
check_install download/v1.2.3 linux-arm64

dir="$work/override"
export NIMG_INSTALL_DIR="$dir" OS=Darwin ARCH=arm64 NIMG_VERSION=v1.2.3
check_install download/v1.2.3 darwin-arm64
[ -s signature ]
export BAD_SIGNATURE=1
reject "Invalid macOS code signature"
rm bin/codesign
reject "codesign is required"
ARCH=i386
reject "No prebuilt"
[ ! -s urls ]

OS=Linux ARCH=x86_64
NIMG_VERSION=1/../../other
reject "Invalid NIMG_VERSION"
[ ! -s urls ]
unset NIMG_VERSION
rm SHA256SUMS
reject "Could not download"
grep arm64 good > SHA256SUMS
reject "No checksum"
cat good good > SHA256SUMS
reject "SHA-256 verification failed"
cp good SHA256SUMS
echo corrupt >> nimg-linux-x86_64.tar.gz
reject "SHA-256 verification failed"
rm -f bin/sha256sum bin/shasum
reject "Install sha256sum or shasum"
echo "Installer tests passed."
