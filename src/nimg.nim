## nimg — direct SVG generation, with local rasterization.
import std/[os, osproc, strutils, tempfiles]
import niceimage/[cli, llm, render, svg]

proc save(path, content: string) =
  # Stage next to the destination, so failed writes never truncate the old image.
  let dir = absolutePath(path).parentDir
  createDir(dir)
  let (f, tmp) = createTempFile(".nimg-", ".part", dir)
  try:
    try:
      f.write(content)
      f.flushFile()
    finally:
      f.close()
    moveFile(tmp, path)
  finally:
    discard tryRemoveFile(tmp)

proc openViewer(path: string) =
  let viewer = when defined(macosx): "open" else: "xdg-open"
  try:
    let p = startProcess(viewer, args = [absolutePath(path)],
                         options = {poUsePath, poParentStreams})
    p.close()
  except OSError as e:
    stderr.writeLine("[nimg] viewer unavailable: ", e.msg)

proc turn(opts: Options, prompt, previous: string): string =
  var draft = previous
  var feedback = ""
  let attempts = if opts.offline: 1 else: opts.attempts
  for i in 1..attempts:
    if opts.offline:
      draft = opts.source
    else:
      draft = opts.model.generate(prompt, opts.width, opts.height, opts.images, draft, feedback)
    var source, png: string
    try:
      source = normalizeSvg(draft, opts.width, opts.height, opts.images)
      png = rasterize(source, opts.pngWidth, opts.pngHeight, opts.drawSvg)
    except ValueError as e:
      if i == attempts: raise
      feedback = e.msg
      stderr.writeLine("[nimg] SVG rejected (", i, "/", attempts, "): ", feedback)
      continue
    if opts.code != "": save(opts.code, source)
    save(opts.output, if opts.drawSvg: source else: png)
    stderr.writeLine("[nimg] wrote ", opts.output)
    # Keep ref:N placeholders in model context instead of embedded image data.
    return draft

proc main(): int =
  var opts: Options
  try:
    opts = parseOptions()
  except CatchableError as e:
    stderr.writeLine("nimg: ", e.msg, "\nRun nimg --help for usage.")
    return 2
  var prompt = opts.prompt
  var previous = ""
  var saved = false
  while true:
    try:
      previous = turn(opts, prompt, previous)
      if not saved and opts.viewer: openViewer(opts.output)
      saved = true
    except CatchableError as e:
      stderr.writeLine("nimg: ", e.msg)
    if not opts.interactive: break
    while true:
      stderr.write("\nnimg> ")
      stderr.flushFile()
      if not stdin.readLine(prompt): prompt = "/q"
      prompt = prompt.strip()
      if prompt.len > 0: break
    if prompt in ["/q", "/quit", "/exit"]: break
  if not saved: return 1
  echo opts.output

when isMainModule:
  quit(main())
