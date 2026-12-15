#!/bin/sh
# Only the build needs these files. Verify cached fonts as well as new downloads.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/fonts
cd build/fonts

fetch_font() {
    file=NotoSansJP-$1.otf
    if [ ! -f "$file" ]; then
        url=https://raw.githubusercontent.com/notofonts/noto-cjk/Sans2.004/Sans/SubsetOTF/JP
        curl -fsSL --retry 3 "$url/$file" -o "$file.part"
        mv "$file.part" "$file"
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        digest=$(sha256sum < "$file")
    else
        digest=$(shasum -a 256 < "$file")
    fi
    if [ "${digest%% *}" != "$2" ]; then
        echo "Invalid SHA-256 for build/fonts/$file. Delete the file and retry." >&2
        exit 1
    fi
}
fetch_font Regular dff723ba59d57d136764a04b9b2d03205544f7cd785a711442d6d2d085ac5073
fetch_font Bold 1b0edfb500b73a4fa8a4fcaae1bbbd403994e08e73e3e0da37e70d3853f42c5f
