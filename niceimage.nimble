version       = "0.2.0"
author        = "niceimage contributors"
description   = "Generate SVG and PNG images from prompts with an OpenAI-compatible model"
license       = "Apache-2.0"
srcDir        = "src"
bin           = @["nimg"]

requires "nim >= 2.4.4"
# This revision includes the WebP decoder used by reference images.
requires "pixie#335ef4dc62ec6610c9d4de2384a20864c86b427c"
requires "https://github.com/treeform/zippy#head"

before build:
  exec "sh scripts/fonts.sh"

before test:
  if not fileExists("nimg"):
    exec "nimble build -y"
