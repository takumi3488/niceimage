## Convert SVG coordinates and geometry into Pixie paths in local user space.
import std/[math, parseutils, strutils, xmltree]
import pixie

proc invalid(what: string) {.noreturn.} =
  raise newException(ValueError, "invalid or unsupported SVG " & what)

proc bounded(x: float): float32 =
  if not (abs(x) <= 1_000_000): invalid("coordinate")
  x.float32

proc number(s: string, pos: var int, first = false, flag = false): float32 =
  if not first and pos < s.len and s[pos] == ',':
    inc pos
    pos += s.skipWhitespace(pos)
  if pos == s.len: invalid("number")
  if flag: # Adjacent arc flags, e.g. 01, are two separate parameters.
    if s[pos] notin {'0', '1'}: invalid("arc flag")
    result = float32(ord(s[pos]) - ord('0'))
    inc pos
  else:
    # parseFloat also accepts "." and digit separators, which SVG disallows.
    var digit = pos
    if s[digit] in {'+', '-'}: inc digit
    if digit < s.len and s[digit] == '.': inc digit
    if digit == s.len or s[digit] notin Digits: invalid("number")
    var x: float
    let n = parseFloat(s, x, pos)
    if n == 0 or n > 32 or s.find('_', pos, pos + n - 1) >= 0: invalid("number")
    result = bounded(x)
    pos += n
  pos += s.skipWhitespace(pos)

proc length*(value: string, reference: float32 = 1, fallback: float32 = 0): float32 =
  let s = value.strip()
  if s.len == 0: return bounded(fallback)
  var pos = 0
  result = number(s, pos, first = true)
  case s[pos .. ^1]
  of "", "px": discard
  of "%": result = bounded(result.float * reference / 100)
  else: invalid("length unit")

proc transformMatrix*(s: string): Mat3 =
  result = mat3()
  if s.len > 2048: invalid("transform list")
  var pos = s.skipWhitespace()
  while pos < s.len:
    let start = pos
    pos += s.skipWhile(Letters, pos)
    let name = s[start ..< pos]
    pos += s.skipWhitespace(pos)
    if pos == s.len or s[pos] != '(': invalid("transform")
    inc pos
    pos += s.skipWhitespace(pos)
    var a: seq[float32]
    while pos < s.len and s[pos] != ')':
      if a.len == 6: invalid("transform arguments")
      a.add(number(s, pos, first = a.len == 0))
    if pos == s.len: invalid("transform")
    inc pos
    pos += s.skipWhitespace(pos)
    if pos < s.len and s[pos] == ',':
      inc pos
      pos += s.skipWhitespace(pos)
      if pos == s.len: invalid("transform list")

    var m = mat3()
    case name
    of "translate":
      if a.len notin 1..2: invalid(name)
      m = translate(vec2(a[0], if a.len == 2: a[1] else: 0))
    of "scale":
      if a.len notin 1..2: invalid(name)
      m = scale(vec2(a[0], a[^1]))
    of "rotate":
      if a.len notin [1, 3]: invalid(name)
      let center = if a.len == 3: vec2(a[1], a[2]) else: vec2(0)
      m = translate(center) * rotate(degToRad(a[0])) * translate(-center)
    of "matrix":
      if a.len != 6: invalid(name)
      for i, x in a: m[i div 2, i mod 2] = x
    of "skewX", "skewY":
      if a.len != 1: invalid(name)
      let k = tan(degToRad(a[0]))
      if name == "skewX": m[1, 0] = k
      else: m[0, 1] = k
    else: invalid("transform function")
    result = result * m
    for i in 0..2:
      for j in 0..1:
        if not (abs(result[i, j]) <= (if i == 2: 1_000_000 else: 256)):
          invalid("transform range")
    if abs(result[0, 0] * result[1, 1] - result[1, 0] * result[0, 1]) < 1e-8:
      invalid("singular transform")

proc pathData(s: string): Path =
  ## Resolve relative and shorthand commands here to bound accumulated coordinates
  ## and handle degenerate arcs before Pixie's arc calculations.
  var pos = s.skipWhitespace()
  if pos == s.len or s[pos] notin {'M', 'm'}: invalid("path start")
  result = newPath()
  var
    cmd, prev: char
    at, start, ctrl: Vec2
    count = 0
  while pos < s.len:
    inc count
    if count > 16_384: invalid("path size")
    var first = s[pos] in Letters
    if first:
      cmd = s[pos]
      inc pos
      pos += s.skipWhitespace(pos)
    let
      op = cmd.toUpperAscii
      origin = if cmd in LowercaseLetters: at else: vec2(0)
    proc read(flag = false): float32 =
      result = number(s, pos, first, flag)
      first = false
    proc point(): Vec2 =
      let x = bounded(origin.x + read())
      vec2(x, bounded(origin.y + read()))
    proc reflected(): Vec2 =
      vec2(bounded(2 * at.x - ctrl.x), bounded(2 * at.y - ctrl.y))

    case op
    of 'M':
      start = point()
      at = start
      result.moveTo(at)
      cmd = if cmd == 'm': 'l' else: 'L'
    of 'H', 'V', 'L':
      if op == 'H': at.x = bounded(origin.x + read())
      elif op == 'V': at.y = bounded(origin.y + read())
      else: at = point()
      result.lineTo(at)
    of 'C', 'S':
      let c1 = if op == 'C': point() elif prev in {'C', 'S'}: reflected() else: at
      ctrl = point()
      at = point()
      result.bezierCurveTo(c1, ctrl, at)
    of 'Q', 'T':
      ctrl = if op == 'Q': point() elif prev in {'Q', 'T'}: reflected() else: at
      at = point()
      result.quadraticCurveTo(ctrl, at)
    of 'A':
      let
        rx = read()
        ry = read()
        angle = read()
        large = read(true) == 1
        sweep = read(true) == 1
        target = point()
      if rx < 0 or ry < 0: invalid("arc radius")
      if (at - target).lengthSq >= 1e-12:
        if rx == 0 or ry == 0:
          result.lineTo(target)
        elif min(rx, ry) < 0.0001 or max(rx, ry) > 10000 * min(rx, ry):
          invalid("arc radius range")
        else:
          result.ellipticalArcTo(rx, ry, angle, large, sweep, target.x, target.y)
      at = target
    of 'Z':
      result.closePath()
      at = start
      cmd = '\0'
    else: invalid("path command")
    prev = op

proc shapePath*(node: XmlNode, viewport: Vec2): Path =
  template x(key: string): float32 = length(node.attr(key), viewport.x)
  template y(key: string): float32 = length(node.attr(key), viewport.y)
  result = newPath()
  case node.tag
  of "rect":
    let
      left = x("x")
      top = y("y")
      w = x("width")
      h = y("height")
      rx = min(w / 2, if node.attr("rx") == "": y("ry") else: x("rx"))
      ry = min(h / 2, if node.attr("ry") == "": x("rx") else: y("ry"))
    if rx < 0 or ry < 0: invalid("rect dimensions")
    if w == 0 or h == 0: return
    if min(rx, ry) < 0.0001:
      result.rect(left, top, w, h)
    else:
      # Construct circular corners in unit space, then stretch to both radii.
      result.roundedRect(0, 0, w / rx, h / ry, 1, 1, 1, 1)
      result.transform(translate(vec2(left, top)) * scale(vec2(rx, ry)))
  of "circle", "ellipse":
    let rx = if node.tag == "circle":
               length(node.attr("r"), sqrt((viewport.x^2 + viewport.y^2) / 2))
             else: x("rx")
    let ry = if node.tag == "circle": rx else: y("ry")
    if rx < 0 or ry < 0: invalid("radius")
    if rx > 0 and ry > 0: result.ellipse(x("cx"), y("cy"), rx, ry)
  of "line":
    result.moveTo(x("x1"), y("y1"))
    result.lineTo(x("x2"), y("y2"))
  of "polygon", "polyline":
    let points = node.attr("points")
    if not points.allCharsInSet(Digits + Whitespace + {',', '+', '-', '.', 'E', 'e'}):
      invalid("points")
    result = pathData("M" & points)
    if node.tag == "polygon": result.closePath()
  of "path": result = pathData(node.attr("d"))
  else: invalid("shape")
