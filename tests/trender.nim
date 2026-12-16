import std/[base64, unittest]
import pixie
import niceimage/[render, svg]

proc draw(body: string): Image =
  let source = normalizeSvg("<svg viewBox='0 0 100 50'>" & body & "</svg>", 100, 50)
  decodeImage(rasterize(source, 200, 100))

suite "Nim renderer":
  test "transformed shapes inherit paint and clip as one group":
    let pic = draw("""
      <defs><clipPath id="window"><rect width="40" height="40"/></clipPath></defs>
      <g transform="translate(10 5)" fill="#f30" opacity="0.5" clip-path="url(#window)">
        <circle cx="20" cy="20" r="16"/>
        <rect x="20" y="10" width="60" height="20"/>
      </g>""")
    check int(pic[50, 50].a) in 126..129
    check pic[70, 50].a == pic[50, 50].a
    check pic[70, 50].r > pic[70, 50].g
    check pic[110, 50].a == 0

  test "gradient and relative path follow the canvas scale":
    let pic = draw("""
      <defs><linearGradient id="sky">
        <stop offset="0%" stop-color="#ff0000"/>
        <stop offset="100%" stop-color="#0000ff"/>
      </linearGradient></defs>
      <path fill="url(#sky)" d="M0 0 h100 v50 h-100z"/>""")
    check pic[10, 50].r > 220
    check pic[190, 50].b > 220

  test "embedded fonts draw Latin and Japanese text":
    let pic = draw("""
      <text x="10" y="20" font-size="18" fill="white">Nim<tspan
        font-weight="700" x="10" dy="22">日本語</tspan></text>""")
    check not pic.subImage(0, 0, 200, 45).isTransparent()
    check not pic.subImage(0, 50, 200, 50).isTransparent()

  test "embedded image survives a saved SVG round trip":
    let original = draw("<rect width='100%' height='100%' fill='#418aff'/>")
    let url = "data:image/png;base64," & encode(original.encodeImage(PngFormat))
    let source = normalizeSvg("<svg><image width='200' height='100' href='ref:0'/></svg>",
                              200, 100, @[url])
    let replay = decodeImage(rasterize(normalizeSvg(source, 200, 100), 200, 100))
    check replay[70, 50] == original[70, 50]

  test "invalid geometry and empty drafts can be retried":
    for body in ["<path d='M0 0 L1'/>", "<rect width='-5' height='8'/>",
                 "<g transform='scale(0)'><circle r='1'/></g>",
                 "<circle fill='url(#missing)' r='10'/>",
                 "<path d='M0 0z'/>", "<circle r='10' fill='none'/>"]:
      expect ValueError: discard draw(body)
