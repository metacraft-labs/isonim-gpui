## Raw C bindings to the gpui-nim-shim Rust cdylib.
##
## These map 1:1 to the extern "C" functions exported by
## rust/gpui-nim-shim/src/lib.rs.
##
## The symbol count is NOT written down here. It is asserted, against the
## Rust source, by `tools/check_bindings.sh` (which both sides run in CI)
## and by `tests/test_bindings.nim`, so a number in a comment cannot
## drift away from the table it describes. See PLAT-19.
##
##   13 RendererBackend + window management + tree inspection + utilities

import std/os

type
  GpuiElement* = pointer
    ## Opaque handle to a GPUI element managed by the Rust shim.
    ## The actual layout is a Rust struct; Nim only holds a pointer to it.

const shimTargetDir = currentSourcePath().parentDir.parentDir.parentDir /
  "rust" / "target" / "debug"

const gpuiShimPath {.strdefine.} = ""
  ## `-d:gpuiShimPath=<file>` pins the shim this binary loads to one file
  ## on every platform. Featureless and windowed tests can then coexist
  ## without swapping the shared `rust/target/debug` library beneath users.

when defined(macosx):
  const shimFileName = "libgpui_nim_shim.dylib"
elif defined(windows):
  const shimFileName = "gpui_nim_shim.dll"
else:
  const shimFileName = "libgpui_nim_shim.so"

const localShimLib = shimTargetDir / shimFileName
when gpuiShimPath.len > 0:
  const shimLib = gpuiShimPath
elif fileExists(localShimLib):
  const shimLib = localShimLib
else:
  const shimLib = shimFileName

# --- The event payload (PLAT-38) ---

type
  GpuiEventPayload* {.bycopy.} = object
    ## **What a dispatched event hands its listener.** The Nim mirror of
    ## `rust/gpui-nim-shim/src/input.rs`'s `#[repr(C)] GpuiEventPayload`.
    ##
    ## Field ORDER and TYPES are the ABI; `tests/test_input_focus.nim`
    ## asserts `sizeof`, `alignof` and every `offsetof` against what
    ## `gpui_event_payload_layout` reports from the RUST side — not against
    ## a literal both sides could be wrong about together. A layout that
    ## drifted would not fail to link; it would deliver a different key,
    ## which is the failure mode
    ## `codetracer-specs/Testing/Verification-Harness-Traps.md` §25 names
    ## one level up.
    kind*: uint32          ## one of `GpuiEventKind*`
    modifiers*: uint32     ## `GpuiMod*` bits
    key*: cstring          ## base key name, or nil when the event has no key
    repeat*: uint8         ## 1 for an auto-repeat
    reserved*: array[3, uint8]
    timeMs*: uint32
      ## When the platform says the event HAPPENED, in milliseconds on the
      ## display server's clock (Wayland `wl_keyboard.key` time, X11
      ## `KeyPress.time`), wrapping at `high(uint32)`; 0 when unknown. The
      ## key's arrival, not when the window got to it.

const
  GpuiEventOther* = 0'u32
  GpuiEventKeyDown* = 1'u32
  GpuiEventKeyUp* = 2'u32
  GpuiEventPointerDown* = 3'u32
    ## The left button went down; the key is `"x,y"`, the window position.
  GpuiEventPointerMove* = 4'u32
    ## The pointer moved; the key is `"x,y"`.
  GpuiEventPointerUp* = 5'u32
    ## The left button came up; the key is `"x,y"`.
  GpuiEventPointerWheel* = 6'u32
    ## The wheel turned; the key is `"x,y,dx,dy"` (the delta in pixels).
  GpuiEventPointerContext* = 7'u32
    ## The RIGHT button went down (`contextmenu`); the key is `"x,y"`.
  GpuiEventPointerAux* = 8'u32
    ## The MIDDLE button went down (`auxdown`); the key is `"x,y"`.
  GpuiEventModifiers* = 9'u32
    ## The held modifiers changed (`modifierschange`) — a modifier pressed or
    ## released on its own; the modifiers are the NEW set, the key is empty.

  GpuiModControl* = 1'u32 shl 0
  GpuiModAlt* = 1'u32 shl 1
  GpuiModShift* = 1'u32 shl 2
  GpuiModPlatform* = 1'u32 shl 3
  GpuiModFunction* = 1'u32 shl 4

# --- Callback types ---

type EventCallback* = proc(payload: ptr GpuiEventPayload) {.cdecl.}
  ## **PLAT-38 widened this from `proc() {.cdecl.}`.** A listener that takes
  ## no argument can be told which handler it is and nothing else, which is
  ## why `PLAT21-VG1` says a key cannot be delivered through this renderer at
  ## all. `payload` is nil for an event that carries nothing.
type RootBuilderCallback* = proc(root: GpuiElement) {.cdecl.}
type ResizeCallback* = proc(width: cdouble; height: cdouble) {.cdecl.}
type FocusCallback* = proc(focused: uint8) {.cdecl.}
type CloseCallback* = proc(): uint8 {.cdecl.}

# PLAT-19 — window-id-carrying dispatchers. One per event kind,
# registered process-wide; the id is the first argument, so the Nim side
# keeps an id-keyed registry instead of a fixed pool of trampolines.
type WindowResizeDispatcher* = proc(windowId: uint32; width: cdouble;
                                     height: cdouble) {.cdecl.}
type WindowFocusDispatcher* = proc(windowId: uint32; focused: uint8) {.cdecl.}
type WindowCloseDispatcher* = proc(windowId: uint32): uint8 {.cdecl.}
type WindowStateDispatcher* = proc(windowId: uint32) {.cdecl.}
  ## GWIN: the window's chrome state changed; read it back with the
  ## `gpui_window_*` queries.
type WindowActivatedDispatcher* = proc(windowId: uint32) {.cdecl.}
  ## The window went from inactive to active (`gpui_window_is_active` 0 then
  ## 1): the user came back to it from another program. An EDGE — not every
  ## chrome change, and not the per-frame keyboard focus `gpui_notify_focus`
  ## reports.

{.push cdecl, dynlib: shimLib.}

# ===========================================================================
# 13 RendererBackend procs
# ===========================================================================

proc gpui_create_element*(tag: cstring): GpuiElement
  {.importc: "gpui_create_element".}

proc gpui_create_text_node*(text: cstring): GpuiElement
  {.importc: "gpui_create_text_node".}

proc gpui_append_child*(parent, child: GpuiElement)
  {.importc: "gpui_append_child".}

proc gpui_insert_before*(parent, child, reference: GpuiElement)
  {.importc: "gpui_insert_before".}

proc gpui_remove_child*(parent, child: GpuiElement)
  {.importc: "gpui_remove_child".}

proc gpui_set_attribute*(node: GpuiElement; name, value: cstring)
  {.importc: "gpui_set_attribute".}

proc gpui_remove_attribute*(node: GpuiElement; name: cstring)
  {.importc: "gpui_remove_attribute".}

proc gpui_set_text_content*(node: GpuiElement; text: cstring)
  {.importc: "gpui_set_text_content".}

proc gpui_set_image_rgba*(node: GpuiElement; data: pointer; len: csize_t;
                          width, height: uint32): cint
  {.importc: "gpui_set_image_rgba".}
  ## The pixels an `img` element shows: `width * height` RGBA8888 pixels,
  ## `len` bytes, copied; stretched to the element's box. Answers 1 when
  ## they were set, 0 when they were refused (the element then draws its
  ## placeholder).

proc gpui_set_style*(node: GpuiElement; prop, value: cstring)
  {.importc: "gpui_set_style".}

proc gpui_add_event_listener*(node: GpuiElement; event: cstring; handler: EventCallback)
  {.importc: "gpui_add_event_listener".}

proc gpui_add_event_listener_id*(node: GpuiElement; event: cstring; callbackId: int32)
  {.importc: "gpui_add_event_listener_id".}

type EventDispatcherCallback* = proc(callbackId: int32;
                                     payload: ptr GpuiEventPayload) {.cdecl.}
  ## **PLAT-38 widened this too.** See `EventCallback`.

proc gpui_set_event_dispatcher*(dispatcher: EventDispatcherCallback)
  {.importc: "gpui_set_event_dispatcher".}

proc gpui_first_child*(node: GpuiElement): GpuiElement
  {.importc: "gpui_first_child".}

proc gpui_next_sibling*(node: GpuiElement): GpuiElement
  {.importc: "gpui_next_sibling".}

proc gpui_parent_node*(node: GpuiElement): GpuiElement
  {.importc: "gpui_parent_node".}

# ===========================================================================
# Window / event loop management
# ===========================================================================

proc gpui_launch*(title: cstring; width, height: cdouble;
                  root_builder: RootBuilderCallback)
  {.importc: "gpui_launch".}

proc gpui_has_window_backend*(): uint8
  {.importc: "gpui_has_window_backend".}
  ## 1 if the loaded shim was built with `--features gpui-backend`, so
  ## `gpui_launch` opens a real window and blocks until it closes; 0 if it
  ## was not, in which case `gpui_launch` only builds the shadow tree and
  ## RETURNS — indistinguishable, afterwards, from a window the user closed.
  ## Ask before `gpui_launch` and refuse by name when a window is the point
  ## (see `display_session` for the other way a launch shows nothing: no
  ## graphical session on Linux). Present in every build of the shim.

proc gpui_dispatch_event*(node: GpuiElement; event: cstring)
  {.importc: "gpui_dispatch_event".}

# ===========================================================================
# PLAT-38 — payload-carrying delivery, and element focus
# ===========================================================================
#
# `PLAT21-VG1` (a key cannot be delivered) and `PLAT21-VG3` (no element
# focus) are the two gaps this block closes. Read
# `rust/gpui-nim-shim/src/input.rs`'s module docs before changing any of it:
# three of the decisions below (the payload being a base key plus a BITMASK,
# focus being a per-node FLAG rather than one remembered id, and the store
# recording a delivery BEFORE the callback runs) are each there to keep a
# published assertion able to fail.

proc gpui_event_payload_layout*(field: uint32): uint64
  {.importc: "gpui_event_payload_layout".}
  ## The Rust compiler's own answer for `GpuiEventPayload`'s layout:
  ## 0 = size, 1 = align, 2..5 = offset of `kind`, `modifiers`, `key`,
  ## `repeat`. See `GpuiEventPayload`.

proc gpui_dispatch_event_with*(node: GpuiElement; event: cstring;
                               payload: ptr GpuiEventPayload): uint32
  {.importc: "gpui_dispatch_event_with".}
  ## Dispatch with a payload. **Returns the number of listeners reached** —
  ## which is what separates "a key that reached nothing" from "a key that
  ## reached everything", two states a `void` dispatch cannot tell apart.

proc gpui_dispatch_key_to_focus*(event: cstring;
                                 payload: ptr GpuiEventPayload): uint32
  {.importc: "gpui_dispatch_key_to_focus".}
  ## Route a key to whatever element holds focus. Answers 0 when nothing
  ## holds focus AND when no WINDOW holds focus — the second is the negative
  ## twin PLAT-38 asks for.

# --- frame timing (PLAT-42) ---
#
# Render-path time per frame and key-to-frame latency, in ns, and the work
# each frame did, recorded by the shim's `frame_stats` module. The render-path
# time EXCLUDES GPUI's own layout and paint; see that module's docs.

proc gpui_frame_count*(): uint64 {.importc: "gpui_frame_count".}
proc gpui_frame_ns*(index: uint64): uint64 {.importc: "gpui_frame_ns".}
proc gpui_key_latency_count*(): uint64 {.importc: "gpui_key_latency_count".}
proc gpui_key_latency_ns*(index: uint64): uint64
  {.importc: "gpui_key_latency_ns".}
proc gpui_frame_stats_reset*() {.importc: "gpui_frame_stats_reset".}
proc gpui_frames_drawn*(): uint64 {.importc: "gpui_frames_drawn".}
  ## Frames drawn since the process started: monotonic, never reset (unlike
  ## `gpui_frame_count`, which `gpui_frame_stats_reset` clears).
type FrameDrawnCallback* = proc() {.cdecl.}
proc gpui_on_frame_drawn*(callback: FrameDrawnCallback)
  {.importc: "gpui_on_frame_drawn".}
  ## Register (nil: remove) a callback the shim calls once per drawn frame,
  ## on the main thread, after that frame's paint; never while nothing is
  ## drawn.
proc gpui_frame_work*(index: uint64; outCounts: ptr array[5, uint64]): uint8
  {.importc: "gpui_frame_work".}
  ## The `index`-th frame's work: shadow nodes the plan build visited, plans
  ## rebuilt, GPUI elements built, cached subtrees reused and cached subtrees
  ## rendered, in that order. Answers 1 when it wrote them, 0 past the end.

# --- laid-out bounds (CTF-P1b) ---
#
# Where the window laid an element out, read off GPUI's own layout. Only an
# element carrying the attribute `data-layout-probe` is recorded; see the
# shim's `layout_bounds` module for what exactly is measured (the border box,
# window coordinates, logical pixels).

proc gpui_layout_bounds*(node: GpuiElement; outXywh: ptr array[4, float64]): uint8
  {.importc: "gpui_layout_bounds".}
  ## Writes x, y, width, height to `outXywh` and answers 1, or answers 0 for
  ## an element no frame has laid out (or that did not opt in).
proc gpui_layout_bounds_reset*() {.importc: "gpui_layout_bounds_reset".}

# --- drawn text ---
#
# What an element that declares `text-overflow` drew in the latest frame:
# its text whole, or cut with the ellipsis. The cut is made during layout,
# so the plan cannot say it; see the shim's `cut_text` module (and
# `data-ellipsis-trim`, the characters a cut drops before the ellipsis).

proc gpui_drawn_text*(node: GpuiElement; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_drawn_text".}
  ## The bytes the text needs (copied into `buf`, NUL-terminated, as far as
  ## they fit), or 0 for an element no frame drew such a text for.
proc gpui_drawn_text_reset*() {.importc: "gpui_drawn_text_reset".}

# --- the element store, read back ---

proc gpui_last_event_key*(node: GpuiElement; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_last_event_key".}

proc gpui_last_event_name*(node: GpuiElement; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_last_event_name".}

proc gpui_last_event_modifiers*(node: GpuiElement): uint32
  {.importc: "gpui_last_event_modifiers".}

proc gpui_last_event_kind*(node: GpuiElement): uint32
  {.importc: "gpui_last_event_kind".}

proc gpui_last_event_repeat*(node: GpuiElement): uint8
  {.importc: "gpui_last_event_repeat".}

proc gpui_last_event_seq*(node: GpuiElement): uint64
  {.importc: "gpui_last_event_seq".}
  ## 0 means nothing ever arrived. That is the only way to distinguish
  ## "nothing arrived" from "the same thing arrived again".

proc gpui_event_delivery_count*(node: GpuiElement): uint64
  {.importc: "gpui_event_delivery_count".}

# --- focus ---

proc gpui_set_focusable*(node: GpuiElement; focusable: uint8)
  {.importc: "gpui_set_focusable".}

proc gpui_is_focusable*(node: GpuiElement): uint8
  {.importc: "gpui_is_focusable".}

proc gpui_focus_element*(node: GpuiElement): uint8
  {.importc: "gpui_focus_element".}
  ## 1 if it took focus, 0 if REFUSED (not focusable, or outside an active
  ## trap). A refusal is what makes a focus trap mean something.

proc gpui_blur_element*(node: GpuiElement)
  {.importc: "gpui_blur_element".}

proc gpui_is_focused*(node: GpuiElement): uint8
  {.importc: "gpui_is_focused".}

proc gpui_focused_element*(): GpuiElement
  {.importc: "gpui_focused_element".}

proc gpui_focused_count*(): uint64
  {.importc: "gpui_focused_count".}
  ## **The focus partition law's instrument.** Counts every focused node in
  ## the store, not the one the caller just focused.

proc gpui_set_focus_trap*(node: GpuiElement; trap: uint8): uint8
  {.importc: "gpui_set_focus_trap".}

proc gpui_focus_trap_element*(): GpuiElement
  {.importc: "gpui_focus_trap_element".}

proc gpui_focusable_count*(): uint64
  {.importc: "gpui_focusable_count".}

proc gpui_focusable_at*(index: uint64): GpuiElement
  {.importc: "gpui_focusable_at".}
  ## The declared focus ORDER, readable from the Rust side. PLAT-35 filed
  ## `PLAT35-VG4` because the order was *"declared by the leaf renderer and
  ## enforced by nothing"*; an order only the caller can see is one no gate
  ## can check.

proc gpui_focus_next*(): uint8
  {.importc: "gpui_focus_next".}

proc gpui_focus_prev*(): uint8
  {.importc: "gpui_focus_prev".}

# ===========================================================================
# Memory management
# ===========================================================================

proc gpui_destroy_element*(handle: GpuiElement)
  {.importc: "gpui_destroy_element".}

proc gpui_destroy_tree*(handle: GpuiElement)
  {.importc: "gpui_destroy_tree".}

# ===========================================================================
# Debugging / testing
# ===========================================================================

proc gpui_reset_tree*()
  {.importc: "gpui_reset_tree".}

proc gpui_tree_node_count*(): uint64
  {.importc: "gpui_tree_node_count".}

# ===========================================================================
# Tree inspection (cross-renderer testing)
# ===========================================================================

proc gpui_node_id*(node: GpuiElement): uint64
  {.importc: "gpui_node_id".}
  ## Stable identity of the shadow-tree node this handle refers to.
  ##
  ## NOT redundant with the handle pointer: `gpui_nth_child`,
  ## `gpui_first_child` and `gpui_parent_node` each return a FRESHLY
  ## allocated handle, so two handles to the same node are different
  ## pointers. Compare this instead — `renderer.sameNode` wraps it.
  ## 0 means "no node" (null handle or null id).

proc gpui_child_count*(node: GpuiElement): uint64
  {.importc: "gpui_child_count".}

proc gpui_get_text_content*(node: GpuiElement; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_get_text_content".}

proc gpui_get_attribute*(node: GpuiElement; name: cstring; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_get_attribute".}

proc gpui_has_attribute*(node: GpuiElement; name: cstring): uint8
  {.importc: "gpui_has_attribute".}
  ## 1 when `node` carries `name`, including when the stored value is "".
  ## 0 when the name is absent, `node` is nil, or the node is not in the
  ## tree. `gpui_get_attribute` returns 0 in both the absent and the empty
  ## case, so this is the query that tells those two apart.

proc gpui_get_style*(node: GpuiElement; prop: cstring; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_get_style".}
  ## The style `gpui_set_style` stored for `prop`, with the same buffer and
  ## return conventions as `gpui_get_attribute`. 0 when that property was
  ## never set.

proc gpui_snapshot_tree*(root: GpuiElement; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_snapshot_tree".}
  ## The subtree under `root` in pre-order: per node its id (u64), its
  ## parent's index (u32, `high(uint32)` for `root`), its attribute count
  ## (u32), all little-endian, then each attribute as `name\0value\0` (not
  ## the shim's own `__`-prefixed ones); the size the whole encoding needs.
  ## `renderer.snapshotTree` wraps it.

proc gpui_element_of_node_id*(id: uint64): GpuiElement
  {.importc: "gpui_element_of_node_id".}
  ## A handle for the node `id` names, nil when it is not in the tree.

proc gpui_nth_child*(node: GpuiElement; index: uint64): GpuiElement
  {.importc: "gpui_nth_child".}

proc gpui_get_tag*(node: GpuiElement; buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_get_tag".}

proc gpui_get_element_kind*(node: GpuiElement): uint8
  {.importc: "gpui_get_element_kind".}

# ===========================================================================
# Window management
# ===========================================================================

proc gpui_create_window*(title: cstring; width, height: cdouble): uint32
  {.importc: "gpui_create_window".}

proc gpui_show_window*(window_id: uint32): uint8
  {.importc: "gpui_show_window".}

proc gpui_close_window*(window_id: uint32): uint8
  {.importc: "gpui_close_window".}

proc gpui_destroy_window*(window_id: uint32)
  {.importc: "gpui_destroy_window".}

proc gpui_window_state*(window_id: uint32): uint8
  {.importc: "gpui_window_state".}

proc gpui_window_width*(window_id: uint32): cdouble
  {.importc: "gpui_window_width".}

proc gpui_window_height*(window_id: uint32): cdouble
  {.importc: "gpui_window_height".}

proc gpui_request_repaint*()
  {.importc: "gpui_request_repaint".}

proc gpui_take_repaint_request*(): uint8
  {.importc: "gpui_take_repaint_request".}

# --- RS-M14b: shutdown ---
#
# `gpui_launch` built with `--features gpui-backend` blocks inside GPUI's
# platform event loop. These are the only way to make it return; without
# them a windowed test cannot terminate and has to be killed. See the
# "Shutdown" section of `rust/gpui-nim-shim/src/window.rs`.

proc gpui_quit*()
  {.importc: "gpui_quit".}
  ## Ask a running GPUI event loop to stop, so `gpui_launch` returns.
  ## Safe from any thread — a windowed test calls it from a watcher
  ## thread once it has the evidence it came for.

proc gpui_quit_after_ms*(ms: uint32)
  {.importc: "gpui_quit_after_ms".}
  ## Arm an automatic quit `ms` after the loop starts (0 disarms).
  ## Call BEFORE `gpui_launch`. This is the backstop that keeps a
  ## windowed test bounded even when its watcher never fires.

proc gpui_quit_requested*(): uint8
  {.importc: "gpui_quit_requested".}
  ## 1 if a quit is latched and not yet consumed. Observation only.

type GpuiTickCallback* = proc() {.cdecl.}
  ## A host's periodic callback (`gpui_set_tick`).

proc gpui_set_tick*(interval_ms: uint32; callback: GpuiTickCallback)
  {.importc: "gpui_set_tick".}
  ## Run `callback` every `interval_ms` ms on the event loop's main thread,
  ## then repaint; `0` or `nil` disarms. For state that moves without input
  ## — a repository's working tree, re-read on a clock.

proc gpui_on_resize*(window_id: uint32; callback: ResizeCallback)
  {.importc: "gpui_on_resize".}

proc gpui_on_focus*(window_id: uint32; callback: FocusCallback)
  {.importc: "gpui_on_focus".}

proc gpui_on_close*(window_id: uint32; callback: CloseCallback)
  {.importc: "gpui_on_close".}

# --- PLAT-19: id-carrying window lifecycle dispatch ---

proc gpui_set_window_resize_dispatcher*(dispatcher: WindowResizeDispatcher)
  {.importc: "gpui_set_window_resize_dispatcher".}

proc gpui_set_window_focus_dispatcher*(dispatcher: WindowFocusDispatcher)
  {.importc: "gpui_set_window_focus_dispatcher".}

proc gpui_set_window_close_dispatcher*(dispatcher: WindowCloseDispatcher)
  {.importc: "gpui_set_window_close_dispatcher".}

proc gpui_on_resize_id*(window_id: uint32): uint8
  {.importc: "gpui_on_resize_id".}

proc gpui_on_focus_id*(window_id: uint32): uint8
  {.importc: "gpui_on_focus_id".}

proc gpui_on_close_id*(window_id: uint32): uint8
  {.importc: "gpui_on_close_id".}

proc gpui_notify_resize*(window_id: uint32; width, height: cdouble)
  {.importc: "gpui_notify_resize".}

proc gpui_notify_focus*(window_id: uint32; focused: uint8)
  {.importc: "gpui_notify_focus".}

# --- GWIN: window chrome state ---

proc gpui_window_decorations*(window_id: uint32): uint8
  {.importc: "gpui_window_decorations".}
  ## 0: the compositor draws the frame. 1: the application is expected to.

proc gpui_window_tiling*(window_id: uint32): uint8
  {.importc: "gpui_window_tiling".}
  ## Tiled edges: top 1, right 2, bottom 4, left 8.

proc gpui_window_controls*(window_id: uint32): uint8
  {.importc: "gpui_window_controls".}
  ## Supported controls: minimize 1, maximize 2, fullscreen 4, window menu 8.

proc gpui_window_is_maximized*(window_id: uint32): uint8
  {.importc: "gpui_window_is_maximized".}

proc gpui_window_is_active*(window_id: uint32): uint8
  {.importc: "gpui_window_is_active".}

proc gpui_window_button_layout*(window_id: uint32): pointer
  {.importc: "gpui_window_button_layout".}
  ## GNOME `button-layout` syntax, `""` when unknown. Free with
  ## `gpui_free_string`.

proc gpui_set_window_state_dispatcher*(dispatcher: WindowStateDispatcher)
  {.importc: "gpui_set_window_state_dispatcher".}

proc gpui_on_window_state_id*(window_id: uint32): uint8
  {.importc: "gpui_on_window_state_id".}

proc gpui_set_window_activated_dispatcher*(
    dispatcher: WindowActivatedDispatcher)
  {.importc: "gpui_set_window_activated_dispatcher".}

proc gpui_on_window_activated_id*(window_id: uint32): uint8
  {.importc: "gpui_on_window_activated_id".}
  ## Opt `window_id` into activation delivery; 1 if the window exists.

proc gpui_notify_window_activation*(window_id: uint32; active: uint8): uint8
  {.importc: "gpui_notify_window_activation".}
  ## Bridging, like `gpui_notify_window_state`: the platform's activation
  ## report as it happens, frame or no frame. An `active` of 0 makes the next
  ## active state sample an activation even if no sample saw the window
  ## inactive (a window on another workspace draws nothing while the user is
  ## away). Dispatches nothing itself; 1 if the window exists.

proc gpui_notify_window_state*(window_id: uint32; decorations, tiling,
                               controls, maximized, active: uint8;
                               button_layout: cstring)
  {.importc: "gpui_notify_window_state".}
  ## Record a chrome state as if the window reported it (tests, bridging).

# --- GWIN: identity, minimum size, initial state, title ---

proc gpui_add_font_file*(path: cstring): uint8
  {.importc: "gpui_add_font_file".}
  ## Before `gpui_launch`: register a TrueType/OpenType file so `font-family`
  ## can name its family. 1 on success, 0 if unreadable.

proc gpui_font_report*(): pointer
  {.importc: "gpui_font_report".}
  ## What the text system RESOLVED for the faces this process draws in, as
  ## JSON; nil before a launch has registered fonts. Free with
  ## `gpui_free_string`. Also written to `GPUI_FONT_REPORT_PATH` when set.

proc gpui_launch_window_id*(): uint32
  {.importc: "gpui_launch_window_id".}
  ## The window `gpui_launch` is opening: valid inside the root builder and
  ## while the loop runs, 0 otherwise.

proc gpui_set_app_id*(app_id: cstring)
  {.importc: "gpui_set_app_id".}
  ## Before `gpui_launch`.

proc gpui_set_min_window_size*(width, height: cdouble)
  {.importc: "gpui_set_min_window_size".}
  ## Before `gpui_launch`. Non-positive clears it.

proc gpui_set_initial_window_state*(maximized: uint8)
  {.importc: "gpui_set_initial_window_state".}
  ## Before `gpui_launch`.

proc gpui_set_window_title*(window_id: uint32; title: cstring): uint8
  {.importc: "gpui_set_window_title".}

# --- GWIN: window operations from outside a title-bar press ---

proc gpui_window_minimize*()
  {.importc: "gpui_window_minimize".}

proc gpui_window_toggle_maximize*()
  {.importc: "gpui_window_toggle_maximize".}

proc gpui_window_toggle_fullscreen*()
  {.importc: "gpui_window_toggle_fullscreen".}

proc gpui_window_request_close*()
  {.importc: "gpui_window_request_close".}
  ## Close through the normal close path: the close callback decides.

proc gpui_reset_windows*()
  {.importc: "gpui_reset_windows".}

# ===========================================================================
# Render plan inspection
# ===========================================================================

proc gpui_set_window_cursor*(name: cstring)
  {.importc: "gpui_set_window_cursor".}
  ## The cursor that wins over every element's own: a CSS name, or `""` to
  ## clear it.

proc gpui_window_cursor*(): pointer
  {.importc: "gpui_window_cursor".}
  ## The window-level cursor now set, `""` for none. Free with
  ## `gpui_free_string`.

proc gpui_render_plan_json*(root: GpuiElement): pointer
  {.importc: "gpui_render_plan_json".}

proc gpui_drawn_style*(node: GpuiElement): pointer
  {.importc: "gpui_drawn_style".}
  ## The style `node` is drawn with, as text. Nil in a build without GPUI.
  ## Free with `gpui_free_string`.

proc gpui_free_string*(p: pointer)
  {.importc: "gpui_free_string".}

proc gpui_render_plan_element_count*(root: GpuiElement): uint32
  {.importc: "gpui_render_plan_element_count".}

proc gpui_verify_render_plan*(root: GpuiElement): uint8
  {.importc: "gpui_verify_render_plan".}

# --- RS-M14 Phase 2: headless RGBA rendering via Zed's HeadlessAppContext ---
#
# Only exported when the shim is built with `--features gpui-headless`.
# Returns 0 on success and writes the RGBA8888 pixel-buffer ptr +
# byte count to the caller's out pointers. The buffer is owned by
# the shim and MUST be released via `gpui_free_pixels(p, len)`.
# On error returns a non-zero code and writes (nil, 0) to the
# out pointers, so naive cleanup paths remain safe.
#
# Error codes (matching `gpui_headless::ErrorCode`):
#   1 - InvalidArgs (zero dims, scale <= 0, null out-params)
#   2 - RendererUnavailable (Linux: current_headless_renderer returned None)
#   3 - WindowOpenFailed
#   4 - CaptureFailed (Window::render_to_image error)
#   5 - SizeMismatch
#   6 - Panic (caught across the FFI boundary)

proc gpui_render_to_pixels*(width: cuint; height: cuint; scale: cfloat;
                             outPtr: ptr ptr uint8;
                             outLen: ptr csize_t): cint
  {.importc: "gpui_render_to_pixels".}

proc gpui_free_pixels*(p: ptr uint8; len: csize_t)
  {.importc: "gpui_free_pixels".}

# RS-M14 Phase 2: callers that build the shadow tree without going through
# `gpui_launch` (e.g. the streaming adapter in isonim-render-serve) must
# call this before `gpui_render_to_pixels` so the headless renderer finds
# the correct tree root. Passing nil resets to NULL.
proc gpui_set_root_element*(handle: GpuiElement)
  {.importc: "gpui_set_root_element".}

# --- EMC2-M1: dedicated GPUI render thread (async API) ---
#
# The async API moves ``Window::render_to_image`` + the deferred-draw pump
# off the bridge's async ``frameLoop`` thread onto a dedicated worker
# thread that lazily constructs and reuses ``HeadlessAppContext`` across
# frames. The bridge submits frame N+1 immediately and polls for frame
# N-1 on the next tick; if the result is not yet ready, the bridge emits
# the previous frame again (smoother than blocking on the synchronous
# ~41 ms ``render_to_image`` wait).
#
# Token semantics:
#   * ``gpui_render_submit_async`` returns 0 on submission failure and a
#     non-zero monotonic token otherwise.
#   * ``gpui_render_try_take`` consumes a token on Ready / Failed /
#     UnknownToken; leaves it alive on Pending.
#
# Try-take return codes:
#   *  0 (TakeReady)       — render complete; ptr/len carry RGBA bytes.
#                            Release via ``gpui_free_pixels``.
#   *  1 (TakePending)     — still in flight; ptr/len are (nil, 0).
#   * -1 to -6             — negation of the per-render ``ErrorCode``
#                            (1=InvalidArgs … 6=Panic). Token consumed.
#   * -100 (UnknownToken)  — token never submitted, already taken, or
#                            expired. Token consumed.

proc gpui_render_submit_async*(width: cuint; height: cuint;
                                scale: cfloat): cuint
  {.importc: "gpui_render_submit_async".}

proc gpui_render_try_take*(token: cuint;
                            outPtr: ptr ptr uint8;
                            outLen: ptr csize_t): cint
  {.importc: "gpui_render_try_take".}

proc gpui_render_cancel*(token: cuint)
  {.importc: "gpui_render_cancel".}

# ERV-M3: story-generation guard.
#
# Bump the shared story / tree generation counter inside the shim
# BEFORE mutating the GPUI shadow tree (i.e. inside the Nim
# adapter's ``select-story`` handler). Render requests submitted
# at an earlier generation are dropped by ``gpui_render_try_take``
# with the new ``GpuiRenderTakeStale`` (2) sentinel — preventing
# the prior story's pixels from being painted after the switch.
#
# Returns the new (post-bump) generation value. No handle parameter:
# the shim's render worker is a single global so the counter is
# process-wide.
proc gpui_bump_generation*(): uint64
  {.importc: "gpui_bump_generation".}

# PLAT-50 (CodeTracer): the system clipboard, for a click that copies
# (`clipboard.rs`): the text is taken by GPUI's platform clipboard on the next
# frame; the last text written is readable back.
proc gpui_write_clipboard*(text: cstring) {.importc: "gpui_write_clipboard".}
proc gpui_clipboard_text*(buf: pointer; bufLen: uint64): uint64
  {.importc: "gpui_clipboard_text".}

{.pop.}

const
  GpuiRenderTakeReady*        = cint(0)
  GpuiRenderTakePending*      = cint(1)
  GpuiRenderTakeStale*        = cint(2)
    ## ERV-M3: the in-flight render was submitted at an older
    ## generation (a story-switch bumped the counter after
    ## ``gpui_render_submit_async`` snapshotted it). Bytes were
    ## freed by the shim; the token is consumed. Treat like
    ## Pending — submit a fresh render against the current tree.
  GpuiRenderTakeUnknownToken* = cint(-100)
