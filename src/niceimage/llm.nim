## Non-streaming OpenAI-compatible Chat Completions. The model only returns text.
import std/[httpclient, json, net, os, strutils, uri]

when not defined(ssl) or defined(nimDisableCertificateValidation):
  {.error: "nimg requires -d:ssl and TLS certificate verification".}

type Model* = object
  baseUrl*, apiKey*, name*: string

proc instructions(width, height, imageCount: int): string =
  let w = $width
  let h = $height
  result = "Design one finished static SVG. Reply with only a complete XML document " &
    "starting with <svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" & w &
    "\" height=\"" & h & "\" viewBox=\"0 0 " & w & " " & h & "\"> and ending with </svg>.\n" &
    """Use only svg, g, defs, title, desc, path, rect, circle, ellipse, line, polyline, polygon, text, tspan, linearGradient, radialGradient, stop and clipPath.
Use presentation attributes and local url(#id) references for paint and clipping. No CSS, style attributes, scripts, HTML, links, external resources, DTD, entities beyond standard XML escapes, Markdown or explanations.
Fit the composition and all text inside the canvas. Use clear hierarchy, contrast and generous margins. Use the requested language, concise copy, font-family="Noto Sans JP" and explicit line breaks with positioned tspan elements. Escape literal ampersands as &amp;.
Draw layers as siblings in order from back to front. Self-close shapes with />. Never nest layers inside a shape. Use the sequence <rect .../> then <circle .../> then <text ...>...</text> as a syntax example only. Replace all placeholders and choose the elements to fit the actual design. Never add sample text."""
  if imageCount > 0:
    result.add "\nUse the " & $imageCount & " attachments for visual guidance. " &
      "Only if asked to place an attachment, also allow <image href=\"ref:0\" " &
      "x=\"0\" y=\"0\" width=\"100\" height=\"100\"/> with your own geometry. " &
      "Use the zero-based attachment index after ref:. Never output base64."

proc userContent(prompt: string, images: seq[string], previousSvg, feedback: string): JsonNode =
  var text = prompt
  if feedback.len > 0:
    text.add "\n\nRepair this rejected draft. Return the entire corrected SVG.\n" &
      "Renderer feedback: " & feedback & "\nDraft:\n" & previousSvg
  elif previousSvg.len > 0:
    text.add "\n\nApply the request above to this SVG. Preserve the rest of the design " &
      "and return the complete revision.\n" & previousSvg
  if images.len == 0:
    return %text
  result = %*[{"type": "text", "text": text}]
  for dataUrl in images:
    result.add %*{"type": "image_url", "image_url": {"url": dataUrl}}

proc completion(response: Response, apiKey: string): string =
  let code = response.code
  let source = "model API (HTTP " & $code.int & ")"
  if code.is3xx:
    raise newException(IOError, source & " redirected. Set the API base URL to the final endpoint.")
  var data: JsonNode
  try:
    data = parseJson(response.body)
  except ValueError:
    raise newException(IOError, source & " did not return JSON. Check the API base URL.")
  let error = data{"error"}
  if not code.is2xx or (not error.isNil and error.kind != JNull):
    var detail = error{"message"}.getStr(error.getStr)
    if detail.len > 500:
      detail = ""
    elif apiKey.len > 0:
      detail = detail.replace(apiKey, "[redacted]")
    detail = detail.splitWhitespace.join(" ")
    if detail.len == 0 or detail.contains({'\0'..'\31', '\127'}):
      detail = "request failed"
    raise newException(IOError, source & ": " & detail)
  let choice = data{"choices"}{0}
  let message = choice{"message"}
  if message{"refusal"}.getStr.len > 0 or choice{"finish_reason"}.getStr == "content_filter":
    raise newException(IOError, "the model declined the request")
  let content = message{"content"}
  result = content.getStr
  for part in content.getElems:
    if part{"type"}.getStr == "text":
      result.add part{"text"}.getStr
  if result.isEmptyOrWhitespace:
    raise newException(IOError, source & " returned no text in choices[0].message.content")

proc generate*(model: Model, prompt: string, width, height: int,
               images: seq[string], previousSvg, feedback: string): string =
  let url = parseUri(model.baseUrl & "/chat/completions")
  let request = %*{
    "model": model.name,
    "stream": false,
    "messages": [
      {"role": "system", "content": instructions(width, height, images.len)},
      {"role": "user", "content": userContent(prompt, images, previousSvg, feedback)}
    ]
  }
  var tls: SslContext
  if url.scheme.toLowerAscii == "https":
    tls = newContext(verifyMode = CVerifyPeer, caFile = getEnv("SSL_CERT_FILE"),
                     caDir = getEnv("SSL_CERT_DIR"))
  defer:
    if tls != nil: tls.destroyContext()
  let client = newHttpClient(sslContext = tls, timeout = 120_000, maxRedirects = 0,
                             maxBodySize = 8 * 1024 * 1024)
  defer: client.close()
  client.headers = newHttpHeaders({"Content-Type": "application/json", "Accept": "application/json"})
  if model.apiKey.len > 0:
    client.headers["Authorization"] = "Bearer " & model.apiKey
  let response = client.request(url, httpMethod = HttpPost, body = $request)
  result = completion(response, model.apiKey)
