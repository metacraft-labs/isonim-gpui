## GpuiRenderer — implements IsoNim's RendererBackend backed by GPUI,
## Zed's GPU-accelerated UI framework, via the Rust FFI shim.
##
## This module wraps the raw C bindings in bindings.nim into the
## high-level proc signatures that checkRendererBackend expects.
##
## Design:
## - HTML-like tags are mapped to GPUI element names (div, text, img)
## - CSS-like style properties are mapped to GPUI's Tailwind-inspired styling
## - HTML attributes are mapped to GPUI-appropriate attributes
## - Event listeners use a callback registry + cdecl trampoline bridge
##
## GPUI uses a Tailwind-inspired styling system with methods like
## .bg(), .text_color(), .w(), .h(), .flex(), etc. The Rust shim
## translates the string-based style properties into these calls.

import std/[strutils, tables]
import isonim_gpui/bindings

# Re-export GpuiElement so users only need to import renderer.
export bindings.GpuiElement

type
  GpuiRenderer* = object
    ## Renderer backend that delegates to GPUI via FFI.

const inlineTextRunsAttribute* = "data-inline-text-runs"
  ## Declares an element an INLINE FORMATTING CONTEXT: its text-only children
  ## are drawn as ONE piece of text carrying a colour per span, rather than as
  ## one text element per span.
  ##
  ## Give it to a container whose children are spans of differently coloured
  ## text on one line — a syntax-highlighted row of code is the motivating
  ## case. A GPUI text element rounds its width up to a whole logical pixel,
  ## so one element per span applies that rounding once per span and the
  ## error accumulates along the row; fused, the row is rounded once, which
  ## is what a browser's inline layout does.
  ##
  ## THE FUSION SAFETY RULE. A child fuses only when it is plain text: no
  ## handler, no window region, and no style beyond `color`, `font-weight`
  ## and `flex-shrink`, tested by difference from the default style so a
  ## style the renderer learns later keeps its own element rather than
  ## fusing silently. A style may join that set only when (1) the fused
  ## element can state it per span and (2) the unfused path already draws
  ## it, so that fusing changes where glyphs land and nothing else.
  ##
  ## One box property passes that test, under a condition: a child's own
  ## HORIZONTAL padding (`padding-left` / `padding-right`, each a
  ## non-negative px length) fuses when THIS ELEMENT declares
  ## `white-space: nowrap` (or `pre`) and declares no `text-overflow`. The
  ## renderer then draws the run with an element that leaves exactly the
  ## padded gap between the text either side of it — snapped to the device
  ## pixel grid as the unfused padding is — and still rounds the run once,
  ## so the gap is kept and only the rounding goes. The one-line condition
  ## is required because that element draws one line and never truncates:
  ## a context that may wrap or elide keeps a padded child as its own
  ## element, as does a padding that is not a px length, the `padding`
  ## shorthand, vertical padding, margins and every other box style.
  ## A text-overflow inherited from an ancestor is not seen by the rule, so
  ## do not declare a one-line context inside an eliding one.
  ##
  ## A child that does not qualify keeps its own element, and only runs of
  ## two or more adjacent plain spans are fused. A container that puts
  ## something between its children — a `gap` or a `space-*`
  ## `justify-content` — is not fused at all, because fusing would delete
  ## that spacing. Nor is a container that is not drawn as a flex row
  ## (`display: flex`, or `flex-direction: row`): a column, or a container
  ## with no flex layout, stacks its children, and fusing would draw them
  ## on one line. The declaration is therefore safe to leave in place.

# ===========================================================================
# Tag mapping: HTML tags -> GPUI element model
# ===========================================================================
#
# GPUI's element model is based on:
# - div() — flexbox container (the primary layout primitive)
# - text() / StyledText — text rendering
# - img() — image rendering
# - svg() — SVG rendering
#
# Most HTML container-like tags map to div(), text tags map to "text".

const tagMap = {
  # Generic containers -> div
  "div": "div",
  "section": "div",
  "article": "div",
  "main": "div",
  "aside": "div",
  "nav": "div",
  "header": "div",
  "footer": "div",
  "form": "div",
  "details": "div",
  "summary": "div",
  "fieldset": "div",

  # Text elements -> pass through original HTML tag so Rust classifies as TextContainer
  "span": "span",
  "p": "p",
  "h1": "h1",
  "h2": "h2",
  "h3": "h3",
  "h4": "h4",
  "h5": "h5",
  "h6": "h6",
  "label": "label",
  "strong": "strong",
  "em": "em",
  "small": "small",
  "code": "code",
  "pre": "pre",

  # Interactive -> div (with event handling)
  "button": "div",
  "input": "div",
  "textarea": "div",
  "select": "div",

  # Lists -> div
  "ul": "div",
  "ol": "div",
  "li": "div",

  # Media
  "img": "img",
  "svg": "svg",
}.toTable

proc mapTag(tag: string): string =
  ## Map an HTML-like tag to the corresponding GPUI element name.
  ## Unknown tags pass through as-is (allows using GPUI-native names directly).
  if tag in tagMap:
    tagMap[tag]
  else:
    tag

# ===========================================================================
# Style mapping: CSS properties -> GPUI style properties
# ===========================================================================
#
# GPUI uses a Tailwind-inspired styling API:
# - Dimensions: .w(), .h(), .min_w(), .max_w(), etc.
# - Spacing: .p(), .px(), .py(), .m(), .mx(), .my()
# - Colors: .bg(), .text_color(), .border_color()
# - Layout: .flex(), .flex_row(), .flex_col(), .items_center(), .justify_center()
# - Typography: .text_size(), .font_weight(), .font_family()
#
# The Rust shim receives string property names and values, then maps them
# to the appropriate GPUI method calls.

const stylePropertyMap = {
  # Dimensions
  "width": "width",
  "height": "height",
  "min-width": "min_width",
  "max-width": "max_width",
  "min-height": "min_height",
  "max-height": "max_height",

  # Spacing
  "padding": "padding",
  "padding-top": "padding_top",
  "padding-bottom": "padding_bottom",
  "padding-left": "padding_left",
  "padding-right": "padding_right",
  "margin": "margin",
  "margin-top": "margin_top",
  "margin-bottom": "margin_bottom",
  "margin-left": "margin_left",
  "margin-right": "margin_right",

  # Colors
  "background-color": "bg",
  "background": "bg",
  "color": "text_color",
  "mask-image": "mask_image",   # `background` painted through an SVG's alpha

  # Typography
  "font-size": "text_size",
  "font-family": "font_family",
  "font-weight": "font_weight",
  "font-style": "font_style",
  "font-variant-numeric": "font_variant_numeric",  # OpenType figure features (`tnum`)
  "letter-spacing": "letter_spacing",  # space after each character (`SpacedText`)
  "text-align": "text_align",
  "line-height": "line_height",

  # Layout
  "flex-direction": "flex_direction",
  "align-items": "align_items",
  "justify-content": "justify_content",
  "gap": "gap",
  "flex-grow": "flex_grow",
  "flex-shrink": "flex_shrink",
  "flex-basis": "flex_basis",

  # Border
  "border": "border",
  "border-radius": "corner_radius",
  "border-color": "border_color",
  "border-width": "border_width",

  # Misc
  "overflow": "overflow",
  "opacity": "opacity",
  "cursor": "cursor",

  # Shadow
  "box-shadow": "shadow",
}.toTable

proc mapStyleProperty(prop: string): string =
  if prop in stylePropertyMap:
    stylePropertyMap[prop]
  else:
    prop

proc mapStyleValue(prop, value: string): string =
  ## Map a CSS-like style value to GPUI's expected format.
  case prop
  of "flex-direction":
    case value
    of "row", "row-reverse": "row"
    of "column", "column-reverse": "col"
    else: value
  of "align-items":
    case value
    of "flex-start", "start": "start"
    of "flex-end", "end": "end"
    of "center": "center"
    of "stretch": "stretch"
    else: value
  of "justify-content":
    case value
    of "flex-start", "start": "start"
    of "flex-end", "end": "end"
    of "center": "center"
    of "space-between": "space_between"
    of "space-around": "space_around"
    of "space-evenly": "space_evenly"
    else: value
  else:
    value

# ===========================================================================
# Attribute mapping
# ===========================================================================

proc mapAttributeName(name: string): string =
  ## **THE IDENTITY, AND PLAT-38 MADE IT ONE.**
  ##
  ## This used to carry `of "disabled": "enabled"`, and `mapAttributeValue`
  ## below used to answer the LITERAL `"false"` for that name whatever the
  ## caller passed. Between them, `setAttribute(el, "disabled", "false")`
  ## stored `enabled="false"` — recording the element as DISABLED when the
  ## caller had said it was not — and `getAttribute(el, "disabled")` answered
  ## `""`, because `getAttribute` never mapped and the stored key was the
  ## other word. That is gap `PLAT21-VG2`, filed by `codetracer`'s PLAT-21
  ## against twelve vocabulary entries, and closing it is one of PLAT-38's
  ## three deliverables.
  ##
  ## **The function is kept rather than deleted, and that is a judgement
  ## call worth seeing.** Every arm was already the identity except the one
  ## that was wrong, so the honest replacement is `name`. It stays because it
  ## is the seam where a future renderer-specific rename would go, and
  ## because deleting it would make the diff a rename of two call sites
  ## instead of a repair anybody can read. It is now provably total: a
  ## round-trip assertion over every name a caller writes is in
  ## `tests/test_renderer.nim`, and the mutation arm that reintroduces the
  ## rewrite must redden it.
  name

proc mapAttributeValue(name, value: string): string =
  ## The identity. See `mapAttributeName` — the `disabled` constant-fold
  ## that lived here is `PLAT21-VG2`'s second half.
  ##
  ## A value mapping that inverted `disabled` into an `enabled` polarity —
  ## the remedy `gpui_gaps.nim` originally proposed — was considered and
  ## REJECTED. It would still mean `getAttribute(el, "disabled")` reading a
  ## key nobody wrote, so the round trip the deliverable asks for
  ## (*"an attribute round-trips under the name it was written with"*) would
  ## still fail; and the DOM, which is the medium the vocabulary's `data-*`
  ## facts were shaped against, keeps what it is given. Storing what the
  ## caller wrote is the smaller contract and the one a gate can state.
  discard name
  value

# ===========================================================================
# Event callback bridge — dynamic callback ID registry
# ===========================================================================
#
# Instead of a fixed pool of cdecl trampolines, we maintain a Table[int32, proc()]
# keyed by monotonically increasing callback IDs. A single global dispatcher
# (registered once with the Rust shim) looks up and invokes the closure.

type
  GpuiModifier* = enum
    ## The five modifiers GPUI itself distinguishes (`gpui::Modifiers`), in
    ## that struct's own declaration order so the mapping is a transcription
    ## rather than a decision.
    gmControl
    gmAlt
    gmShift
    gmPlatform
    gmFunction

  GpuiModifiers* = set[GpuiModifier]

  GpuiEventKind* = enum
    gekOther
    gekKeyDown
    gekKeyUp
    gekPointerDown     ## `mousedown`: the left button, at `pointerOf`
    gekPointerMove     ## `mousemove`
    gekPointerUp       ## `mouseup`
    gekWheel           ## `wheel`: `pointerOf` also carries the delta
    gekContextMenu     ## `contextmenu`: the RIGHT button, at `pointerOf`
    gekAuxDown         ## `auxdown`: the MIDDLE button, at `pointerOf`
    gekModifiers       ## `modifierschange`: the held modifiers changed (a
                       ## modifier pressed or released ALONE); `modifiers` is
                       ## the new set, `key` is empty

  GpuiEvent* = object
    ## **What a handler is handed. PLAT-38's whole point.**
    ##
    ## The key is a BASE NAME plus a modifier SET — never a rendered
    ## `"Shift+F10"`. `codetracer-specs/Testing/Verification-Harness-Traps.md`
    ## §25: a helper that silently drops a modifier it cannot spell hands you
    ## a test about a different key, and this workspace has already paid for
    ## that once. A modifier cannot fall out of a set without the set
    ## changing, and the set is what the gate asserts.
    kind*: GpuiEventKind
    key*: string
    modifiers*: GpuiModifiers
    repeat*: bool
    timeMs*: uint32
      ## When the platform says the event happened, on the display server's
      ## millisecond clock (`GpuiEventPayload.timeMs`); 0 when unknown. A
      ## consumer timing a chord of quick keys compares these, because a busy
      ## window handles the same keys seconds apart.

  GpuiEventHandler* = proc(ev: GpuiEvent)

func toModifiers*(bits: uint32): GpuiModifiers =
  ## Bitmask -> set. **One direction, one function**: `fromModifiers` is its
  ## inverse and `tests/test_renderer.nim` asserts the round trip over the
  ## whole power set, because two independently written converters are two
  ## chances to drop the same bit (§30).
  if (bits and GpuiModControl) != 0: result.incl gmControl
  if (bits and GpuiModAlt) != 0: result.incl gmAlt
  if (bits and GpuiModShift) != 0: result.incl gmShift
  if (bits and GpuiModPlatform) != 0: result.incl gmPlatform
  if (bits and GpuiModFunction) != 0: result.incl gmFunction

func fromModifiers*(mods: GpuiModifiers): uint32 =
  for m in mods:
    result = result or (case m
      of gmControl: GpuiModControl
      of gmAlt: GpuiModAlt
      of gmShift: GpuiModShift
      of gmPlatform: GpuiModPlatform
      of gmFunction: GpuiModFunction)

func toEventKind*(raw: uint32): GpuiEventKind =
  case raw
  of GpuiEventKeyDown: gekKeyDown
  of GpuiEventKeyUp: gekKeyUp
  of GpuiEventPointerDown: gekPointerDown
  of GpuiEventPointerMove: gekPointerMove
  of GpuiEventPointerUp: gekPointerUp
  of GpuiEventPointerWheel: gekWheel
  of GpuiEventPointerContext: gekContextMenu
  of GpuiEventPointerAux: gekAuxDown
  of GpuiEventModifiers: gekModifiers
  else: gekOther

func fromEventKind*(k: GpuiEventKind): uint32 =
  case k
  of gekOther: GpuiEventOther
  of gekKeyDown: GpuiEventKeyDown
  of gekKeyUp: GpuiEventKeyUp
  of gekPointerDown: GpuiEventPointerDown
  of gekPointerMove: GpuiEventPointerMove
  of gekPointerUp: GpuiEventPointerUp
  of gekWheel: GpuiEventPointerWheel
  of gekContextMenu: GpuiEventPointerContext
  of gekAuxDown: GpuiEventPointerAux
  of gekModifiers: GpuiEventModifiers

type
  GpuiPointer* = object
    ## A pointer event's window position (logical pixels) and, for a wheel,
    ## its delta in pixels. `valid` is false for an event that is not a
    ## pointer event or whose payload could not be read.
    valid*: bool
    x*, y*: float
    dx*, dy*: float
    clickCount*: int
      ## A left or middle press: the platform's click count, 0 when absent.

func pointerOf*(ev: GpuiEvent): GpuiPointer =
  ## Decode the position the shim spelled into a pointer event's key
  ## (`input.rs`, `deliver_pointer`): `"x,y"`, `"x,y,count"` for a left or middle
  ## press (the platform's click count), or `"x,y,dx,dy"` for a wheel.
  if ev.kind notin {gekPointerDown, gekPointerMove, gekPointerUp, gekWheel,
                    gekContextMenu, gekAuxDown}:
    return GpuiPointer()
  let parts = ev.key.split(',')
  if parts.len notin {2, 3, 4}:
    return GpuiPointer()
  try:
    result = GpuiPointer(valid: true, x: parseFloat(parts[0]),
                         y: parseFloat(parts[1]))
    if parts.len == 3:
      result.clickCount = parseInt(parts[2])
    if parts.len == 4:
      result.dx = parseFloat(parts[2])
      result.dy = parseFloat(parts[3])
  except ValueError:
    return GpuiPointer()

proc readPayload*(p: ptr GpuiEventPayload): GpuiEvent =
  ## Decode what the shim handed us. A nil pointer is the honest encoding of
  ## "this event carried nothing", and decodes to a `gekOther` with an empty
  ## key rather than raising — a click is not a malformed key.
  if p == nil: return GpuiEvent(kind: gekOther)
  GpuiEvent(
    kind: toEventKind(p.kind),
    key: (if p.key == nil: "" else: $p.key),
    modifiers: toModifiers(p.modifiers),
    repeat: p.repeat != 0,
    timeMs: p.timeMs)

var callbackTable*: Table[int32, GpuiEventHandler]
var nextCallbackId*: int32 = 1
var dispatcherRegistered: bool = false

proc globalDispatcher(callbackId: int32; payload: ptr GpuiEventPayload) {.cdecl.} =
  if callbackId in callbackTable:
    callbackTable[callbackId](readPayload(payload))

proc ensureDispatcherRegistered() =
  if not dispatcherRegistered:
    gpui_set_event_dispatcher(globalDispatcher)
    dispatcherRegistered = true

proc registerCallback*(handler: GpuiEventHandler): int32 =
  ## Register a Nim closure and return its callback ID.
  ensureDispatcherRegistered()
  let id = nextCallbackId
  inc nextCallbackId
  callbackTable[id] = handler
  id

proc registerCallback*(handler: proc()): int32 =
  ## The payload-blind form, for listeners that only care THAT the event
  ## happened — a click handler, most of this repo's own tests, and every
  ## call site that predates PLAT-38. It is an overload rather than the only
  ## form so that a handler which needs the key can ask for it; before
  ## PLAT-38 there was no such form at all, which is `PLAT21-VG1`.
  registerCallback(proc(ev: GpuiEvent) =
    discard ev
    handler())

proc removeCallback*(id: int32) =
  ## Remove a callback from the registry by its ID.
  callbackTable.del(id)

proc resetCallbacks*() =
  callbackTable.clear()
  nextCallbackId = 1
  # Re-register the dispatcher to ensure it's always set after reset
  gpui_set_event_dispatcher(globalDispatcher)
  dispatcherRegistered = true

# ===========================================================================
# RendererBackend implementation (13 procs)
# ===========================================================================

proc createElement*(r: GpuiRenderer; tag: string): GpuiElement =
  let gpuiTag = mapTag(tag)
  gpui_create_element(gpuiTag.cstring)

proc createTextNode*(r: GpuiRenderer; text: string): GpuiElement =
  gpui_create_text_node(text.cstring)

proc appendChild*(r: GpuiRenderer; parent, child: GpuiElement) =
  gpui_append_child(parent, child)

proc insertBefore*(r: GpuiRenderer; parent, child, reference: GpuiElement) =
  gpui_insert_before(parent, child, reference)

proc removeChild*(r: GpuiRenderer; parent, child: GpuiElement) =
  gpui_remove_child(parent, child)

proc setAttribute*(r: GpuiRenderer; node: GpuiElement; name, value: string) =
  let gpuiName = mapAttributeName(name)
  let gpuiValue = mapAttributeValue(name, value)
  gpui_set_attribute(node, gpuiName.cstring, gpuiValue.cstring)

proc removeAttribute*(r: GpuiRenderer; node: GpuiElement; name: string) =
  let gpuiName = mapAttributeName(name)
  gpui_remove_attribute(node, gpuiName.cstring)

proc setTextContent*(r: GpuiRenderer; node: GpuiElement; text: string) =
  gpui_set_text_content(node, text.cstring)

proc setImageRgba*(r: GpuiRenderer; node: GpuiElement; pixels: string;
                   width, height: int): bool =
  ## Draw `pixels` — `width * height` RGBA8888 pixels — in `node`, an `img`
  ## element, stretched to its box. False (and the placeholder) when the
  ## bytes are not `width * height * 4` long.
  if width <= 0 or height <= 0 or pixels.len != width * height * 4:
    discard gpui_set_image_rgba(node, nil, 0, 0, 0)
    return false
  gpui_set_image_rgba(node, unsafeAddr pixels[0], csize_t(pixels.len),
                      uint32(width), uint32(height)) == 1

proc setStyle*(r: GpuiRenderer; node: GpuiElement; prop, value: string) =
  let gpuiProp = mapStyleProperty(prop)
  let gpuiValue = mapStyleValue(prop, value)
  gpui_set_style(node, gpuiProp.cstring, gpuiValue.cstring)

proc addEventListener*(r: GpuiRenderer; node: GpuiElement; event: string; handler: proc()) =
  let callbackId = registerCallback(handler)
  gpui_add_event_listener_id(node, event.cstring, callbackId)

proc addEventListener*(r: GpuiRenderer; node: GpuiElement; event: string;
                       handler: GpuiEventHandler) =
  ## **The payload-carrying overload — `PLAT21-VG1`'s remedy, taken.**
  ##
  ## The handler receives the event. Before PLAT-38 the only signature this
  ## renderer offered was `proc()`, so the sole channel that could say WHICH
  ## key was pressed was the event NAME, and `codetracer`'s GPUI binding
  ## registered one listener per key of an entry's contract under
  ## `vockey:<name>`. Nothing here forbids that spelling; what changed is
  ## that a binding no longer has to invent one.
  let callbackId = registerCallback(handler)
  gpui_add_event_listener_id(node, event.cstring, callbackId)

proc firstChild*(r: GpuiRenderer; node: GpuiElement): GpuiElement =
  gpui_first_child(node)

proc nextSibling*(r: GpuiRenderer; node: GpuiElement): GpuiElement =
  gpui_next_sibling(node)

proc parentNode*(r: GpuiRenderer; node: GpuiElement): GpuiElement =
  gpui_parent_node(node)

# ===========================================================================
# Tree inspection helpers (for testing / cross-renderer comparison)
# ===========================================================================

proc nodeId*(node: GpuiElement): uint64 =
  ## Stable identity of the shadow-tree node behind an opaque handle.
  ## See `bindings.gpui_node_id` for why handle pointers cannot be
  ## compared directly.
  if node == nil: 0'u64 else: gpui_node_id(node)

proc sameNode*(a, b: GpuiElement): bool =
  ## "Are these two handles the same node?" — the comparison every
  ## identity assertion in this repo must use. `a == b` compares
  ## POINTERS and is false for two handles to one node.
  let ia = nodeId(a)
  ia != 0'u64 and ia == nodeId(b)

proc childCount*(node: GpuiElement): int =
  int(gpui_child_count(node))

const LayoutProbeAttribute* = "data-layout-probe"
  ## The attribute an element opts into `layoutBounds` with.

proc layoutBounds*(node: GpuiElement;
                   x, y, w, h: var float): bool =
  ## Where the window last laid `node` out (its border box, as a browser's
  ## `getBoundingClientRect` reports it; window coordinates, logical
  ## pixels), read off GPUI's own layout. False -- and
  ## the outputs untouched -- for a node that does not carry
  ## `LayoutProbeAttribute`, that no frame has laid out yet, or in a build
  ## without the GPUI backend. See the shim's `layout_bounds` module.
  if node == nil: return false
  var xywh: array[4, float64]
  if gpui_layout_bounds(node, addr xywh) == 0'u8: return false
  x = xywh[0]
  y = xywh[1]
  w = xywh[2]
  h = xywh[3]
  true

const EllipsisTrimAttribute* = "data-ellipsis-trim"
  ## The attribute an element that declares `text-overflow` names, one
  ## character each, what its cut drops from the end of what it keeps
  ## before the ellipsis, besides whitespace (`"·—"`: `a · b` cut after the
  ## `·` reads `a…`, not `a ·…`). See the shim's `cut_text` module.

const EllipsisAtAttribute* = "data-ellipsis-at"
  ## The attribute an element that declares `text-overflow` names where its
  ## cut falls with: `"middle"` keeps the text's start and end and drops its
  ## middle; absent, the cut falls at the end. See the shim's `cut_text`
  ## module.

const EllipsisSegmentsAttribute* = "data-ellipsis-segments"
  ## For a middle cut, the characters that separate the text's segments, one
  ## character each (`"/"` for a path): the cut keeps the first segment and
  ## the last whole, and as many of the segments before the last as fit
  ## (`src/…/retry/client.py`, then `src/…/client.py`, then `…/client.py`),
  ## and cuts at the end when even the last segment does not fit. Absent,
  ## a middle cut is character by character. The characters named in
  ## `EllipsisTrimAttribute` are dropped on both sides of the "…".

proc drawnText*(node: GpuiElement): string =
  ## The text an element that declares `text-overflow` drew in the latest
  ## frame: whole, or cut and ended with the ellipsis. Empty for an element
  ## no frame has drawn such a text for, or in a build without the GPUI
  ## backend. See the shim's `cut_text` module.
  if node == nil: return ""
  let needed = gpui_drawn_text(node, nil, 0)
  if needed == 0: return ""
  var buf = newString(int(needed) + 1)
  discard gpui_drawn_text(node, addr buf[0], uint64(buf.len))
  buf.setLen(int(needed))
  buf

proc textContent*(node: GpuiElement): string =
  let needed = gpui_get_text_content(node, nil, 0)
  if needed == 0:
    return ""
  var buf = newString(int(needed) + 1)
  discard gpui_get_text_content(node, addr buf[0], uint64(buf.len))
  buf.setLen(int(needed))
  buf

proc writeClipboard*(text: string) =
  ## Copy `text` to the system clipboard (GPUI's platform clipboard takes it
  ## on the window's next frame).
  gpui_write_clipboard(text.cstring)

proc clipboardText*(): string =
  ## The text most recently copied with `writeClipboard`.
  let needed = gpui_clipboard_text(nil, 0)
  if needed == 0:
    return ""
  var buf = newString(int(needed) + 1)
  discard gpui_clipboard_text(addr buf[0], uint64(buf.len))
  buf.setLen(int(needed))
  buf

proc getAttribute*(node: GpuiElement; name: string): string =
  let needed = gpui_get_attribute(node, name.cstring, nil, 0)
  if needed == 0:
    return ""
  var buf = newString(int(needed) + 1)
  discard gpui_get_attribute(node, name.cstring, addr buf[0], uint64(buf.len))
  buf.setLen(int(needed))
  buf

proc hasAttribute*(node: GpuiElement; name: string): bool =
  ## Whether `node` carries `name`. True for a present attribute whose
  ## value is "", which `getAttribute` cannot distinguish from absence.
  gpui_has_attribute(node, name.cstring) != 0

type
  SnapshotNode* = object
    ## One node of `snapshotTree`.
    id*: uint64
      ## Its `nodeId`; `elementOf` turns it into a handle.
    parent*: int
      ## Its parent's index in the snapshot, -1 for the snapshot's root.
    attributes*: seq[(string, string)]
      ## Every attribute the program set on it, in name order (not the
      ## shim's own `__`-prefixed storage, such as `__text_content`).

func attr*(n: SnapshotNode; name: string): string =
  ## The value of `name` on `n`, "" when it carries none — what
  ## `getAttribute` answers, from the snapshot.
  for (k, v) in n.attributes:
    if k == name:
      return v
  ""

var snapshotBuffer {.threadvar.}: string
  ## `snapshotTree`'s buffer, kept at the size the last snapshot needed.

proc snapshotTree*(root: GpuiElement): seq[SnapshotNode] =
  ## The subtree under `root` — `root` first, then each child's subtree in
  ## child order (pre-order, the order `nthChild` walks) — with every node's
  ## attributes, read in ONE call into the shim. Empty for a nil root.
  ##
  ## For a walk that classifies every element of a window after each redraw
  ## by which of many attributes it carries: walking with `childCount` /
  ## `nthChild` and asking `getAttribute` once per name is a lock and a
  ## lookup in the shim per name per element, and cost about 50 ms a redraw
  ## over a thousand elements. A node of the snapshot reflects the tree at
  ## the call; `elementOf` gives a handle for the ones the walk changes.
  # Into the buffer the last snapshot needed, so a window read after every
  # redraw is serialized once, not once to size it and again to fill it.
  template buf: untyped = snapshotBuffer
  var needed = gpui_snapshot_tree(root, (if buf.len > 0: addr buf[0] else: nil),
                                  uint64(buf.len))
  while needed > uint64(buf.len):
    # Larger than the buffer (or the tree grew before the second call).
    buf.setLen(int(needed))
    needed = gpui_snapshot_tree(root, addr buf[0], needed)
  if needed == 0'u64:
    return
  let used = int(needed)
  proc le(at, width: int): uint64 =
    for k in countdown(width - 1, 0):
      result = (result shl 8) or uint64(ord(buf[at + k]))
  proc zstr(at: var int): string =
    let e = buf.find('\0', at, used - 1)
    if e < 0:
      raise newException(ValueError, "gpui_snapshot_tree: an unterminated string")
    result = buf[at ..< e]
    at = e + 1
  var i = 0
  while i < used:
    if i + 16 > used:
      raise newException(ValueError, "gpui_snapshot_tree: a truncated node")
    var n = SnapshotNode(id: le(i, 8))
    let parent = le(i + 8, 4)
    n.parent = if parent == uint64(high(uint32)): -1 else: int(parent)
    let count = int(le(i + 12, 4))
    i += 16
    for _ in 0 ..< count:
      let name = zstr(i)
      n.attributes.add (name, zstr(i))
    result.add n

proc elementOf*(id: uint64): GpuiElement =
  ## A handle for the node `id` names (a `SnapshotNode.id`, a `nodeId`), nil
  ## when no such node is in the tree any more.
  gpui_element_of_node_id(id)

proc nthChild*(node: GpuiElement; index: int): GpuiElement =
  gpui_nth_child(node, uint64(index))

proc fireEvent*(node: GpuiElement; event: string) =
  gpui_dispatch_event(node, event.cstring)

# ===========================================================================
# PLAT-38 — delivering a key, and element focus
# ===========================================================================

template withPayload(ev: GpuiEvent; body: untyped): untyped =
  ## Build a `GpuiEventPayload` whose `key` points into a cstring that is
  ## alive for the whole of `body`, and expose it as `payloadPtr`.
  ##
  ## A template rather than a proc returning the struct: the payload holds a
  ## RAW POINTER into `keyBuf`, and a proc's local would be collectable the
  ## moment it returned. That is the kind of defect that works in every test
  ## and fails under load, so the lifetime is made structural.
  block:
    let keyBuf {.inject.} = ev.key.cstring
    var payload {.inject.} = GpuiEventPayload(
      kind: fromEventKind(ev.kind),
      modifiers: fromModifiers(ev.modifiers),
      key: (if ev.key.len == 0: nil else: keyBuf),
      repeat: (if ev.repeat: 1'u8 else: 0'u8),
      timeMs: ev.timeMs)
    let payloadPtr {.inject.} = addr payload
    body

proc fireEvent*(node: GpuiElement; event: string; ev: GpuiEvent): int =
  ## Dispatch `event` at `node` carrying `ev`. **Answers how many listeners
  ## it reached**, which is the difference between a key that reached
  ## nothing and a key that reached something — both of which satisfy "the
  ## event fired".
  withPayload(ev):
    result = int(gpui_dispatch_event_with(node, event.cstring, payloadPtr))

proc sendKeyToFocus*(event: string; ev: GpuiEvent): int =
  ## Route a key the way a window does: to whatever element holds focus.
  ## Answers 0 when nothing holds focus, and 0 when no WINDOW holds focus.
  withPayload(ev):
    result = int(gpui_dispatch_key_to_focus(event.cstring, payloadPtr))

proc readStoreString(node: GpuiElement;
                     get: proc(n: GpuiElement; buf: pointer;
                               bufLen: uint64): uint64 {.cdecl.}): string =
  ## The two-call sizing protocol, once. `textContent`, `getAttribute` and
  ## `getTag` above each spell it out again; the three are left alone (they
  ## are not this milestone's to rewrite) and the new readers share this.
  let needed = get(node, nil, 0)
  if needed == 0: return ""
  var buf = newString(int(needed) + 1)
  discard get(node, addr buf[0], uint64(buf.len))
  buf.setLen(int(needed))
  buf

proc lastEventKey*(node: GpuiElement): string =
  ## **The base key name the ELEMENT STORE recorded**, read back across the
  ## FFI boundary. Written by the shim before any callback ran, so a Nim
  ## handler cannot forge it and a binding that applied the key on its own
  ## side leaves it empty.
  readStoreString(node, gpui_last_event_key)

proc lastEventName*(node: GpuiElement): string =
  readStoreString(node, gpui_last_event_name)

proc lastEventModifiers*(node: GpuiElement): GpuiModifiers =
  toModifiers(gpui_last_event_modifiers(node))

proc lastEventKind*(node: GpuiElement): GpuiEventKind =
  toEventKind(gpui_last_event_kind(node))

proc lastEventRepeat*(node: GpuiElement): bool =
  gpui_last_event_repeat(node) != 0

proc lastEventSeq*(node: GpuiElement): int =
  ## 0 means nothing ever arrived at this element.
  int(gpui_last_event_seq(node))

proc lastEvent*(node: GpuiElement): GpuiEvent =
  ## The whole record, as one value.
  GpuiEvent(kind: lastEventKind(node), key: lastEventKey(node),
            modifiers: lastEventModifiers(node), repeat: lastEventRepeat(node))

proc deliveryCount*(node: GpuiElement): int =
  int(gpui_event_delivery_count(node))

proc setFocusable*(node: GpuiElement; focusable = true) =
  gpui_set_focusable(node, (if focusable: 1'u8 else: 0'u8))

proc isFocusable*(node: GpuiElement): bool =
  gpui_is_focusable(node) != 0

proc focusElement*(node: GpuiElement): bool =
  ## `true` if the element took focus, `false` if the request was REFUSED.
  ## A trap that could be escaped by asking would not be one.
  gpui_focus_element(node) != 0

proc blurElement*(node: GpuiElement) =
  gpui_blur_element(node)

proc isFocused*(node: GpuiElement): bool =
  gpui_is_focused(node) != 0

proc focusedElement*(): GpuiElement =
  gpui_focused_element()

proc focusedCount*(): int =
  ## **The focus partition law's instrument.** Counted over the whole
  ## element store rather than over the element the caller just focused;
  ## see `rust/gpui-nim-shim/src/tree.rs`'s `Node::focused` for why the
  ## implementation is shaped so this number CAN be 2.
  int(gpui_focused_count())

proc setFocusTrap*(node: GpuiElement; trap = true): bool =
  gpui_set_focus_trap(node, (if trap: 1'u8 else: 0'u8)) != 0

proc focusTrapElement*(): GpuiElement =
  gpui_focus_trap_element()

proc focusableCount*(): int =
  int(gpui_focusable_count())

proc focusableAt*(index: int): GpuiElement =
  gpui_focusable_at(uint64(index))

proc focusOrder*(): seq[GpuiElement] =
  ## The declared focus order, as the Rust side reports it.
  for i in 0 ..< focusableCount():
    result.add focusableAt(i)

proc focusNext*(): bool =
  gpui_focus_next() != 0

proc focusPrev*(): bool =
  gpui_focus_prev() != 0

proc getTag*(node: GpuiElement): string =
  ## Read the element's tag name (e.g. "div", "button", "p"). Returns
  ## "" for nil nodes or text nodes (which have no tag). Used by the
  ## RS-M2 GPUI streaming adapter (in `isonim-render-serve`) to derive
  ## a per-element fill colour when rasterizing the headless tree to
  ## RGBA pixels.
  if node == nil: return ""
  let needed = gpui_get_tag(node, nil, 0)
  if needed == 0: return ""
  var buf = newString(int(needed) + 1)
  discard gpui_get_tag(node, addr buf[0], uint64(buf.len))
  buf.setLen(int(needed))
  buf

# ===========================================================================
# Render plan inspection (G3-G — integration testing)
# ===========================================================================

proc setWindowCursor*(r: GpuiRenderer; name: string) =
  ## A window-level cursor for a gesture in flight: it wins over every
  ## element's `cursor` until cleared with `""`.
  gpui_set_window_cursor(name.cstring)

proc windowCursor*(r: GpuiRenderer): string =
  ## The window-level cursor now set, `""` for none.
  let raw = gpui_window_cursor()
  if raw == nil:
    return ""
  result = $cast[cstring](raw)
  gpui_free_string(raw)

proc renderPlanJson*(r: GpuiRenderer; root: GpuiElement): string =
  ## Build a render plan from the shadow tree rooted at `root` and return
  ## it as a JSON string. Returns "" if the node is nil or missing.
  let raw = gpui_render_plan_json(root)
  if raw == nil:
    return ""
  let cstr = cast[cstring](raw)
  result = $cstr
  gpui_free_string(raw)

proc drawnStyle*(r: GpuiRenderer; node: GpuiElement): string =
  ## The style `node` is drawn with, one field a line, for a test that
  ## compares it with and without a declaration. "" in a build without GPUI.
  let raw = gpui_drawn_style(node)
  if raw == nil:
    return ""
  result = $cast[cstring](raw)
  gpui_free_string(raw)

proc renderPlanElementCount*(r: GpuiRenderer; root: GpuiElement): int =
  ## Return the total number of elements in the render plan rooted at `root`.
  int(gpui_render_plan_element_count(root))

proc verifyRenderPlan*(r: GpuiRenderer; root: GpuiElement): bool =
  ## Return true if a valid render plan can be built from the shadow tree
  ## rooted at `root`.
  gpui_verify_render_plan(root) == 1

# ===========================================================================
# Compile-time concept check
# ===========================================================================

static:
  var r: GpuiRenderer
  var e: GpuiElement
  assert compiles(r.createElement(""))
  assert compiles(r.createTextNode(""))
  assert compiles(r.appendChild(e, e))
  assert compiles(r.insertBefore(e, e, e))
  assert compiles(r.removeChild(e, e))
  assert compiles(r.setAttribute(e, "", ""))
  assert compiles(r.removeAttribute(e, ""))
  assert compiles(r.setTextContent(e, ""))
  assert compiles(r.setStyle(e, "", ""))
  assert compiles(r.addEventListener(e, "", proc() = discard))
  assert compiles(r.firstChild(e))
  assert compiles(r.nextSibling(e))
  assert compiles(r.parentNode(e))
