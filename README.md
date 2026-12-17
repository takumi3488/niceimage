# niceimage

`nimg` turns a prompt into an editable SVG or a PNG. A language model writes
the SVG directly. The CLI checks it and renders it locally with
[Pixie](https://github.com/treeform/pixie). The native Nim executable includes
the renderer and fonts. You can run it without Bun, Node.js or a Nim installation.

![nimg — Draw with words. Mount Fuji against an orange sunset reflected in the sea.](examples/poster.png)

[Prompt](examples/prompt.txt) · [Generated SVG](examples/poster.svg) · [PNG](examples/poster.png)

Qwen2.5-Coder-0.5B-Instruct generated this poster from a detailed layout prompt.
To reproduce it offline from a checkout, render the saved SVG. Add `--scale 2`
for a 1920 × 960 PNG.

```sh
nimg --from-svg examples/poster.svg -o poster.png
```

## Installation

Until the first native release is published, [build from source](#build-from-source).
After that, install or upgrade from [GitHub Releases](https://github.com/takumi3488/niceimage/releases)
with the same command.

```sh
curl -fsSL https://raw.githubusercontent.com/takumi3488/niceimage/main/install.sh | sh
```

The installer picks the archive for your machine, verifies its SHA-256 checksum
and runs `nimg --version` before replacing an existing installation. On macOS it
also checks the code signature. Add the installation directory to your `PATH`.

| Variable | Default | Purpose |
| --- | --- | --- |
| `NIMG_INSTALL_DIR` | `${XDG_BIN_HOME:-$HOME/.local/bin}` | Directory for the executable |
| `NIMG_VERSION` | Latest release | Pin a version such as `v0.2.0` |

```sh
curl -fsSL https://raw.githubusercontent.com/takumi3488/niceimage/main/install.sh |
  NIMG_VERSION=v0.2.0 NIMG_INSTALL_DIR="$HOME/bin" sh
```

### Homebrew

The formula installs the same release archives on macOS and Linux.

```sh
brew install smartcrabai/tap/niceimage
```

### Manual installation

Download the matching archive and `SHA256SUMS` from the same release.

| Platform | Archive |
| --- | --- |
| Linux x86_64 | `nimg-linux-x86_64.tar.gz` |
| Linux arm64 | `nimg-linux-arm64.tar.gz` |
| macOS Apple Silicon | `nimg-darwin-arm64.tar.gz` |
| macOS Intel | `nimg-darwin-x86_64.tar.gz` |

For example, on Linux x86_64, run the following in the download directory.
On macOS, set `archive=nimg-darwin-arm64.tar.gz` and use `shasum -a 256 -c -`
in place of `sha256sum -c -`.

```sh
archive=nimg-linux-x86_64.tar.gz
grep -F "  $archive" SHA256SUMS | sha256sum -c - &&
  tar -xzf "$archive" nimg
```

You can also verify the extracted binary's GitHub artifact attestation.

```sh
gh attestation verify nimg -R takumi3488/niceimage \
  --signer-workflow takumi3488/niceimage/.github/workflows/release.yml
```

Put the verified `nimg` executable in a directory on your `PATH`.

## Usage

Set `OPENAI_API_KEY` in your environment for the default model, `gpt-4.1-mini`.
Model requests may incur costs. Save an editable copy alongside a PNG, request
SVG alone, or use a reference image with a vision-capable model.

```sh
nimg -o poster.png --code poster.svg "A travel poster for Kyoto with the title Kyoto by Rail"
nimg -o logo.svg -W 512 -H 512 "A geometric fox logo on a cream background"
nimg -i ref.png -o cover.png --scale 2 "Use this palette for a book cover titled Waves"
```

In a terminal, type edits at `nimg>` to revise the same file. Enter `/q` to
finish. Use `--no-interactive --no-open` for scripts. You can also pipe a prompt
to stdin. The final path goes to stdout and progress goes to stderr.

### Local and OpenAI-compatible models

Choose a Chat Completions endpoint with `--base-url` or `OPENAI_BASE_URL` and a
model with `-m` or `NIMG_MODEL`. For example, with a local server already running,
try the poster prompt from this repository.

```sh
nimg --base-url http://127.0.0.1:19790/v1 -m qwen2.5-coder-0.5b \
  -W 960 -H 480 --code draft.svg -o draft.png < examples/prompt.txt
```

Remote endpoints require HTTPS. `NIMG_API_KEY` takes precedence over
`OPENAI_API_KEY`. A custom `--base-url` only uses `NIMG_API_KEY`. If you set
`OPENAI_BASE_URL` in the environment, the selected endpoint can receive
`OPENAI_API_KEY`.

The model receives your prompt, any `-i` attachments and the previous draft for
revisions. If the SVG fails validation or rendering, the model can receive the
draft and error for repair. The default is three attempts per turn. Use
`--max-renders 1` to disable retries.

### Rendering

- The default canvas is 1200 × 630. Set `-W` and `-H` for a different layout.
  `--scale` changes PNG resolution. Output is limited to 16,384 pixels per side
  and 32 megapixels.
- Attach up to eight PNG, JPEG, GIF or WebP files with `-i` (10 MiB combined).
  An image placed in the design becomes part of the saved SVG.
- `--from-svg file.svg` and `--from-svg -` work offline without a model or key.
  The renderer supports static shapes, paths, groups, gradients, clipping,
  embedded raster images and text. It rejects scripts and external resources.
  Text uses embedded Noto Sans JP Regular and Bold. Browser typography may vary.
- Run `nimg --help` for every option and `nimg --licenses` for bundled notices.

### Migrating from the Bun CLI

Replace the old `nimg` on your `PATH` and check `nimg --version`. The Nim CLI
uses Chat Completions directly and no longer reads Pi settings or loads
`.env` automatically. Export your credentials in the shell. The `--code` option
now saves SVG. TSX execution, Pi's `--allow-read` tool and automatic emoji
downloads have been removed.

## Build from source

Install Nim 2.4.4 or newer with Nimble, a C compiler, OpenSSL 3, Git and curl.
The first build fetches the locked Nim packages and verifies the fonts before
embedding them. The standard source build uses the system OpenSSL libraries.

```sh
nimble build -d:release -y
./nimg --from-svg examples/poster.svg -o poster.png
nimble test -y
sh tests/installer.sh
```

To build the release executable on a supported host, run
`sh scripts/build-release.sh`. Linux builds link musl and OpenSSL statically.
macOS builds use Homebrew's `openssl@3` static libraries and system frameworks.

## Support

If you find niceimage useful, consider [sponsoring takumi3488](https://github.com/sponsors/takumi3488)
to support its development and maintenance.
