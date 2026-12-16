## Normalize model output into a self-contained, static SVG. Only re-serialized
## markup reaches either the renderer or an SVG file opened by a browser.
import std/[base64, parsexml, streams, strutils, tables, xmltree]
from std/unicode import validateUtf8

const
  svgNs = "http://www.w3.org/2000/svg"
  xlinkNs = "http://www.w3.org/1999/xlink"
  maxRasterBytes = 10 * 1024 * 1024
  maxSvgBytes = 16 * 1024 * 1024  # includes base64 reference images
  elements = ["g", "defs", "title", "desc", "path", "rect", "circle", "ellipse",
    "line", "polyline", "polygon", "text", "tspan", "linearGradient",
    "radialGradient", "stop", "clipPath", "image"]
  attributes = [
    "id", "role", "aria-label", "aria-hidden", "version", "xml:space", "lang",
    "x", "y", "width", "height", "rx", "ry", "cx", "cy", "r", "x1", "y1",
    "x2", "y2", "d", "points", "pathLength", "preserveAspectRatio", "transform",
    "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-linecap",
    "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset",
    "stroke-opacity", "opacity", "color", "paint-order", "vector-effect",
    "shape-rendering", "text-rendering", "image-rendering", "visibility", "display",
    "font-family", "font-size", "font-weight", "font-style", "font-stretch",
    "letter-spacing", "word-spacing", "line-height", "text-anchor", "dominant-baseline",
    "alignment-baseline", "baseline-shift", "text-decoration", "writing-mode",
    "dx", "dy", "rotate", "textLength", "lengthAdjust", "direction",
    "gradientUnits", "gradientTransform", "spreadMethod", "fx", "fy", "fr",
    "stop-color", "stop-opacity", "offset", "clip-path", "clipPathUnits", "clip-rule"]

proc invalid(message: string) {.noreturn.} =
  raise newException(ValueError, message)

proc imageMime*(data: string): string =
  ## Check the image header before a reference reaches a model or the rasterizer.
  if data.len > maxRasterBytes:
    invalid("reference image exceeds 10 MiB")
  template byte(i: int): int = ord(data[i])
  template be16(i: int): int = byte(i) * 256 + byte(i+1)
  template le16(i: int): int = byte(i) + byte(i+1) * 256
  template le24(i: int): int = le16(i) + byte(i+2) * 65536
  var w, h: int
  if data.len >= 24 and data.startsWith("\x89PNG\r\n\x1a\n\0\0\0\rIHDR"):
    result = "image/png"
    w = be16(16) * 65536 + be16(18)
    h = be16(20) * 65536 + be16(22)
  elif data.len >= 10 and (data.startsWith("GIF87a") or data.startsWith("GIF89a")):
    result = "image/gif"
    w = le16(6)
    h = le16(8)
  elif data.len >= 25 and data.startsWith("RIFF") and data[8..11] == "WEBP":
    result = "image/webp"
    case data[12..15]
    of "VP8X":
      if data.len < 30: invalid("truncated WebP header")
      w = 1 + le24(24)
      h = 1 + le24(27)
    of "VP8L":
      if byte(20) != 0x2f: invalid("invalid WebP header")
      w = 1 + (le16(21) and 0x3fff)
      h = 1 + ((le24(22) shr 6) and 0x3fff)
    of "VP8 ":
      if data.len < 30 or data[23..25] != "\x9d\x01\x2a": invalid("invalid WebP header")
      w = le16(26) and 0x3fff
      h = le16(28) and 0x3fff
    else: discard
  elif data.startsWith("\xff\xd8\xff"):
    result = "image/jpeg"
    # Walk marker segments to the Start of Frame, past e.g. EXIF or ICC data.
    var i = 2
    while i + 9 < data.len and byte(i) == 0xff:
      let marker = byte(i+1)
      if marker == 0xff:
        inc i
        continue
      let size = be16(i+2)
      if size < 2 or i + 2 + size > data.len: break
      if marker in {0xc0..0xc3, 0xc5..0xc7, 0xc9..0xcb, 0xcd..0xcf}:
        h = be16(i+5)
        w = be16(i+7)
        break
      i += 2 + size
  else:
    invalid("expected a PNG, JPEG, GIF or WebP image")
  if w <= 0 or h <= 0 or w > 16384 or h > 16384 or w * h > 40_000_000:
    invalid("invalid image dimensions or image exceeds 16384 per side / 40 MP")

proc imageUrl(value: string, images: seq[string], usedBytes: var int): string =
  result = value
  if value.startsWith("ref:"):
    let index = value[4..^1]
    if index.len notin 1..3 or not index.allCharsInSet(Digits) or parseInt(index) >= images.len:
      invalid("image href must name a supplied reference, e.g. ref:0")
    result = images[parseInt(index)]
  let comma = result.find(',')
  if comma notin 1..32 or result[0..<comma] notin [
      "data:image/png;base64", "data:image/jpeg;base64",
      "data:image/webp;base64", "data:image/gif;base64"]:
    invalid("only local image references (ref:0, ref:1, ...) or embedded raster data are allowed")
  let payload = result[comma+1..^1]
  let data = decode(payload)
  usedBytes += data.len
  if usedBytes > maxRasterBytes: invalid("embedded images exceed 10 MiB")
  if encode(data) != payload or result[0..<comma] != "data:" & imageMime(data) & ";base64":
    invalid("invalid embedded image or mismatched MIME type")

proc source(s: string): string =
  if s.len > maxSvgBytes: invalid("SVG exceeds 16 MiB")
  if '\0' in s or validateUtf8(s) != -1: invalid("expected UTF-8 SVG")
  result = s.strip()
  # Accept a Markdown fence, optionally introduced by a line of prose.
  let start = result.find("```")
  if start >= 0 and '<' notin result[0..<start]:
    let first = result.find('\n', start + 3)
    let last = result.rfind("```")
    if first < 0 or last <= first or '<' in result[last+3..^1]:
      invalid("expected one complete fenced SVG")
    result = result[first+1..<last].strip()

type Attrs = OrderedTable[string, string]

proc readAttrs(p: var XmlParser): Attrs =
  if p.kind == xmlElementOpen:
    p.next()
    while p.kind == xmlAttribute:
      if result.len >= 64 or p.attrKey.len > 48: invalid("too many or oversized SVG attributes")
      if p.attrKey in result: invalid("duplicate SVG attribute: " & p.attrKey)
      result[p.attrKey] = p.attrValue
      p.next()
    if p.kind != xmlElementClose: invalid("malformed SVG attributes at line " & $p.getLine)

proc viewBoxSize(value: string): tuple[w, h: float] =
  if value.len > 256: invalid("oversized viewBox")
  let values = value.replace(',', ' ').splitWhitespace()
  if values.len != 4: invalid("viewBox requires four numbers")
  for i, item in values:
    if item.len > 32 or not item.allCharsInSet(Digits + {'e', 'E', '+', '-', '.'}):
      invalid("invalid viewBox number")
    let n = parseFloat(item)
    if abs(n) > 1e7 or (i >= 2 and n <= 0): invalid("invalid viewBox dimensions")
    if i == 2: result.w = n
    if i == 3: result.h = n

proc pixelSize(attrs: Attrs): tuple[w, h: float] =
  proc pixels(key: string): float =
    var v = attrs.getOrDefault(key).strip()
    v.removeSuffix("px")
    if v.len in 1..32 and v.allCharsInSet(Digits + {'.'}):
      result = parseFloat(v)
      if result > 1e7: invalid("SVG dimensions are too large")
  result = (pixels("width"), pixels("height"))

proc naturalSize*(response: string): tuple[width, height: int] =
  ## Prefer explicit pixel dimensions, then the drawing's native viewBox.
  var p: XmlParser
  p.open(newStringStream(source(response)), "SVG")
  defer: p.close()
  p.next()
  if p.kind notin {xmlElementOpen, xmlElementStart} or p.elementName != "svg":
    invalid("expected an <svg> root")
  let attrs = p.readAttrs()
  var (w, h) = pixelSize(attrs)
  if w <= 0 or h <= 0:
    if "viewBox" notin attrs: return (1200, 630)
    (w, h) = viewBoxSize(attrs["viewBox"])
  return (max(1, int(w + 0.5)), max(1, int(h + 0.5)))

proc checkAttr(name, value: string) =
  if name notin attributes:
    invalid("unsupported SVG attribute: " & name)
  # Presentation attributes are parsed as CSS. Permit only direct fragment
  # paint/clip references, with no escapes, comments or extra URL tokens.
  if value.startsWith("url(#") and value.endsWith(")") and
      name in ["fill", "stroke", "clip-path"] and value.len > 6 and
      value[5..^2].allCharsInSet(IdentChars + {'-', '.'}):
    return
  if '\\' in value or '/' in value or ':' in value or ';' in value or
      "url(" in value.toLowerAscii.replace(" ", ""):
    invalid("unsupported SVG value for " & name & " (use only local url(#id) references)")

proc expandStyle(attrs: var Attrs) =
  # Some models emit inline paint declarations even when asked for attributes.
  # Convert a short whitelist, then validate every resulting value as usual.
  if "style" notin attrs: return
  let style = attrs["style"]
  if style.len > 2048: invalid("oversized style attribute")
  attrs.del("style")
  for entry in style.split(';'):
    if entry.isEmptyOrWhitespace: continue
    let parts = entry.split(':', maxsplit = 1)
    let name = parts[0].strip.toLowerAscii
    if parts.len != 2 or name notin ["fill", "fill-opacity", "fill-rule",
        "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin",
        "stroke-dasharray", "stroke-dashoffset", "stroke-opacity", "opacity",
        "stop-color", "stop-opacity", "color", "font-family", "font-size",
        "font-weight", "font-style", "text-anchor", "letter-spacing"]:
      invalid("unsupported inline style: use simple SVG presentation attributes")
    attrs[name] = parts[1].strip

proc checkParent(parent, child: string) =
  # Renderers silently drop e.g. text inside a rectangle. Treat that as a
  # failed draft so a model can correct the layering before saving.
  if child in ["title", "desc"] and parent notin ["title", "desc"]: return
  let ok = case parent
    of "svg", "g", "defs", "clipPath": child notin ["stop", "tspan"]
    of "text", "tspan": child == "tspan"
    of "linearGradient", "radialGradient": child == "stop"
    else: false
  if not ok:
    invalid("<" & child & "> is not allowed inside <" & parent &
        ">. Close the shape first and put layers side by side inside <svg>.")

proc normalizeSvg*(response: string, width, height: int, images: seq[string] = @[]): string =
  if width <= 0 or height <= 0: invalid("invalid SVG canvas size")
  var p: XmlParser
  p.open(newStringStream(source(response)), "SVG", {reportWhitespace, reportComments})
  defer: p.close()
  var stack: seq[string]
  var nodes, imageCount, usedBytes: int
  var drawn = false
  var hasText = false
  while true:
    p.next()
    case p.kind
    of xmlElementStart, xmlElementOpen:
      let tag = p.elementName
      inc nodes
      if nodes > 10000 or stack.len >= 64: invalid("SVG exceeds 10000 elements or 64 levels")
      var attrs = p.readAttrs()
      expandStyle(attrs)
      if stack.len == 0:
        if nodes != 1 or tag != "svg": invalid("expected one <svg> root")
        if attrs.getOrDefault("xmlns", svgNs) != svgNs or
            attrs.getOrDefault("xmlns:xlink", xlinkNs) != xlinkNs:
          invalid("invalid SVG namespace")
        attrs.del("xmlns:xlink")
        attrs["xmlns"] = svgNs
        if "viewBox" in attrs:
          discard viewBoxSize(attrs["viewBox"])
        else:
          let (w, h) = pixelSize(attrs)
          attrs["viewBox"] = if w > 0 and h > 0: "0 0 " & $w & " " & $h
                             else: "0 0 " & $width & " " & $height
        attrs["width"] = $width
        attrs["height"] = $height
      elif tag notin elements:
        invalid("unsupported SVG element: " & (if tag.len <= 48: tag else: "(name too long)"))
      elif tag in ["path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "image"] and
          "defs" notin stack and "clipPath" notin stack:
        drawn = true
      if stack.len > 0: checkParent(stack[^1], tag)
      if tag == "text": hasText = false
      if "clip-path" in attrs and (tag == "clipPath" or "clipPath" in stack):
        invalid("clip paths cannot reference other clip paths")
      if tag == "image":
        inc imageCount
        if imageCount > 8: invalid("SVG exceeds 8 embedded images")
        if "xlink:href" in attrs:
          if "href" in attrs: invalid("duplicate image href")
          attrs["href"] = attrs["xlink:href"]
          attrs.del("xlink:href")
        attrs["href"] = imageUrl(attrs.getOrDefault("href"), images, usedBytes)
      result.add("<" & tag)
      for key, val in attrs:
        if not (tag == "svg" and key in ["xmlns", "viewBox"] or tag == "image" and key == "href"):
          checkAttr(key, val)
        result.add(" " & key & "=\"")
        result.addEscaped(val)
        result.add('"')
      result.add('>')
      stack.add(tag)
    of xmlElementEnd:
      if stack.len == 0 or stack.pop() != p.elementName:
        invalid("mismatched SVG closing tag at line " & $p.getLine)
      if p.elementName == "text" and not hasText:
        invalid("empty text element: put visible text directly inside <text>, not <title>")
      result.add("</" & p.elementName & ">")
    of xmlCharData, xmlCData, xmlWhitespace:
      if stack.len > 0 and stack[^1] in ["text", "tspan", "title", "desc"]:
        if stack[^1] in ["text", "tspan"] and not p.charData.isEmptyOrWhitespace:
          hasText = true
        result.addEscaped(p.charData)
      elif p.kind != xmlWhitespace:
        invalid("SVG text must be inside a text or tspan element")
    of xmlComment: discard
    of xmlError: invalid(p.errorMsg)
    of xmlEof: break
    else:
      invalid("unsupported XML declaration, entity or markup in SVG")
    if result.len > maxSvgBytes: invalid("normalized SVG exceeds 16 MiB")
  if stack.len > 0: invalid("incomplete SVG: expected </" & stack[^1] & ">")
  if not drawn: invalid("expected an SVG containing at least one drawing element")
  if result.find({'\0'..'\x08','\x0b','\x0c','\x0e'..'\x1f'}) >= 0:
    invalid("invalid control character in SVG")
