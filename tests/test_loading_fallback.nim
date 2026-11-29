## The GPUI `Loading` component's fallback, as the shim's element tree and
## the window see it.
##
## The conformance suite (`tests/test_loading_boundary_conformance.nim`)
## checks what every renderer's boundary shows, by text. This suite checks
## what is particular to GPUI, by element identity in the Rust shim's tree:
##
## - the fallback is a real shim element in the boundary's place among its
##   siblings, and it leaves the tree (detached, its parent cleared) when the
##   content shows;
## - the content is built once, behind the fallback, and the element that
##   shows when the value answers is that same shim element;
## - showing the content asks the window for a repaint, and a wait that
##   changes nothing in the tree asks for none;
## - a fallback that is no longer shown is disposed: a signal it read no
##   longer writes to its element;
## - the boundary works under the GPUI reactive root (`renderGpui`), and once
##   that root is disposed a late answer writes nothing to the tree.
##
## MOCK POLICY: no mocks of the renderer. Every element is created through
## `GpuiRenderer`, i.e. through the real `gpui_*` FFI into the Rust shim
## (`libgpui_nim_shim`), and the assertions read the shim's tree back
## (`nthChild`, `parentNode`, `nodeId`, `childCount`, `textContent`) and the
## shim's repaint flag (`repaintPending`). The one stand-in is the service
## behind the async value, `LatencyService`: a stream that answers each
## question after a fixed latency on the nim-everywhere clock, so the test,
## through `FakeAsyncContext`, chooses when each value answers. The async
## value, the reactive core and the boundary are the real ones.
##
## PREREQUISITE — LOUD, NOT SKIPPED: the Rust shim must be built
## (`just rust-build`); without it the binary dies with "could not load:
## libgpui_nim_shim.so" before the first case, as every shim suite here does.

import std/unittest

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/[signals, owner, computation]
import isonim/services/[async_value, streams]

import isonim_gpui/[bindings, renderer, window, reactive_root, loading]

type
  LatencyService = ref object
    ## Answers each question with `"answer:<question>"` after `latencyMs` on
    ## the fake clock, then finishes.
    latencyMs: int

proc ask(svc: LatencyService; question: string): ServiceStream[string] =
  let latency = svc.latencyMs
  newServiceStream[string](proc(e: StreamEmitter[string]) =
    var timer: TimerHandle
    e.onCancel(proc() =
      if timer != nil:
        cancelTimer(timer)
        timer = nil)
    timer = scheduleAt(latency, proc() =
      timer = nil
      if not e.isActive: return
      e.emit("answer:" & question)
      e.finish()))

proc valueOf(svc: LatencyService; input: proc(): string): AsyncValue[string] =
  createAsyncStream[string, string, string](input,
    proc(question: string): ServiceStream[string] = svc.ask(question),
    proc(question: string): string = "",
    proc(acc: var string; chunk: string) = acc = chunk)

proc step(ctx: FakeAsyncContext; ms: int) =
  ## Advance the fake clock one millisecond at a time, running what is due.
  for _ in 0 ..< ms:
    ctx.advance(1)
    ctx.runPending()
    drainPlatformCallbacks()
    ctx.runPending()

proc label(r: GpuiRenderer; text: string): GpuiElement =
  result = r.createElement("span")
  r.setTextContent(result, text)

proc bound(r: GpuiRenderer; read: proc(): string): GpuiElement =
  ## An element whose text follows `read`, as a View's text binding does.
  let node = r.createElement("span")
  createRenderEffect proc() =
    r.setTextContent(node, read())
  node

suite "GPUI Loading: the fallback in the shim's element tree":
  setup:
    gpui_reset_tree()
    resetCallbacks()
    let r = GpuiRenderer()
    let ctx = newFakeAsyncContext()
    ctx.install()
    let svc = LatencyService(latencyMs: 10)

  teardown:
    ctx.uninstall()

  test "the fallback is a shim element in the boundary's place, and leaves when the content shows":
    let parent = r.createElement("div")
    let av = svc.valueOf(proc(): string = "a")
    var fallbackNode, contentNode: GpuiElement
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      r.appendChild(parent, r.label("<"))
      r.Loading(parent,
        proc(): GpuiElement =
          contentNode = r.bound(proc(): string = av.read)
          contentNode,
        proc(): GpuiElement =
          fallbackNode = r.label("loading")
          fallbackNode)
      r.appendChild(parent, r.label(">"))
    check childCount(parent) == 3
    check sameNode(nthChild(parent, 1), fallbackNode)
    check sameNode(parentNode(r, fallbackNode), parent)
    # Built, but not in the tree while the fallback shows.
    check contentNode != nil
    check parentNode(r, contentNode) == nil
    check textContent(parent) == "<loading>"
    ctx.step(10)
    check childCount(parent) == 3
    check sameNode(nthChild(parent, 1), contentNode)
    check sameNode(parentNode(r, contentNode), parent)
    check parentNode(r, fallbackNode) == nil
    check textContent(parent) == "<answer:a>"
    stop()
    av.dispose()

  test "the content that shows is the element built behind the fallback":
    let parent = r.createElement("div")
    let av = svc.valueOf(proc(): string = "a")
    var bodies = 0
    var contentId: uint64
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      r.Loading(parent,
        proc(): GpuiElement =
          inc bodies
          let box = r.createElement("div")
          r.appendChild(box, r.bound(proc(): string = av.read))
          contentId = nodeId(box)
          box,
        proc(): GpuiElement = r.label("loading"))
    check bodies == 1
    check nodeId(nthChild(parent, 0)) != contentId
    ctx.step(10)
    check bodies == 1
    check childCount(parent) == 1
    check nodeId(nthChild(parent, 0)) == contentId
    check textContent(parent) == "answer:a"
    stop()
    av.dispose()

  test "showing the content asks the window for a repaint, a wait asks for none":
    let parent = r.createElement("div")
    let av = svc.valueOf(proc(): string = "a")
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      r.Loading(parent,
        proc(): GpuiElement = r.bound(proc(): string = av.read),
        proc(): GpuiElement = r.label("loading"))
    discard repaintPending()   # clear what building the tree asked for
    ctx.step(5)
    # Half way: still waiting, nothing on screen changed.
    check repaintPending() == false
    ctx.step(5)
    check repaintPending() == true
    check textContent(parent) == "answer:a"
    stop()
    av.dispose()

  test "a fallback no longer shown is disposed, and writes nothing":
    let parent = r.createElement("div")
    let av = svc.valueOf(proc(): string = "a")
    let dots = createSignal(".")
    var fallbackNode: GpuiElement
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      r.Loading(parent,
        proc(): GpuiElement = r.bound(proc(): string = av.read),
        proc(): GpuiElement =
          fallbackNode = r.bound(proc(): string = "loading" & dots.val)
          fallbackNode)
    check textContent(parent) == "loading."
    dots.val = ".."
    check textContent(parent) == "loading.."
    ctx.step(10)
    check textContent(parent) == "answer:a"
    dots.val = "..."
    check textContent(fallbackNode) == "loading.."
    stop()
    av.dispose()

  test "under the GPUI reactive root, and nothing written after it is disposed":
    let host = r.createElement("div")
    let q = createSignal("a")
    let av = svc.valueOf(proc(): string = q.val)
    let handle = renderGpui(r, host,
      NativeRootAccessor[GpuiElement](proc(): GpuiElement =
        let root = r.createElement("div")
        r.Loading(root,
          proc(): GpuiElement = r.bound(proc(): string = av.read),
          proc(): GpuiElement = r.label("loading"))
        root))
    check childCount(host) == 1
    check textContent(host) == "loading"
    ctx.step(10)
    check textContent(host) == "answer:a"
    let root = nthChild(host, 0)
    handle.dispose()
    q.val = "b"
    ctx.step(10)
    check av.ready
    check textContent(root) == "answer:a"
    av.dispose()
