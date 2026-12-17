# Changelog

## Unreleased

- Rewrote `nimg` in Nim. The model generates SVG directly and Pixie renders PNG locally with embedded Noto Sans JP fonts.
- Added SVG output, offline rendering with `--from-svg`, OpenAI-compatible endpoints and validation feedback for rejected drafts.
- Switched distribution to single-executable archives for Linux x86_64, Linux arm64, macOS arm64 and macOS x86_64 with checksums and GitHub artifact attestations.
- Added a Homebrew formula: `brew install smartcrabai/tap/niceimage`.
- **Breaking change** — `--code` saves SVG. The Bun and Pi integration, TSX execution, `--allow-read`, implicit `.env` loading and on-demand emoji downloads have been removed.
