## SVG text is a sequence of positioned glyph outlines. Each absolute
## x/y position starts a new chunk for text-anchor, even inside a tspan.
import std/[strutils, xmltree]
from std/unicode import Rune, runes
import pixie
import ./geometry

const
  regular = staticRead("../../build/fonts/NotoSansJP-Regular.otf")
  bold = staticRead("../../build/fonts/NotoSansJP-Bold.otf")

# Pixie caches parsed glyph outlines on the typeface. Parse each weight only
# once, and only when drawing text (the CLI also supports SVG-only output).
var faces: array[bool, Typeface]

proc face(heavy: bool): Typeface =
  if faces[heavy].isNil:
    faces[heavy] = parseOtf(if heavy: bold else: regular)
  faces[heavy]

type TextStyle = object
  size, tracking, wordSpacing: float32
  heavy, italic, preserve: bool
  anchor, baseline: string

proc units(value: string, em, reference: float32): float32 =
  if value.endsWith("em"):
    result = length(value[0 ..< value.len - 2]) * em
    if abs(result) > 1_000_000: raise newException(ValueError, "SVG text offset too large")
  else:
    result = length(value, reference)

proc styled(node: XmlNode, parent: TextStyle): TextStyle =
  result = parent
  let size = node.attr("font-size")
  if size != "":
    result.size = units(size, parent.size, parent.size)
    if result.size < 0 or result.size > 16_384:
      raise newException(ValueError, "invalid SVG font-size")
  case node.attr("font-weight")
  of "", "inherit": discard
  of "bold", "bolder", "600", "700", "800", "900", "1000": result.heavy = true
  else: result.heavy = false
  if node.attr("font-style") != "":
    result.italic = node.attr("font-style") in ["italic", "oblique"]
  if node.attr("xml:space") != "":
    result.preserve = node.attr("xml:space") == "preserve"
  if node.attr("text-anchor") != "": result.anchor = node.attr("text-anchor")
  for key in ["dominant-baseline", "alignment-baseline"]:
    if node.attr(key) != "": result.baseline = node.attr(key)
  for key in ["letter-spacing", "word-spacing"]:
    let v = node.attr(key)
    if v != "":
      let spacing = if v == "normal": 0'f32 else: units(v, result.size, result.size)
      if key == "letter-spacing": result.tracking = spacing
      else: result.wordSpacing = spacing

proc baselineOffset(s: TextStyle, font: Typeface): float32 =
  # The default SVG y is the alphabetic baseline, not the top of a line box.
  case s.baseline
  of "middle", "central": font.capHeight * s.size / font.scale / 2
  of "hanging": 0.8'f32 * s.size
  of "text-before-edge", "text-top": 0.88'f32 * s.size
  of "text-after-edge", "text-bottom", "ideographic": -0.12'f32 * s.size
  else: 0'f32

proc textPath*(node: XmlNode, viewport: Vec2): Path =
  let outlines = newPath()
  var
    pen: Vec2
    chunk = newPath()
    origin, prevSize, spacing: float32
    anchor: string
    prev: Rune
    prevFont: Typeface
    pendingSpace: bool
    count: int

  proc flush() =
    if prevFont == nil: return
    var shift = origin - pen.x
    if anchor == "middle": shift *= 0.5
    elif anchor != "end": shift = 0
    chunk.transform(translate(vec2(shift, 0)))
    outlines.addPath(chunk)
    chunk = newPath()
    prevFont = nil
    pendingSpace = false

  proc glyph(rune: Rune, style: TextStyle) =
    inc count
    if count > 4096:
      raise newException(ValueError, "SVG text exceeds 4096 characters")
    let
      font = face(style.heavy)
      ratio = style.size / font.scale
      r = if font.hasGlyph(rune): rune else: Rune(0x25a1)
    if prevFont == nil:
      origin = pen.x
      anchor = style.anchor
    else:
      pen.x += spacing
      if font == prevFont and style.size == prevSize:
        pen.x += ratio * font.getKerningAdjustment(prev, r)
    if max(abs(pen.x), abs(pen.y)) > 1_000_000:
      raise newException(ValueError, "SVG text position out of range")
    if r.int == 32:
      pen.x += style.wordSpacing
    else:
      let path = font.getGlyphPath(r)
      var matrix = scale(vec2(ratio))
      if style.italic: matrix[1, 0] = -0.2 * ratio
      matrix.pos = pen + vec2(0, baselineOffset(style, font))
      path.transform(matrix)
      chunk.addPath(path)
    pen.x += ratio * font.getAdvance(r)
    prev = r
    prevFont = font
    prevSize = style.size
    spacing = style.tracking

  proc visit(n: XmlNode, parent: TextStyle) =
    let style = styled(n, parent)
    if n.attr("x") != "" or n.attr("y") != "":
      flush()
      if n.attr("x") != "": pen.x = units(n.attr("x"), style.size, viewport.x)
      if n.attr("y") != "": pen.y = units(n.attr("y"), style.size, viewport.y)
    pen.x += units(n.attr("dx"), style.size, viewport.x)
    pen.y += units(n.attr("dy"), style.size, viewport.y)
    for child in n:
      case child.kind
      of xnElement:
        if child.tag == "tspan": visit(child, style)
      of xnText, xnCData:
        if style.size == 0: continue
        for r in child.text.runes:
          if r.int in [9, 10, 13, 32] and not style.preserve:
            pendingSpace = prevFont != nil
          elif r.int notin [0x200d, 0xfe0e, 0xfe0f]:
            if pendingSpace:
              glyph(Rune(32), style)
              pendingSpace = false
            glyph(if r.int < 32: Rune(32) else: r, style)
      else: discard

  visit(node, TextStyle(size: 16))
  flush()
  result = outlines
