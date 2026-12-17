#!/bin/sh
# curl -fsSL https://raw.githubusercontent.com/takumi3488/niceimage/main/install.sh | sh
# NIMG_VERSION accepts a release version with or without v (default: latest).
# NIMG_INSTALL_DIR overrides XDG_BIN_HOME and the default $HOME/.local/bin.
set -eu

die() {
    printf 'nimg: %s\n' "$*" >&2
    exit 1
}

have() {
    command -v "$1" >/dev/null 2>&1
}

download() {
    if have curl; then
        curl -q -fsSL --proto '=https' -o "$2" "$1"
    elif have wget; then
        wget -qO "$2" "$1"
    else
        die "Install curl or wget to download nimg."
    fi || die "Could not download $1"
}

verify_checksum() {
    # Accept text and binary sha256sum entries. Duplicate matches fail closed.
    expected=$(awk -v name="$1" '
        NF == 2 && ($2 == name || $2 == "*" name) { print tolower($1) }
    ' "$tmp/SHA256SUMS")
    [ -n "$expected" ] || die "No checksum for $1 in SHA256SUMS."
    if have sha256sum; then
        digest=$(sha256sum < "$tmp/$1")
    elif have shasum; then
        digest=$(shasum -a 256 < "$tmp/$1")
    else
        die "Install sha256sum or shasum to verify the download."
    fi
    actual=${digest%% *}
    if [ "${#actual}" -ne 64 ] || [ "$actual" != "$expected" ]; then
        die "SHA-256 verification failed for $1."
    fi
}

main() {
    os=$(uname -s)
    arch=$(uname -m)
    case "$os/$arch" in
        Linux/x86_64|Linux/amd64) target=linux-x86_64 ;;
        Linux/aarch64|Linux/arm64) target=linux-arm64 ;;
        Darwin/arm64) target=darwin-arm64 ;;
        Darwin/x86_64) target=darwin-x86_64 ;;
        *) die "No prebuilt nimg binary for $os/$arch." ;;
    esac

    releases=https://github.com/takumi3488/niceimage/releases
    if [ -n "${NIMG_VERSION:-}" ]; then
        version=${NIMG_VERSION#v}
        case "$version" in
            ''|[!0-9]*|*[!0-9A-Za-z._+-]*) die "Invalid NIMG_VERSION." ;;
        esac
        base=$releases/download/v$version
    else
        base=$releases/latest/download
    fi

    dir=${NIMG_INSTALL_DIR:-${XDG_BIN_HOME:-$HOME/.local/bin}}
    case "$dir" in /*) ;; *) dir=$PWD/$dir ;; esac
    [ ! -d "$dir/nimg" ] || die "$dir/nimg is a directory."
    asset=nimg-$target.tar.gz
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/nimg.XXXXXXXX")
    staged=
    trap 'if [ -n "$staged" ]; then rm -f "$staged"; fi; rm -rf "$tmp"' 0
    trap 'exit 1' HUP INT TERM

    printf 'Downloading %s\n' "$base/$asset"
    download "$base/$asset" "$tmp/$asset"
    download "$base/SHA256SUMS" "$tmp/SHA256SUMS"
    verify_checksum "$asset"

    # Write only the binary's contents, on the same filesystem as the final path.
    mkdir -p "$dir" || die "Set NIMG_INSTALL_DIR to a writable directory."
    staged=$(mktemp "$dir/.nimg.XXXXXXXX") ||
        die "Set NIMG_INSTALL_DIR to a writable directory."
    tar -xOzf "$tmp/$asset" nimg > "$staged" || die "Could not extract nimg."
    [ -s "$staged" ] || die "The nimg binary is empty."
    chmod 755 "$staged"
    if [ "$os" = Darwin ]; then
        have codesign || die "codesign is required on macOS."
        codesign --verify --strict "$staged" || die "Invalid macOS code signature."
    fi
    "$staged" --version </dev/null || die "The downloaded binary failed to run."
    mv -f "$staged" "$dir/nimg"
    staged=
    printf 'Installed %s/nimg\n' "$dir"
    case ":${PATH}:" in
        *":$dir:"*) ;;
        *) printf 'Add %s to your PATH to run nimg.\n' "$dir" >&2 ;;
    esac
}

main
