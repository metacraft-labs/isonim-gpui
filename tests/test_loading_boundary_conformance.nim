## The loading boundary's conformance suite
## (`isonim/testing/loading_boundary_conformance`) run against `GpuiRenderer`
## and its `Loading` (`isonim_gpui/loading`): the same seven scenarios every
## IsoNim renderer runs over its own backend.
##
## `textOf` is the shim's `textContent`: the text a node shows, its own
## (`setTextContent`) or else its descendants', concatenated in tree order.
##
## MOCK POLICY: no mocks of the renderer. Every element is created through
## `GpuiRenderer`, i.e. through the real `gpui_*` FFI into the Rust shim
## (`libgpui_nim_shim`), and the assertions read the shim's element tree
## back. The suite's service is a stream answered by timers on the
## nim-everywhere clock, driven by `FakeAsyncContext`, so the test chooses
## when each value answers; the async value, the reactive core and the
## boundaries are the real ones.
##
## PREREQUISITE — LOUD, NOT SKIPPED: the Rust shim must be built
## (`just rust-build`); without it the binary dies with "could not load:
## libgpui_nim_shim.so" before the first case, as every shim suite here does.

import isonim/testing/loading_boundary_conformance
import isonim_gpui/[renderer, loading]

proc textOf(node: GpuiElement): string =
  ## The text `node` shows, read back from the shim's tree.
  textContent(node)

loadingBoundaryConformance("GPUI", GpuiRenderer(), Loading, textOf)
