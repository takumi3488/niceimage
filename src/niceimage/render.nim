## Render the static SVG subset accepted by svg.nim. Pixie's built-in SVG
## reader skips text, clipping and images, so draw paths directly instead.
import std/[base64, math, parsexml, strtabs, strutils, tables, xmlparser, xmltree]
import pixie
import ./[geometry, lettering]

type Scene = object
  viewport: Vec2
  definitions: Table[string, XmlNode]

proc invalid(reason: string) {.noreturn.} =
  raise newException(ValueError, reason)

proc collect(scene: var Scene, node: XmlNode) =
  if node.kind != xnElement: return
  let id = node.attr("id")
  if id.len > 0:
    if id in scene.definitions: invalid("duplicate SVG id")
    scene.definitions[id] = node
  for child in node: scene.collect(child)

proc lookup(scene: Scene, value: string): XmlNode =
  if value.startsWith("url(#") and value.endsWith(")") and value.len > 6:
    result = scene.definitions.getOrDefault(value[5..^2])
  if result == nil: invalid("expected a reference to a defined SVG id")

proc alpha(s: string): float32 = clamp(length(s, 1, 1), 0'f32, 1'f32)

proc pigment(s: string): Color =
  case s.strip.toLowerAscii
  of "", "black": color(0, 0, 0, 1)
  of "transparent": color(0, 0, 0, 0)
  else:
    if s.len == 9 and s[0] == '#': parseHexAlpha(s[1..^1])
    else: parseHtmlColor(s)

proc gradient(node: XmlNode, viewport: Vec2, bounds: Rect, matrix: Mat3): Paint =
  var size = viewport
  var m = matrix
  if node.attr("gradientUnits") != "userSpaceOnUse":
    size = vec2(1)
    m = m * translate(vec2(bounds.x, bounds.y)) * scale(vec2(bounds.w, bounds.h))
  m = m * transformMatrix(node.attr("gradientTransform"))
  case node.tag
  of "linearGradient":
    result = newPaint(LinearGradientPaint)
    let a = vec2(length(node.attr("x1"), size.x), length(node.attr("y1"), size.y))
    let b = vec2(length(node.attr("x2"), size.x, size.x), length(node.attr("y2"), size.y))
    result.gradientHandlePositions = @[m * a, m * b]
  of "radialGradient":
    result = newPaint(RadialGradientPaint)
    let center = vec2(length(node.attr("cx"), size.x, size.x/2),
                      length(node.attr("cy"), size.y, size.y/2))
    let span = sqrt(size.lengthSq / 2)
    let r = length(node.attr("r"), span, span/2)
    if r <= 0: invalid("gradient radius must be positive")
    result.gradientHandlePositions = @[m * center, m * (center+vec2(r, 0)), m * (center+vec2(0, r))]
  else: invalid("expected a gradient")
  for child in node:
    if child.kind != xnElement or child.tag != "stop": continue
    if result.gradientStops.len >= 64: invalid("too many gradient stops")
    var col = pigment(child.attr("stop-color"))
    col.a *= alpha(child.attr("stop-opacity"))
    let offset = alpha(child.attr("offset"))
    if result.gradientStops.len > 0 and offset < result.gradientStops[^1].position:
      invalid("gradient offsets must be in ascending order")
    result.gradientStops.add colorStop(col, offset)
  if result.gradientStops.len == 0: invalid("missing gradient stops")
  for p in result.gradientHandlePositions[1..^1]:
    if (p - result.gradientHandlePositions[0]).lengthSq < 1e-8:
      invalid("empty gradient extent")

proc brush(scene: Scene, node: XmlNode, path: Path, m: Mat3, key: string): Paint =
  var value = node.attr(key).strip()
  if value == "none" or (value == "" and key == "stroke"): return nil
  if value == "currentColor": value = node.attr("color")
  if value.startsWith("url("):
    result = gradient(scene.lookup(value), scene.viewport, path.computeBounds(), m)
  else:
    result = newPaint(SolidPaint)
    result.color = pigment(value)
  result.opacity = alpha(node.attr(key & "-opacity"))

proc drawShape(scene: Scene, node: XmlNode, image: Image, m: Mat3) =
  let path = if node.tag == "text": textPath(node, scene.viewport)
             else: shapePath(node, scene.viewport)
  let fill = scene.brush(node, path, m, "fill")
  if fill != nil and node.tag != "line":
    image.fillPath(path, fill, m, if node.attr("fill-rule") == "evenodd": EvenOdd else: NonZero)
  let stroke = scene.brush(node, path, m, "stroke")
  if stroke == nil: return
  let width = length(node.attr("stroke-width"), 1, 1)
  if width <= 0: return
  let cap = case node.attr("stroke-linecap")
    of "round": RoundCap
    of "square": SquareCap
    else: ButtCap
  let join = case node.attr("stroke-linejoin")
    of "round": RoundJoin
    of "bevel": BevelJoin
    else: MiterJoin
  var dashes: seq[float32]
  let dash = node.attr("stroke-dasharray")
  if dash notin ["", "none"]:
    for value in dash.replace(',', ' ').splitWhitespace:
      let n = length(value)
      if n < 0.25 or dashes.len >= 64: invalid("invalid stroke dash array")
      dashes.add n
  image.strokePath(path, stroke, m, width, cap, join,
                   length(node.attr("stroke-miterlimit"), 1, 4), dashes)

proc fit(src, dest: Vec2, policy: string): Mat3 =
  # Align a viewBox (or embedded image) inside its target rectangle.
  var ratio = dest / src
  if policy == "none": return scale(ratio)
  let k = if policy.endsWith("slice"): max(ratio.x, ratio.y) else: min(ratio.x, ratio.y)
  let gap = dest - src * k
  let x = if "xMin" in policy: 0'f32 elif "xMax" in policy: gap.x else: gap.x/2
  let y = if "YMin" in policy: 0'f32 elif "YMax" in policy: gap.y else: gap.y/2
  translate(vec2(x, y)) * scale(vec2(k))

proc drawImage(node: XmlNode, image: Image, viewport: Vec2, m: Mat3) =
  # normalizeSvg already checked the data URL's MIME, size and dimensions.
  let href = node.attr("href")
  let src = decodeImage(decode(href[href.find(',')+1..^1]))
  let source = vec2(src.width.float32, src.height.float32)
  let offset = vec2(length(node.attr("x"), viewport.x), length(node.attr("y"), viewport.y))
  let size = vec2(length(node.attr("width"), viewport.x, source.x),
                  length(node.attr("height"), viewport.y, source.y))
  if min(size.x, size.y) <= 0: invalid("invalid image size")
  let placement = m * translate(offset)
  let paint = newPaint(ImagePaint)
  paint.image = src
  paint.imageMat = placement * fit(source, size, node.attr("preserveAspectRatio"))
  # Pixie builds a magnified copy before sampling. Bound that intermediate too.
  let area = abs(paint.imageMat.determinant) * source.x * source.y
  if not (area > 0 and area <= 64_000_000): invalid("image transform out of range")
  let box = newPath()
  box.rect(0, 0, size.x, size.y)
  image.fillPath(box, paint, placement)

proc inheritAttrs(node, parent: XmlNode) =
  if parent == nil or parent.attrs == nil: return
  for key, value in parent.attrs:
    if key in ["color", "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width",
               "stroke-opacity", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit",
               "stroke-dasharray", "font-family", "font-weight", "font-size", "font-style",
               "text-anchor", "letter-spacing", "word-spacing", "dominant-baseline", "xml:space"]:
      if node.attr(key) in ["", "inherit"]:
        if node.attrs == nil: node.attrs = newStringTable(modeCaseSensitive)
        node.attrs[key] = value

proc draw(scene: Scene, node, parent: XmlNode, dest: Image, transform: Mat3, layers: int) =
  if node.kind != xnElement or node.tag in ["defs", "title", "desc", "clipPath",
      "linearGradient", "radialGradient", "stop"]: return
  if node.attr("display") == "none" or node.attr("visibility") == "hidden": return
  node.inheritAttrs(parent)
  let m = transform * transformMatrix(node.attr("transform"))
  for i in 0..2:
    for j in 0..1:
      if not (abs(m[i,j]) <= (if i == 2: 1_000_000 else: 4096)):
        invalid("nested transform out of range")
  if not (abs(m.determinant) >= 1e-10): invalid("singular transform")
  let opacity = alpha(node.attr("opacity"))
  if opacity == 0: return
  let clip = node.attr("clip-path")
  let clipped = clip notin ["", "none"]
  let layered = opacity < 1 or clipped
  if layered and (layers + 1) * dest.width * dest.height > 64_000_000:
    invalid("too many overlapping opacity or clipping layers")
  let target = if layered: newImage(dest.width, dest.height) else: dest
  case node.tag
  of "svg", "g":
    for child in node: scene.draw(child, node, target, m, layers + ord(layered))
  of "image": node.drawImage(target, scene.viewport, m)
  else: scene.drawShape(node, target, m)
  if clipped:
    let mask = newImage(dest.width, dest.height)
    let definition = scene.lookup(clip)
    if definition.tag != "clipPath" or definition.attr("clipPathUnits") == "objectBoundingBox":
      invalid("clip-path requires a user-space clipPath")
    let local = m * transformMatrix(definition.attr("transform"))
    for shape in definition:
      if shape.kind != xnElement or shape.tag in ["title", "desc"]: continue
      mask.fillPath(shapePath(shape, scene.viewport), color(1,1,1,1),
                    local * transformMatrix(shape.attr("transform")))
    target.draw(mask, blendMode = MaskBlend)
  if layered:
    if opacity < 1: target.applyOpacity(opacity)
    dest.draw(target)

proc rasterize*(source: string, width, height: int, svgOnly = false): string =
  ## Called only on normalized static SVG. Render SVG outputs as well so a
  ## malformed path or an empty canvas gets the same repair opportunity.
  try:
    let root = parseXml(source, {reportWhitespace})
    let box = root.attr("viewBox").replace(',', ' ').splitWhitespace
    if box.len != 4: invalid("missing viewBox")
    var scene = Scene(viewport: vec2(length(box[2]), length(box[3])))
    let origin = vec2(length(box[0]), length(box[1]))
    let canvas = newImage(width, height)
    let m = fit(scene.viewport, vec2(width.float32, height.float32),
                root.attr("preserveAspectRatio")) * translate(-origin)
    scene.collect(root)
    scene.draw(root, nil, canvas, m, 0)
    if canvas.isTransparent: invalid("SVG has no visible content")
    if not svgOnly: result = canvas.encodeImage(PngFormat)
  except CatchableError as e:
    raise newException(ValueError, "Cannot render SVG: " & e.msg, e)
