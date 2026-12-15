import std/[base64, strutils, unittest, xmlparser, xmltree]
import niceimage/svg

const
  png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQMAAAAl21bKAAAAA1BMVEX/AAAZ4gk3AAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg=="
  gif = "R0lGODlhAQABAPAAAP8AAAAAACH5BAAAAAAALAAAAAABAAEAAAICRAEAOw=="
  pngUrl = "data:image/png;base64," & png
  gifUrl = "data:image/gif;base64," & gif

suite "static SVG":
  test "fence, XML declaration, dimensions, gradients and Japanese text":
    let doc = """Here it is
```svg
<?xml version="1.0"?>
<svg width="50px" height="20px" viewBox="0 1 90 120">
  <defs><linearGradient id="a"><stop offset="0" stop-color="red"/></linearGradient></defs>
  <!-- hidden -->
  <g fill="url(#a)"><text x="8">日本語 &amp; <tspan>more</tspan></text></g>
</svg>
```"""
    check naturalSize(doc) == (50, 20)
    let normalized = normalizeSvg(doc, 100, 40)
    let root = parseXml(normalized)
    check root.attr("xmlns") == "http://www.w3.org/2000/svg"
    check root.attr("viewBox") == "0 1 90 120"
    check root.attr("width") == "100"
    check root.attr("height") == "40"
    check root.child("g").attr("fill") == "url(#a)"
    check root.child("g").child("text").innerText == "日本語 & more"
    check "hidden" notin normalized
    check normalizeSvg(normalized, 100, 40) == normalized

  test "viewBox fallback and default size":
    check naturalSize("<svg viewBox='0,0,800,450'><path/></svg>") == (800, 450)
    check naturalSize("<svg><rect/></svg>") == (1200, 630)
    check "viewBox=\"0 0 123 45\"" in normalizeSvg("<svg><rect/></svg>", 123, 45)

  test "reference data are self-contained and safe to replay":
    let doc = "<svg><image xlink:href='ref:1' width='20' height='20'/></svg>"
    let normalized = normalizeSvg(doc, 20, 20, @[gifUrl, pngUrl])
    check parseXml(normalized).child("image").attr("href") == pngUrl
    check normalizeSvg(normalized, 20, 20) == normalized
    expect ValueError: discard normalizeSvg(doc, 20, 20, @[gifUrl])

  test "script-like text stays text":
    let doc = "<svg><text><![CDATA[<script>alert(0)</script>]]></text></svg>"
    let normalized = normalizeSvg(doc, 20, 20)
    check "<script>" notin normalized
    check parseXml(normalized).innerText == "<script>alert(0)</script>"

  test "inline paint is normalized and checked":
    let doc = """<svg><rect width="5" height="5" style="fill: red; stroke: blue;"/></svg>"""
    let normalized = normalizeSvg(doc, 5, 5)
    check "style=" notin normalized
    check parseXml(normalized).child("rect").attr("fill") == "red"
    expect ValueError:
      discard normalizeSvg(doc.replace("red", "url(other.svg)"), 5, 5)

  test "reject non-static or external content":
    for markup in ["<sCript/>", "<foreignObject/>", "<style/>", "<use href='#a'/>",
        "<path onload='1'/>", "<path style='background:url(a)'/>",
        "<g xml:base='file:///tmp'/>", "<text xmlns='https://example.org'>a</text>",
        "<image href='file:///etc/passwd'/>", "<image href='https://example.org'/>",
        "<image href='data:image/svg+xml;base64,PHN2Zy8+'/>",
        "<image href='data:image/png;base64,PHN2Zy8+'/>",
        "<image href='data:image/gif;base64," & png & "'/>",
        "<image href='ref:-1'/>", "<rect fill='u&#114;l(other.svg)'/>",
        "<rect stroke='URL(https://a)'/>", "<rect fill='u\\72l(a)'/>",
        "<rect fill='url(#a) url(b)'/>", "<rect fill='url(#b.svg/)'/>"]:
      checkpoint(markup)
      expect ValueError: discard normalizeSvg("<svg><rect/>" & markup & "</svg>", 10, 10)

  test "reject malformed and excessive XML":
    for bad in ["", "<xml/>", "<svg/>", "<svg><g></svg>", "<svg><path/>",
        "<svg><rect/></svg><svg/>", "<svg><rect/>", "<svg><text>&custom;</text></svg>",
        "<!DOCTYPE svg><svg><rect/></svg>", "<?xml-stylesheet?><svg><rect/></svg>",
        "<svg><text>&#x0;</text></svg>", "<svg><rect x='0' x='1'/></svg>",
        "<svg viewBox='0 0 2 -1'><rect/></svg>", "<svg viewBox='0 0 NaN 1'><rect/></svg>",
        "<svg>" & "<g>".repeat(64) & "<path/>" & "</g>".repeat(64) & "</svg>"]:
      checkpoint(bad)
      expect ValueError: discard normalizeSvg(bad, 10, 10)

  test "reject layers a renderer would silently ignore":
    for content in ["<rect><circle r='5'/></rect>", "<circle><text>hidden</text></circle>",
                    "<text><path/></text>", "<tspan>misplaced</tspan>",
                    "<text><title>invisible</title></text>"]:
      expect ValueError: discard normalizeSvg("<svg>" & content & "</svg>", 100, 100)

  test "reference headers and raster limits":
    check imageMime(decode(png)) == "image/png"
    check imageMime(decode(gif)) == "image/gif"
    check imageMime(decode("UklGRjwAAABXRUJQVlA4IDAAAADQAQCdASoBAAEAAgA0JaACdLoB+AADsAD+8MQL/yC5YXXI1/8gP+QH/ID/+PIAAAA=")) == "image/webp"
    check imageMime("\xff\xd8\xff\xc0\0\x08\x08\0\1\0\1\0") == "image/jpeg"
    for bad in ["", "GIF89a", "GIF89a\xff\xff\xff\xff", "\xff\xd8\xff\xe0\0\0"]:
      expect ValueError: discard imageMime(bad)
