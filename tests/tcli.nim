## Run from the repository root after building nimg.
import std/[asyncdispatch, asynchttpserver, base64, endians, json, monotimes, os, osproc,
            streams, strtabs, strutils, tempfiles, times, unittest, xmlparser, xmltree]

const
  size = @["-W", "160", "-H", "80"]
  svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 160 80">
    <rect width="160" height="80" fill="#295688"/></svg>"""
  broken = """<svg><rect id="unfinished" width="160" height="80"></svg>"""
  secret = "fixture-secret"

type Call = tuple[path, auth: string, body: JsonNode]

proc main() =
  let binary = absolutePath(getEnv("NIMG_TEST_BINARY", "nimg"))
  let dir = createTempDir("nimg-cli-", "")
  defer: removeDir(dir)
  var
    calls: seq[Call]
    replies: seq[string]
    status: HttpCode

  proc handle(req: Request) {.async, gcsafe.} =
    let index = calls.len
    calls.add (req.url.path, req.headers.getOrDefault("Authorization").string,
               parseJson(req.body))
    if req.reqMethod != HttpPost or index >= replies.len:
      await req.respond(Http500, "Unexpected request")
      return
    let data =
      if status == Http200:
        %*{"choices": [{"message": {"role": "assistant", "content": replies[index]}}]}
      else:
        %*{"error": {"message": replies[index]}}
    await req.respond(status, $data, newHttpHeaders({"Content-Type": "application/json"}))

  let server = newAsyncHttpServer()
  let serving = server.serve(Port(0), handle, address = "127.0.0.1")
  defer: server.close()
  let base = "http://127.0.0.1:" & $server.getPort.uint16 & "/v1"

  proc cli(args: seq[string], answers: seq[string] = @[], input = "", key = "",
           expected = 0, http = Http200): string {.discardable.} =
    calls.setLen(0)
    replies = answers
    status = http
    # Isolate credentials and make external rasterizers unavailable.
    let env = {"HOME": dir, "PATH": "", "OPENAI_BASE_URL": base,
               "OPENAI_API_KEY": key, "NIMG_MODEL": "fixture-model"}.newStringTable
    let child = startProcess(binary, dir, args, env, options = {})
    defer:
      if child.running:
        child.kill()
        discard child.waitForExit()
      child.close()
    child.inputStream.write(input)
    child.inputStream.close()
    let deadline = getMonoTime() + initDuration(seconds = 15)
    while child.running:
      if getMonoTime() >= deadline:
        raise newException(IOError, "nimg timed out: " & args.join(" "))
      if serving.failed: raise serving.error
      asyncdispatch.poll(5)
    result = child.outputStream.readAll().strip()
    let errors = child.errorStream.readAll()
    checkpoint(args.join(" ") & "\n" & errors)
    check child.peekExitCode() == expected
    check calls.len == answers.len
    check secret notin errors & result
    if expected != 0:
      check errors.len > 0

  proc png(name: string, width, height: int): string =
    result = readFile(dir / name)
    check result.startsWith("\x89PNG\r\n\x1a\n")
    check result[12..15] == "IHDR"
    var w, h: uint32
    bigEndian32(addr w, addr result[16])
    bigEndian32(addr h, addr result[20])
    check (int(w), int(h)) == (width, height)

  suite "nimg command line":
    test "help and argument validation do not call the model":
      check "--from-svg" in cli(@["--help"])
      for args in [newSeq[string](), @["-W", "0", "draw"], @["--scale", "nan", "draw"],
                   @["--max-renders", "-1", "draw"], @["-i", "missing.png", "draw"]]:
        cli(args, expected = 2)

    test "stdin prompt, bearer auth and fenced SVG":
      let args = size & @["--no-interactive", "--no-open", "-o", "blue.svg"]
      let path = cli(args, @["```svg\n" & svg & "\n```"], "青い長方形\n", secret)
      check path == "blue.svg"
      let root = loadXml(dir / "blue.svg")
      check root.tag == "svg"
      check root.attr("width") == "160"
      check root.attr("height") == "80"
      check calls[0].path == "/v1/chat/completions"
      check calls[0].auth == "Bearer " & secret
      let body = calls[0].body
      check body["model"].getStr == "fixture-model"
      check not body{"stream"}.getBool
      check "青い長方形" in body["messages"][^1]["content"].getStr

    test "command line endpoint overrides do not forward the ambient OpenAI key":
      let args = size & @["--base-url", base, "-m", "other-model", "-o", "local.svg", "blue"]
      cli(args, @[svg], key = secret)
      check calls[0].auth == ""
      check calls[0].body["model"].getStr == "other-model"

    test "scaled PNG and offline replay of saved SVG":
      let args = size & @["--scale", "2", "--code", "source.svg", "-o", "card.png", "blue"]
      check cli(args, @[svg]) == "card.png"
      check calls[0].auth == ""
      let original = png("card.png", 320, 160)
      cli(@["--from-svg", "source.svg", "--scale", "2", "-o", "copy.png"])
      check png("copy.png", 320, 160) == original

    test "reference images travel as data URLs":
      cli(@["--from-svg", "-", "-o", "ref.png"], input = svg)
      let original = png("ref.png", 160, 80)
      let image = """<svg><image href="ref:0" width="160" height="80"/></svg>"""
      cli(size & @["-i", "ref.png", "-o", "placed.svg", "place it"], @[image])
      let parts = calls[0].body["messages"][^1]["content"]
      let data = "data:image/png;base64," & encode(original)
      check "place it" in parts[0]["text"].getStr
      check parts[1]["image_url"]["url"].getStr == data
      check data in readFile(dir / "placed.svg")

    test "unsafe SVG is rejected offline":
      let unsafe = svg.replace("</svg>", "<script>1</script></svg>")
      cli(@["--from-svg", "-", "-o", "unsafe.svg"], input = unsafe, expected = 1)
      check not fileExists(dir / "unsafe.svg")

    test "rejected drafts are sent back for repair":
      cli(size & @["-o", "retry.svg", "draw"], @[broken, broken, svg])
      check "unfinished" in $calls[1].body["messages"]
      check "#295688" in readFile(dir / "retry.svg")

    test "API errors and retry exhaustion preserve existing files":
      let args = size & @["--max-renders", "2", "-o", "old.png", "--code", "old.svg", "draw"]
      for name in ["old.png", "old.svg"]: writeFile(dir / name, "original")
      cli(args, @["Invalid key " & secret], key = secret, expected = 1, http = Http401)
      cli(args, @[broken, broken], expected = 1)
      for name in ["old.png", "old.svg"]: check readFile(dir / name) == "original"

main()
