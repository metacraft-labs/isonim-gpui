## Compile-time verification of every GPUI binding.
##
## This test checks that every binding in bindings.nim has the correct
## signature (parameter types, return types, callback types). It does NOT
## link against the Rust shim — it only verifies compile-time correctness.
##
## PLAT-19: the header used to read "all 40 bindings" and the file named
## **40** of the 53 that `bindings.nim` then declared — a completeness
## claim that nothing checked, so **thirteen** bindings had never been
## verified by the file whose entire subject is verifying them (trap 6:
## the subject of a scan is a claim). Measured over HEAD's two files by
## both available counting rules — occurrence of `name(`, and occurrence
## of the bare identifier — which agree; the thirteen are
## `gpui_add_event_listener_id`, `gpui_bump_generation`,
## `gpui_free_pixels`, `gpui_free_string`, `gpui_render_cancel`,
## `gpui_render_plan_element_count`, `gpui_render_plan_json`,
## `gpui_render_submit_async`, `gpui_render_to_pixels`,
## `gpui_render_try_take`, `gpui_set_event_dispatcher`,
## `gpui_set_root_element` and `gpui_verify_render_plan`. (An earlier
## draft said 41 and twelve.) The number is no longer written down
## anywhere as a claim about coverage. The
## `static` block below READS `bindings.nim` at compile time, extracts
## every exported `proc`, and requires each name to occur in THIS file —
## so adding a binding without verifying it is a compile error, and a
## reader who deletes one from here finds out immediately.
##
## The floor matters as much as the comparison (traps 4 / 6a): an
## extractor that stopped matching would yield an empty name list, and
## "every name in the empty set occurs in this file" is a pass. The
## assertion below therefore requires a plausible population first.

import std/strutils
import isonim_gpui/bindings

const
  BindingsSrc = staticRead("../src/isonim_gpui/bindings.nim")
  SelfSrc = staticRead("test_bindings.nim")
  MinBindings = 40
    ## A floor, not the count. Deliberately below the current figure so
    ## adding an export does not fail here; exact agreement between the
    ## Rust exports and the Nim bindings is `tools/check_bindings.sh`'s
    ## job, and it is the only place that number lives.

proc exportedBindingNames(src: string): seq[string] {.compileTime.} =
  ## Every `proc <name>*` declared in bindings.nim.
  for rawLine in src.splitLines():
    let line = rawLine.strip()
    if not line.startsWith("proc "):
      continue
    let rest = line[5 .. ^1]
    var name = ""
    for c in rest:
      if c == '*':
        break
      elif c in IdentChars:
        name.add c
      else:
        name = ""
        break
    if name.len > 0 and rest.len > name.len and rest[name.len] == '*':
      result.add name

static:
  let names = exportedBindingNames(BindingsSrc)
  assert names.len >= MinBindings,
    "test_bindings: extracted only " & $names.len & " binding names from " &
    "bindings.nim (floor " & $MinBindings & "). The extractor has stopped " &
    "reading the file; every check below would pass vacuously."
  # A planted control on the extractor: a name that is definitely there.
  assert "gpui_create_element" in names,
    "test_bindings: the extractor did not find gpui_create_element"
  var unverified: seq[string]
  for n in names:
    # `SelfSrc` contains this very assertion loop, so match on a call
    # form (`name(`) rather than on the bare identifier — otherwise the
    # list literal below would satisfy itself.
    if (n & "(") notin SelfSrc:
      unverified.add n
  assert unverified.len == 0,
    "test_bindings: these bindings are declared but never exercised here: " &
    unverified.join(", ")

# ---------------------------------------------------------------------------
# Type aliases for readability
# ---------------------------------------------------------------------------
type E = GpuiElement

static:
  # --- 13 RendererBackend procs ---
  assert compiles(gpui_create_element("div".cstring))
  assert compiles(gpui_create_text_node("hello".cstring))

  var e: E
  assert compiles(gpui_append_child(e, e))
  assert compiles(gpui_insert_before(e, e, e))
  assert compiles(gpui_remove_child(e, e))
  assert compiles(gpui_set_attribute(e, "name".cstring, "val".cstring))
  assert compiles(gpui_remove_attribute(e, "name".cstring))
  assert compiles(gpui_set_text_content(e, "text".cstring))
  assert compiles(gpui_set_style(e, "color".cstring, "red".cstring))

  var cb: EventCallback
  assert compiles(gpui_add_event_listener(e, "click".cstring, cb))
  assert compiles(gpui_first_child(e))
  assert compiles(gpui_next_sibling(e))
  assert compiles(gpui_parent_node(e))

  # --- Window / event loop ---
  var rb: RootBuilderCallback
  assert compiles(gpui_launch("title".cstring, 800.0.cdouble, 600.0.cdouble, rb))
  assert compiles(gpui_dispatch_event(e, "click".cstring))

  # --- Memory management ---
  assert compiles(gpui_destroy_element(e))
  assert compiles(gpui_destroy_tree(e))

  # --- Debugging / testing ---
  assert compiles(gpui_reset_tree())
  assert compiles(gpui_tree_node_count())

  # --- Tree inspection ---
  assert compiles(gpui_child_count(e))
  assert compiles(gpui_get_text_content(e, nil, 0.uint64))
  assert compiles(gpui_get_attribute(e, "name".cstring, nil, 0.uint64))
  assert compiles(gpui_has_attribute(e, "name".cstring))
  assert compiles(gpui_get_style(e, "color".cstring, nil, 0.uint64))
  assert compiles(gpui_nth_child(e, 0.uint64))
  assert compiles(gpui_get_tag(e, nil, 0.uint64))
  # The whole subtree in one call, and an id from it back to a handle.
  assert compiles(gpui_snapshot_tree(e, nil, 0.uint64))
  assert compiles(block:
    var x: uint64 = gpui_snapshot_tree(e, nil, 0.uint64))
  assert compiles(block:
    var x: E = gpui_element_of_node_id(0.uint64))
  assert compiles(gpui_get_element_kind(e))

  # --- Window management ---
  assert compiles(gpui_create_window("title".cstring, 800.0.cdouble, 600.0.cdouble))
  assert compiles(gpui_show_window(1.uint32))
  assert compiles(gpui_close_window(1.uint32))
  assert compiles(gpui_destroy_window(1.uint32))
  assert compiles(gpui_window_state(1.uint32))
  assert compiles(gpui_window_width(1.uint32))
  assert compiles(gpui_window_height(1.uint32))
  assert compiles(gpui_request_repaint())
  assert compiles(gpui_take_repaint_request())

  # --- RS-M14b: shutdown ---
  assert compiles(gpui_quit())
  assert compiles(gpui_quit_after_ms(1000.uint32))
  assert compiles(gpui_quit_requested())
  assert compiles(gpui_set_tick(5000'u32, nil))

  var rcb: ResizeCallback
  var fcb: FocusCallback
  var ccb: CloseCallback
  assert compiles(gpui_on_resize(1.uint32, rcb))
  assert compiles(gpui_on_focus(1.uint32, fcb))
  assert compiles(gpui_on_close(1.uint32, ccb))
  assert compiles(gpui_notify_resize(1.uint32, 800.0.cdouble, 600.0.cdouble))
  assert compiles(gpui_notify_focus(1.uint32, 1.uint8))
  assert compiles(gpui_reset_windows())

  # --- GWIN: window chrome state, identity, launch options ---
  #
  # Behaviour: `tests/test_window_environment.nim` and `window.rs`'s tests.
  var sd: WindowStateDispatcher
  assert compiles(gpui_window_decorations(1.uint32))
  assert compiles(gpui_window_tiling(1.uint32))
  assert compiles(gpui_window_controls(1.uint32))
  assert compiles(gpui_window_is_maximized(1.uint32))
  assert compiles(gpui_window_is_active(1.uint32))
  assert compiles(gpui_window_button_layout(1.uint32))
  assert compiles(gpui_set_window_state_dispatcher(sd))
  assert compiles(gpui_on_window_state_id(1.uint32))
  var ad: WindowActivatedDispatcher
  assert compiles(gpui_set_window_activated_dispatcher(ad))
  assert compiles(gpui_on_window_activated_id(1.uint32))
  assert compiles(gpui_notify_window_activation(1.uint32, 0.uint8))
  assert compiles(gpui_notify_window_state(1.uint32, 1.uint8, 0.uint8,
                                           15.uint8, 0.uint8, 1.uint8,
                                           ":close".cstring))
  assert compiles(gpui_launch_window_id())
  assert compiles(gpui_add_font_file("font.ttf".cstring))
  assert compiles(gpui_set_app_id("codetracer".cstring))
  assert compiles(gpui_set_min_window_size(1050.0.cdouble, 600.0.cdouble))
  assert compiles(gpui_set_initial_window_state(1.uint8))
  assert compiles(gpui_set_window_title(1.uint32, "title".cstring))
  assert compiles(gpui_window_minimize())
  assert compiles(gpui_window_toggle_maximize())
  assert compiles(gpui_window_toggle_fullscreen())
  assert compiles(gpui_window_request_close())

  # --- PLAT-50: the system clipboard (`clipboard.rs`) ---
  var clip: array[16, char]
  assert compiles(gpui_write_clipboard("text".cstring))
  assert compiles(gpui_clipboard_text(addr clip[0], 16.uint64))

  # --- PLAT-42: frame and key-latency statistics ---
  #
  # The per-frame render time and the key-to-frame latency the windowed
  # shim records (`frame_stats.rs`); its behaviour is that module's unit test.
  assert compiles(gpui_frame_count())
  assert compiles(gpui_frame_ns(0.uint64))
  assert compiles(gpui_key_latency_count())
  assert compiles(gpui_key_latency_ns(0.uint64))
  assert compiles(gpui_frame_stats_reset())
  # Each frame's work (nodes visited, plans rebuilt, elements built, cached
  # subtrees reused and rendered); its behaviour is the same unit test's and
  # `tests/frame_work_probe.rs`'s.
  var work: array[5, uint64]
  assert compiles(gpui_frame_work(0.uint64, addr work))

  # --- Laid-out bounds, image pixels and the window-level cursor ---
  var xywh: array[4, float64]
  assert compiles(gpui_layout_bounds(nil, addr xywh))
  assert compiles(gpui_layout_bounds_reset())
  assert compiles(gpui_drawn_text(nil, nil, 0'u64))
  assert compiles(gpui_drawn_text_reset())
  assert compiles(gpui_set_image_rgba(nil, nil, 0.csize_t, 0'u32, 0'u32))
  assert compiles(gpui_set_window_cursor(cstring""))
  assert compiles(gpui_window_cursor())

  # --- Element event dispatcher (the element-callback registry) ---
  var disp: proc(callbackId: int32; payload: ptr GpuiEventPayload) {.cdecl.}
  assert compiles(gpui_set_event_dispatcher(disp))
  assert compiles(gpui_add_event_listener_id(e, "click".cstring, 1.int32))

  # --- PLAT-38: payload-carrying delivery, and element focus ---
  #
  # The SIGNATURES, checked the way every other binding here is. The
  # BEHAVIOUR is `tests/test_input_focus.nim`'s, which links the shim.
  var pay: GpuiEventPayload
  assert compiles(gpui_event_payload_layout(0.uint32))
  assert compiles(gpui_dispatch_event_with(e, "keydown".cstring, addr pay))
  assert compiles(gpui_dispatch_key_to_focus("keydown".cstring, addr pay))
  assert compiles(gpui_last_event_key(e, nil, 0.uint64))
  assert compiles(gpui_last_event_name(e, nil, 0.uint64))
  assert compiles(gpui_last_event_modifiers(e))
  assert compiles(gpui_last_event_kind(e))
  assert compiles(gpui_last_event_repeat(e))
  assert compiles(gpui_last_event_seq(e))

  # --- The frame counter and its per-frame callback (9c36775) ---
  #
  # Their signatures, as above; the drawn-frame behaviour is the window
  # lanes'. Declared without a call here, they failed this suite's
  # every-binding-exercised check on their own.
  assert compiles(gpui_frames_drawn())
  assert compiles(gpui_on_frame_drawn(nil))
  assert compiles(gpui_event_delivery_count(e))
  assert compiles(gpui_set_focusable(e, 1.uint8))
  assert compiles(gpui_is_focusable(e))
  assert compiles(gpui_focus_element(e))
  assert compiles(gpui_blur_element(e))
  assert compiles(gpui_is_focused(e))
  assert compiles(gpui_focused_element())
  assert compiles(gpui_focused_count())
  assert compiles(gpui_set_focus_trap(e, 1.uint8))
  assert compiles(gpui_focus_trap_element())
  assert compiles(gpui_focusable_count())
  assert compiles(gpui_focusable_at(0.uint64))
  assert compiles(gpui_focus_next())
  assert compiles(gpui_focus_prev())
  # The two-call sizing protocol answers a BYTE COUNT, not a handle, and the
  # focus queries answer widths a caller will compare against 0 or 1. Both
  # are asserted by TYPE, because a binding whose return type drifted would
  # still `compiles`.
  assert compiles(block:
    var n: uint64 = gpui_last_event_seq(e))
  assert compiles(block:
    var n: uint32 = gpui_dispatch_event_with(e, "keydown".cstring, addr pay))
  assert compiles(block:
    var n: uint8 = gpui_focus_element(e))

  # --- PLAT-19: window lifecycle dispatchers (the window registry) ---
  var wrd: WindowResizeDispatcher
  var wfd: WindowFocusDispatcher
  var wcd: WindowCloseDispatcher
  assert compiles(gpui_set_window_resize_dispatcher(wrd))
  assert compiles(gpui_set_window_focus_dispatcher(wfd))
  assert compiles(gpui_set_window_close_dispatcher(wcd))
  assert compiles(gpui_on_resize_id(1.uint32))
  assert compiles(gpui_on_focus_id(1.uint32))
  assert compiles(gpui_on_close_id(1.uint32))
  assert compiles(block:
    var x: uint8 = gpui_on_resize_id(1.uint32))
  assert compiles(block:
    var x: uint8 = gpui_on_focus_id(1.uint32))
  assert compiles(block:
    var x: uint8 = gpui_on_close_id(1.uint32))

  # --- Render plan inspection ---
  assert compiles(gpui_render_plan_json(e))
  assert compiles(gpui_free_string(nil))
  assert compiles(block:
    var x: pointer = gpui_drawn_style(e))
  # Declared by 06acc9f without a check here, which left this file red
  # (the completeness scan above names it); covered alongside the free.
  assert compiles(block:
    var x: pointer = gpui_font_report())
  assert compiles(gpui_render_plan_element_count(e))
  assert compiles(gpui_verify_render_plan(e))
  assert compiles(block:
    var x: uint32 = gpui_render_plan_element_count(e))
  assert compiles(block:
    var x: uint8 = gpui_verify_render_plan(e))

  # --- Headless RGBA rendering (RS-M14 / EMC2-M1) ---
  var pxPtr: ptr uint8
  var pxLen: csize_t
  assert compiles(gpui_render_to_pixels(1.cuint, 1.cuint, 1.0.cfloat,
                                        addr pxPtr, addr pxLen))
  assert compiles(gpui_free_pixels(pxPtr, pxLen))
  assert compiles(gpui_set_root_element(e))
  assert compiles(gpui_render_submit_async(1.cuint, 1.cuint, 1.0.cfloat))
  assert compiles(gpui_render_try_take(1.cuint, addr pxPtr, addr pxLen))
  assert compiles(gpui_render_cancel(1.cuint))
  assert compiles(gpui_bump_generation())
  assert compiles(block:
    var x: cint = gpui_render_to_pixels(1.cuint, 1.cuint, 1.0.cfloat,
                                        addr pxPtr, addr pxLen))
  assert compiles(block:
    var x: cuint = gpui_render_submit_async(1.cuint, 1.cuint, 1.0.cfloat))
  assert compiles(block:
    var x: cint = gpui_render_try_take(1.cuint, addr pxPtr, addr pxLen))
  assert compiles(block:
    var x: uint64 = gpui_bump_generation())

  # Node identity. Not redundant with the handle pointer: every child /
  # parent accessor mints a fresh Box, so two handles to one node are
  # different pointers and `==` cannot be used to ask "same node?".
  assert compiles(gpui_node_id(e))
  assert compiles(block:
    var x: uint64 = gpui_node_id(e))

  # --- Return type checks (via compiles + assignment) ---
  # Verify functions that return GpuiElement
  assert compiles(block:
    var x: E = gpui_create_element("div".cstring))
  assert compiles(block:
    var x: E = gpui_create_text_node("hello".cstring))
  assert compiles(block:
    var x: E = gpui_first_child(e))
  assert compiles(block:
    var x: E = gpui_next_sibling(e))
  assert compiles(block:
    var x: E = gpui_parent_node(e))
  assert compiles(block:
    var x: E = gpui_nth_child(e, 0.uint64))

  # Verify functions that return uint64
  assert compiles(block:
    var x: uint64 = gpui_tree_node_count())
  assert compiles(block:
    var x: uint64 = gpui_child_count(e))
  assert compiles(block:
    var x: uint64 = gpui_get_text_content(e, nil, 0.uint64))
  assert compiles(block:
    var x: uint64 = gpui_get_attribute(e, "".cstring, nil, 0.uint64))
  assert compiles(block:
    var x: uint8 = gpui_has_attribute(e, "".cstring))
  assert compiles(block:
    var x: uint64 = gpui_get_style(e, "".cstring, nil, 0.uint64))
  assert compiles(block:
    var x: uint64 = gpui_get_tag(e, nil, 0.uint64))

  # Verify functions that return uint8
  assert compiles(block:
    var x: uint8 = gpui_get_element_kind(e))
  assert compiles(block:
    var x: uint8 = gpui_show_window(1.uint32))
  assert compiles(block:
    var x: uint8 = gpui_close_window(1.uint32))
  assert compiles(block:
    var x: uint8 = gpui_window_state(1.uint32))
  assert compiles(block:
    var x: uint8 = gpui_take_repaint_request())
  assert compiles(block:
    var x: uint8 = gpui_quit_requested())
  assert compiles(block:
    var x: uint8 = gpui_has_window_backend())

  # Verify functions that return uint32
  assert compiles(block:
    var x: uint32 = gpui_create_window("t".cstring, 1.0.cdouble, 1.0.cdouble))

  # Verify functions that return cdouble
  assert compiles(block:
    var x: cdouble = gpui_window_width(1.uint32))
  assert compiles(block:
    var x: cdouble = gpui_window_height(1.uint32))

echo "test_bindings: every binding declared in bindings.nim is verified at compile time"
