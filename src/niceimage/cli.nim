import std/[base64, math, os, strutils, terminal, times, uri]
import llm, svg

const
  NimblePkgVersion {.strdefine.} = "dev"
  licenses = staticRead("../../LICENSE") & "\n" & staticRead("../../THIRD_PARTY.txt")
  defaultBase = "https://api.openai.com/v1"
  help = """Usage: nimg [options] <prompt>
       nimg --from-svg <file|-> [options]

Generate a static SVG with a text model and render PNG locally.
A prompt can also be piped to stdin. In a terminal, enter edits at nimg> or /q to exit.

  -i, --image <path>       Attach a PNG/JPEG/GIF/WebP (repeatable, 8 files / 10 MiB)
  -o, --output <path>      Output .svg or .png (default nimg-<timestamp>.png)
  -W, --width <px>         Canvas width (default 1200)
  -H, --height <px>        Canvas height (default 630)
      --scale <number>     PNG resolution multiplier (default 1)
      --code <path>        Also save the normalized SVG source
      --from-svg <path>    Render a local SVG or stdin (-), without any model call
  -m, --model <id>         Model ID (NIMG_MODEL, default gpt-4.1-mini)
      --base-url <url>     Chat Completions base including /v1 (OPENAI_BASE_URL)
      --max-renders <n>    Attempts per turn for invalid SVG (1..10, default 3)
      --no-interactive     Stop after the first turn
      --open / --no-open   Open viewer on first success (default on for desktop TTY)
      --version            Print version
      --licenses           Print license notices
  -h, --help               Show this help

Set OPENAI_API_KEY for the default https://api.openai.com/v1 endpoint.
A custom --base-url uses NIMG_API_KEY. HTTP is allowed only on loopback.
SVG support is limited to static graphics and presentation attributes."""

type Options* = object
  output*, code*, prompt*, source*: string
  width*, height*, pngWidth*, pngHeight*, attempts*: int
  drawSvg*, interactive*, viewer*, offline*: bool
  model*: Model
  images*: seq[string]

proc invalid(msg: string) {.noreturn.} =
  raise newException(ValueError, msg)

proc number(s, name: string, limit: int): int =
  if s.len notin 1..8 or not s.allCharsInSet(Digits):
    invalid("invalid " & name)
  result = parseInt(s)
  if result notin 1..limit:
    invalid(name & " must be between 1 and " & $limit)

proc readBounded(file: File, limit: int): string =
  var data = newString(65536)
  while true:
    let n = file.readBuffer(addr data[0], data.len)
    if n == 0: break
    if result.len + n > limit: invalid("input exceeds size limit")
    result.add data[0..<n]

proc readPath(path: string, limit: int): string =
  let f = open(path, fmRead)
  defer: f.close()
  readBounded(f, limit)

proc configure(model: var Model, custom: bool) =
  model.baseUrl = model.baseUrl.strip(leading = false, chars = {'/'})
  let url = parseUri(model.baseUrl)
  if url.hostname.len == 0 or url.scheme notin ["https", "http"] or
      $url != model.baseUrl or model.baseUrl.find({'\0'..' ', '\127', '@', '?', '#', '\\'}) >= 0:
    invalid("use an HTTP(S) API base URL without credentials, query or fragment")
  if url.port.len > 0: discard number(url.port, "port", 65535)
  if url.scheme == "http" and url.hostname.toLowerAscii notin ["localhost", "127.0.0.1", "::1"]:
    invalid("use HTTPS for remote models")
  # A command-line endpoint override must not redirect the ambient OpenAI key.
  model.apiKey = getEnv("NIMG_API_KEY")
  if model.apiKey.len == 0 and (not custom or model.baseUrl == defaultBase):
    model.apiKey = getEnv("OPENAI_API_KEY")
  if model.apiKey.find({'\0'..' ', '\127'}) >= 0: invalid("invalid API key")
  if model.baseUrl == defaultBase and model.apiKey.len == 0:
    invalid("set OPENAI_API_KEY, choose a local model or use --from-svg")
  if model.name.strip.len == 0: invalid("model name must not be empty")

proc parseOptions*(): Options =
  result.output = "nimg-" & now().format("yyyyMMdd'T'HHmmssfff") & ".png"
  result.attempts = 3
  result.model.name = getEnv("NIMG_MODEL", "gpt-4.1-mini")
  result.model.baseUrl = getEnv("OPENAI_BASE_URL", defaultBase)
  var
    args = commandLineParams()
    inputs, words: seq[string]
    noInteractive, custom, forceOpen, noOpen: bool
    scale = 1.0
    index = 0
  while index < args.len:
    let arg = args[index]
    inc index
    if arg == "--":
      words.add args[index..^1]
      break
    if not arg.startsWith("-") or arg == "-":
      words.add arg
      continue
    let pair = arg.split('=', maxsplit=1)
    let key = pair[0]
    if key in ["--help", "-h", "--version", "--licenses", "--no-interactive", "--open", "--no-open"] and pair.len == 2:
      invalid(key & " does not take a value")
    proc value(): string =
      if pair.len == 2: result = pair[1]
      elif index < args.len:
        result = args[index]
        inc index
      if result.len == 0: invalid("missing value for " & key)
    case key
    of "-h", "--help":
      echo help
      quit(0)
    of "--version":
      echo "nimg ", NimblePkgVersion
      quit(0)
    of "--licenses":
      stdout.write(licenses)
      quit(0)
    of "-W", "--width": result.width = number(value(), key, 16384)
    of "-H", "--height": result.height = number(value(), key, 16384)
    of "--max-renders": result.attempts = number(value(), key, 10)
    of "--scale":
      scale = parseFloat(value())
      if not (scale > 0 and scale <= 16384): invalid("invalid --scale")
    of "-i", "--image": inputs.add value()
    of "-m", "--model": result.model.name = value()
    of "--base-url":
      custom = true
      result.model.baseUrl = value()
    of "-o", "--output": result.output = value()
    of "--code": result.code = value()
    of "--from-svg":
      result.offline = true
      result.source = value()
    of "--no-interactive": noInteractive = true
    of "--no-open": noOpen = true
    of "--open": forceOpen = true
    else: invalid("unknown option " & key)
  result.drawSvg = result.output.toLowerAscii.endsWith(".svg")
  if result.code != "" and absolutePath(result.output) == absolutePath(result.code):
    invalid("--output and --code must be different files")
  var defaults = (width: 1200, height: 630)
  if result.offline:
    if words.len > 0: invalid("--from-svg cannot be combined with a prompt")
    const maxSvg = 16 * 1024 * 1024
    result.source = if result.source == "-": readBounded(stdin, maxSvg)
                    else: readPath(result.source, maxSvg)
    defaults = naturalSize(result.source)
  if result.width == 0: result.width = defaults.width
  if result.height == 0: result.height = defaults.height
  if result.drawSvg: scale = 1
  result.pngWidth = int(round(result.width.float * scale))
  result.pngHeight = int(round(result.height.float * scale))
  if result.width > 16384 or result.height > 16384 or
      result.pngWidth notin 1..16384 or result.pngHeight notin 1..16384 or
      result.pngWidth * result.pngHeight > 32_000_000:
    invalid("canvas out of bounds (max 16384 per side, 32 MP rendered)")
  if inputs.len > 8: invalid("at most 8 reference images")
  var remaining = 10 * 1024 * 1024
  for path in inputs:
    let data = readPath(path, remaining)
    remaining -= data.len
    result.images.add "data:" & imageMime(data) & ";base64," & encode(data)
  if not result.offline:
    result.prompt = words.join(" ").strip()
    if result.prompt == "" and not isatty(stdin):
      result.prompt = readBounded(stdin, 1024 * 1024).strip()
    if result.prompt == "": invalid("a prompt is required")
    result.model.configure(custom)
    result.interactive = isatty(stdin) and not noInteractive
  let desktop = defined(macosx) or existsEnv("DISPLAY") or existsEnv("WAYLAND_DISPLAY")
  result.viewer = not noOpen and (forceOpen or (result.interactive and desktop))
