# Developing niceimage

Use Nim 2.4.4 and Nimble. Run commands from the repository root.

- `nimble build -d:release -y` builds `./nimg` and embeds the verified fonts.
- `nimble test -y` runs the CLI, SVG and renderer tests. Rebuild the CLI first after changing source.
- `sh tests/installer.sh` checks the installer without contacting GitHub.
- `./nimg --from-svg examples/poster.svg -o build/poster.png` checks rendering offline.

Keep the renderer and SVG allowlist in sync with the model instructions in
`src/niceimage/llm.nim`. Treat all SVG input as untrusted data. Use the local
mock server in the tests for model interactions.
