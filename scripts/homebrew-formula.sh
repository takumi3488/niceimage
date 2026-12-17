#!/bin/sh
# Print the Homebrew formula for a release from its SHA256SUMS file.
# Usage: homebrew-formula.sh VERSION SHA256SUMS [BASE_URL]
set -eu

version=${1#v}
sums=$2
base=${3:-https://github.com/takumi3488/niceimage/releases/download/v$version}

sha() {
    awk -v f="nimg-$1.tar.gz" '$2 == f || $2 == "*" f { print $1; n++ } END { exit n != 1 }' "$sums" ||
        { echo "No checksum for nimg-$1.tar.gz" >&2; exit 1; }
}

block() {
    sum=$(sha "$2") || exit
    printf '    %s do\n      url "%s/nimg-%s.tar.gz"\n      sha256 "%s"\n    end' \
        "$1" "$base" "$2" "$sum"
}

# Build the blocks first: a failed substitution inside the heredoc would not stop set -e.
mac_arm=$(block on_arm darwin-arm64)
mac_intel=$(block on_intel darwin-x86_64)
linux_arm=$(block on_arm linux-arm64)
linux_intel=$(block on_intel linux-x86_64)

cat <<EOF
class Niceimage < Formula
  desc "Generate SVG and PNG images from prompts with an OpenAI-compatible model"
  homepage "https://github.com/takumi3488/niceimage"
  version "$version"
  license "Apache-2.0"

  on_macos do
$mac_arm
$mac_intel
  end

  on_linux do
$linux_arm
$linux_intel
  end

  def install
    bin.install "nimg"
  end

  test do
    assert_equal "nimg #{version}", shell_output("#{bin}/nimg --version").strip
    (testpath/"in.svg").write <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg" width="64" height="32" viewBox="0 0 64 32">
        <rect width="64" height="32" fill="#2563eb"/>
        <text x="8" y="22" font-family="Noto Sans JP" font-size="16" fill="#fff">nimg</text>
      </svg>
    SVG
    system bin/"nimg", "--from-svg", "in.svg", "-o", "out.png"
    assert_equal "\\x89PNG".b, (testpath/"out.png").binread(4)
  end
end
EOF
