# isonim-gpui build commands

# Check that the Rust shim compiles (stub mode, no GPUI backend)
rust-check:
    cd rust && cargo check

# Check that the Rust shim compiles with GPUI backend
rust-check-gpui:
    cd rust && cargo check --features gpui-backend

# Build the Rust shim as a cdylib
rust-build:
    cd rust && cargo build

# Build the project: the default (feature-less) Rust shim, the one artefact
# this repository ships — the Nim side is a source library. This is what
# `repro build`'s `default` collection builds, and the standard recipe
# `.github/workflows/ci-reprobuild.yml` cross-checks it against; without it
# that step failed with "Justfile does not contain recipe `build`".
build: rust-build

# Build the Rust shim in release mode
rust-build-release:
    cd rust && cargo build --release

# Check that the Nim code compiles
nim-check:
    nim c --nimcache:nimcache/test_basic tests/test_basic.nim

# Check that the renderer compiles
nim-check-renderer:
    nim check --nimcache:nimcache/check_renderer src/isonim_gpui/renderer.nim

# Run Rust tests
rust-test:
    cd rust && cargo test

# macOS: `GPUIWindow` keeps a frame larger than the display instead of being
# fitted to its visible frame (`rust/gpui-nim-shim/src/mac_window_frame.rs`).
# Needs a live GUI session with a screen: it opens real AppKit windows, and it
# FAILS rather than skips without one, because then it cannot show the clamp
# it guards against. `ci/run-suite.sh --with-gpui` runs it as part of
# `cargo test --features gpui-backend`; this recipe runs it alone. Off macOS
# the binary reports that it has nothing to test.
rust-test-window-frame:
    cd rust && cargo test -p gpui-nim-shim --features gpui-backend --test test_mac_window_frame

# Run Nim tests (requires Rust shim to be built: just rust-build)
test:
    nim c -r --hints:off tests/test_nimcache_is_worktree_local.nim
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_basic tests/test_basic.nim

# Check that the bindings compile (compile-time verification of all 40 symbols)
nim-check-bindings:
    nim c --nimcache:nimcache/test_bindings tests/test_bindings.nim

# Generate Nim bindings from Rust shim using nbindgen
generate-bindings:
    ./tools/generate_bindings.sh

# Check that all Rust exports have matching Nim bindings.
#
# SOURCE-LEVEL. This reads `extern "C"` declarations out of the crate's
# .rs files and is `cfg`-blind by construction, so it cannot see a
# declaration that the default feature selection compiles out. Run
# `check-exported-symbols` for that; the two are complements, not
# alternatives, and only the second one can catch a "could not import:"
# at process load.
check-bindings:
    ./tools/check_bindings.sh

# Check that every symbol bindings.nim imports is EXPORTED BY A BUILT
# SHIM. Builds the default (feature-less) profile itself and reads
# `nm -D` off it — see the script header and
# `codetracer-specs/Testing/Verification-Harness-Traps.md` §18.
check-exported-symbols:
    ./tools/check_exported_symbols.sh

# Run cross-renderer tests (requires Rust shim + isonim)
test-cross:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --path:../isonim/src --nimcache:nimcache/test_cross_renderer tests/test_cross_renderer.nim

# Run render-plan integration tests (requires Rust shim + isonim)
test-integration:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --path:../isonim/src --nimcache:nimcache/test_render_integration tests/test_render_integration.nim

# Run performance benchmarks (requires Rust shim)
test-perf:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r -d:release --path:../isonim/src --nimcache:nimcache/test_performance tests/test_performance.nim

# Build the canonical task-app demo (lives in isonim-examples since
# EX-M3; this recipe just defers to that repo's composition root).
demo-build:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c --path:../isonim/src --path:../isonim-examples --path:../isonim-examples/src --nimcache:nimcache/demo ../isonim-examples/task_app/main_gpui.nim

# Run the canonical task-app demo (headless mode). Sources live in
# `isonim-examples/task_app/` per the EX-M3 migration; the Rust shim
# is still built in this repo.
demo-run:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --path:../isonim/src --path:../isonim-examples --nimcache:nimcache/demo ../isonim-examples/task_app/main_gpui.nim

# Run structural comparison tests (G4 — requires Rust shim and isonim)
test-structural:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --path:../isonim/src --nimcache:nimcache/test_structural_comparison tests/test_structural_comparison.nim

# NH-M1: the reactive root seam (`renderGpui`). Requires the Rust shim —
# every `gpui_*` binding is `dynlib`, so without `just rust-build` the binary
# does not start ("could not load: libgpui_nim_shim.so"). That hard failure is
# deliberate: there is no skip arm, because a suite that went green without
# the shim would be asserting nothing about GPUI.
test-reactive-root:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --path:../isonim/src --nimcache:nimcache/test_render_native_gpui_reactive tests/test_render_native_gpui_reactive.nim

# Run all tests (Rust + Nim + cross-renderer + integration). The
# task-manager demo's tests live in `isonim-examples/tests/` since
# EX-M3 (`test_gpui_leaves_end_to_end.nim`); run them via that repo's
# `just test` recipe.
# NH-M3: the per-renderer reconciler instance and its identity gate.
# Requires the Rust shim (`just rust-build`) for the same reason
# `test-reactive-root` does: every `gpui_*` binding is `dynlib`, so
# without it the binary does not start. No skip arm — a suite that went
# green without the shim would be asserting nothing about Gpui.
test-reconciler:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --path:../isonim/src -d:isonimHmr --nimcache:nimcache/test_gpui_reconciler tests/test_gpui_reconciler_identity.nim

# The window frame, title bars and window operations on REAL compositors:
# GuiAssert's headless sway and headless GNOME Shell targets drive
# `tests/gui/window_frame_app.nim` (built here against the windowed shim)
# and check it against what each compositor reports. Linux; needs
# ../GuiAssert. `GUIENV_TARGETS=gnome just test-gui-window-frame` for one.
test-gui-window-frame:
    bash scripts/run-window-frame-suite.sh

# Whether a window can open at all: `gpui_has_window_backend` from the shim
# this binary loads (the default build must answer 0) and `display_session`,
# the mirror of GPUI's Linux platform choice. Requires the Rust shim
# (`just rust-build`) for the reason `test-reactive-root` gives.
test-window-backend:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_window_backend tests/test_window_backend.nim

# What the renderer says it shows of CSS (`isonim_gpui/css_capabilities`)
# against the style GPUI is given. Leaves the headless shim behind: run
# `just rust-build` before a suite that needs the default one.
test-css-capabilities:
    cd rust && cargo build --features gpui-headless
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_renderer_css_capabilities tests/test_renderer_css_capabilities.nim

# macOS only: the window a launch opens is active and its application is the
# frontmost one (the shim activates it when the window opens, `gpui_app.rs`).
# Needs a live, unlocked GUI session and the windowed shim (`just plat37-shims`).
test-window-activation:
    nim c -r --nimcache:nimcache/test_window_activation -d:gpuiBackend --path:../isonim/src -d:gpuiShimPath=$PWD/rust/target/plat37/libgpui_nim_shim.windowed.dylib tests/test_window_activation.nim

# The loading boundary (`isonim_gpui/loading`): isonim's conformance suite
# over the shim, the same scenarios every IsoNim renderer runs over its own
# backend, then the fallback as the shim's tree and the window see it.
# Requires the Rust shim (`just rust-build`) for the reason
# `test-reactive-root` gives.
test-loading-boundary:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_loading_boundary_conformance tests/test_loading_boundary_conformance.nim
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_loading_fallback tests/test_loading_fallback.nim

# No source or test names IsoNim's retired resource, suspense or transition
# APIs, and no IsoNim file keeps hand-written async state (generation
# counters, pending signals, loading phase enums). Reads the sources only.
test-no-legacy-apis:
    nim c -r --nimcache:nimcache/test_no_legacy_isonim_apis tests/test_no_legacy_isonim_apis.nim

test-all: check-exported-symbols rust-test test test-cross test-integration test-structural test-reactive-root test-reconciler test-window-backend test-loading-boundary test-no-legacy-apis

# Run the GUI tests, including the windowed pixel case, under headless
# sway. THIS IS THE GUI LANE. (RS-M14b)
#
# `test-gui-wayland` is kept as an alias because CI and muscle memory
# both refer to it.
# THE WINDOWED SHIM IS RESTORED ON THE WAY OUT, AS `test-gui-keyboard` DOES.
# `rust/target/debug/libgpui_nim_shim.so` is ONE path that this recipe and
# several sibling suites read with different feature selections, so a run
# that ended leaving the `gpui-backend` build behind would make the next,
# unrelated suite fail for THIS recipe's reason — Verification-Harness-Traps
# §18, *pin the image, or the manifest measures whichever build ran last*.
# PLAT-38 fixed this for `test-gui-keyboard` and recorded the same hazard
# here; closing it is PLAT-37's, and this is it.
test-gui *ARGS: test-virtual-pointer
    #!/usr/bin/env bash
    set -uo pipefail
    (cd rust && cargo build --features gpui-backend) || exit $?
    ./scripts/wayland-run-test.sh {{ARGS}} just _run-gui-tests
    rc=$?
    # Restored WHATEVER the outcome, for the reason above.
    (cd rust && cargo build) || true
    exit $rc

# The input device's button protocol is part of every real-window lane.
test-virtual-pointer:
    bash scripts/test-virtual-pointer.sh

test-gui-wayland *ARGS:
    just test-gui {{ARGS}}

# PLAT-42 — CAN gpui-kit BE MEASURED AT ALL? A two-sided compile probe.
#
# PLAT-22 declined to measure gpui-kit's editor and gave three reasons. The
# FIRST was that the package split forbids linking: gpui-kit depends on
# `gpui-pre`, we depended on `gpui` from zed's git remote, and same lib name +
# different package name = different types, so no gpui-kit component could ever
# be handed one of our windows.
#
# This recipe tests that reason instead of repeating it, in BOTH directions,
# because a compile that succeeds proves unification only if the same probe
# FAILS on a split graph:
#
#   positive  `cargo build -p gpui-kit-probe` — values built through OUR gpui
#             path are passed to gpui-base and gpui-component, and a value they
#             RETURN is consumed as ours. Must succeed.
#   negative  the same probe with our `gpui` pointed at the real `gpui` 0.2.2
#             package. Must FAIL, with rustc naming two `Pixels` types.
#
# Measured 2026-09-23: positive rc 0; negative rc 101, "expected
# `gpui::geometry::Pixels`, found `gpui::Pixels`". So the first reason is
# REMOVED and candidates A and B are measurable.
#
# What it does NOT claim: that gpui-kit's editor is adoptable. The first draft
# of the probe reached for `gpui_base::touch_selection::TouchSelection` and was
# refused because that module is PRIVATE — evidence about candidate A's sealed
# surface, not about linking, and the two must not be conflated.
plat42-gpui-kit-probe:
    cd rust && cargo build -p gpui-kit-probe

# PLAT-37 (codetracer) — the THREE shim configurations, side by side.
#
# `rust/target/debug/libgpui_nim_shim.so` is ONE path that several recipes in
# this repo and two sibling repos write to with different feature selections,
# so a consumer that merely read whatever was lying there would be measuring
# whichever build ran last — `codetracer-specs/Testing/Verification-Harness-
# Traps.md` §18's second corollary, *pin the image, or the manifest measures
# whichever build ran last*. This recipe produces all three under names that
# say which configuration each one is, and leaves the shared `target/` cache
# to do the heavy lifting (the gpui dependency graph is built once).
#
# WHY IT LIVES HERE AND NOT IN `codetracer`. Linking the windowed shim needs
# `-lxcb`, `-lxkbcommon` and `-lxkbcommon-x11` on the LINKER's search path,
# and this repo's `flake.nix` is where those are declared. Measured
# 2026-09-22: `cargo build --features gpui-backend` run from codetracer's dev
# shell fails with three `rust-lld: error: unable to find library` lines. A
# cross-repo build is the sibling's own recipe, invoked through its own shell
# — the same arrangement `codetracer/scripts/build-siblings.sh` already uses
# for the recorders.
#
#   featureless  the default profile. `default = []`, the shadow-tree shim,
#                no `gpui` dependency at all. codetracer's DIFF-6 control.
#   windowed     `--features gpui-backend`. `gpui_launch` enters
#                `Application::run` and opens a real window.
#   headless     `--features gpui-headless`. `gpui_render_to_pixels` over
#                `HeadlessAppContext` + `Window::render_to_image`. No
#                compositor, and NOT a substitute for the windowed path.
# THE THREE PLATFORM FACTS, SEPARATED FROM THE ONE CAPABILITY FACT. Until
# 2026-10-02 this recipe hard-coded `.so`, `ldd` and `nm -D`, none of which
# is valid on macOS, so it failed there at `cp` with a missing file —
# reporting a MISSING ARTEFACT for what is only a different spelling. That is
# the producer half of `codetracer-specs/issues/2026-09-29-gpui-window-
# capture-lanes-are-wayland-only.md`, whose first suggested step is exactly
# this: separate *"needs a compositor"* (a real capability gap on macOS) from
# *"needs Linux"* (a one-line answer). The capability gap is untouched here
# and still belongs to that issue; what is fixed is that the three shims and
# their symbol tables can now be PRODUCED on macOS, which is what the
# compositor-free `gpui-headless` pixel path needs in order to be measured at
# all.
#
#   extension   `.so` / `.dylib`
#   link closure `ldd` / `otool -L`
#   symbol table `nm -D --defined-only` / `nm -gU`  (Mach-O has no `-D`, and
#               `-gU` is "global, defined only"; the leading `_` that the
#               Mach-O ABI prepends is stripped so the two platforms' symbol
#               files are comparable line for line)
plat37-shims:
    #!/usr/bin/env bash
    set -euo pipefail
    out="rust/target/plat37"
    mkdir -p "$out"
    case "$(uname -s)" in
      Darwin) dylib_ext="dylib" ;;
      *)      dylib_ext="so" ;;
    esac
    link_closure() {
      if [ "${dylib_ext}" = "dylib" ]; then
        otool -L "$1"
      else
        env -u LD_LIBRARY_PATH ldd "$1"
      fi
    }
    exported_gpui_symbols() {
      if [ "${dylib_ext}" = "dylib" ]; then
        nm -gU "$1" | awk '{print $NF}' | sed 's/^_//'
      else
        nm -D --defined-only "$1" | awk '{print $NF}'
      fi
    }
    # THE STAMP DIGEST IS TAKEN BEFORE THE FIRST BUILD, so a source edited while
    # cargo runs reads as stale afterwards rather than being vouched for by a
    # shim that may not contain it. A consumer that stages one of these shims
    # recomputes the same digest and refuses a mismatch; see the header of
    # `tools/shim_input_digest.sh`.
    input_digest="$(bash tools/shim_input_digest.sh "$PWD")"
    for spec in "featureless:" "windowed:--features gpui-backend" "headless:--features gpui-headless"; do
      config="${spec%%:*}"
      flags="${spec#*:}"
      echo "=== ${config} ${flags:-(default)} ==="
      # Removed first, so a build that fails leaves no stamp vouching for the
      # previous shim against this tree.
      rm -f "$out/${config}.build-stamp"
      # THE UPLIFTED ARTEFACT IS DELETED BEFORE EVERY BUILD, because cargo
      # decides freshness from its fingerprints and the dep-info mtimes, never
      # from the bytes of the output. `target/debug/libgpui_nim_shim.so` is a
      # HARDLINK to `target/debug/deps/libgpui_nim_shim.so`, so any `cp` onto
      # the uplifted path (codetracer's `plat37-capture` swapped arms that way
      # until 2026-10-18) rewrites cargo's own cached output; the next
      # `cargo build` then reports the unit fresh and re-uplifts the foreign
      # bytes. Measured 2026-10-18: the staged FEATURELESS shim was
      # byte-identical to the headless one (341,153,248 bytes, a gpui
      # closure), while a genuine featureless link is 8,083,520 bytes with
      # libgcc + libc only. A MISSING output does make cargo relink (measured:
      # "Compiling gpui-nim-shim" after the two `rm`s), so this is the
      # cheapest way to make every staged file the build its name says.
      rm -f "rust/target/debug/libgpui_nim_shim.${dylib_ext}" \
        "rust/target/debug/deps/libgpui_nim_shim.${dylib_ext}"
      # shellcheck disable=SC2086  # the flag string must word-split
      (cd rust && cargo build -p gpui-nim-shim ${flags})
      staged="$out/libgpui_nim_shim.${config}.${dylib_ext}"
      cp "rust/target/debug/libgpui_nim_shim.${dylib_ext}" "${staged}"
      link_closure "${staged}" > "$out/${config}.links.txt" 2>&1 || true
      exported_gpui_symbols "${staged}" | grep '^gpui_' | sort -u \
        > "$out/${config}.symbols.txt"
      bash tools/write_shim_stamp.sh "$out/${config}.build-stamp" "$PWD/${staged}" \
        "${input_digest}" "${config}"
      echo "  $(wc -c <"${staged}") bytes, \
    $(wc -l <"$out/${config}.links.txt") link entries, \
    $(wc -l <"$out/${config}.symbols.txt") gpui_ symbols"
    done
    # The default profile is left in `target/debug`, because that is the one
    # every OTHER consumer of this repo expects to find there. A recipe that
    # left a 544 MB windowed cdylib at the shared path would change what the
    # 237-case lane and both sibling repos link, silently.
    rm -f "rust/target/debug/libgpui_nim_shim.${dylib_ext}" \
      "rust/target/debug/deps/libgpui_nim_shim.${dylib_ext}"
    (cd rust && cargo build -p gpui-nim-shim)
    # THE STAMPS CLAIM THE DIGEST TAKEN BEFORE THE FIRST BUILD, so they are true
    # only if the build left the inputs alone. cargo rewrites an out-of-date
    # `Cargo.lock`, and that is an input; left alone, a consumer would refuse
    # these shims and name this recipe as the remedy, with nothing here to say
    # why a successful run had not cleared it.
    if [ "$(bash tools/shim_input_digest.sh "$PWD")" != "${input_digest}" ]; then
      rm -f "$out"/*.build-stamp
      echo "FAIL: the shim inputs changed during this build, so no stamp was kept." >&2
      echo "  Review the changes (git status), then run this recipe again." >&2
      exit 1
    fi
    # Three configurations that produced the same bytes are one build under
    # three names — the stale-artefact state above — so that is refused here
    # rather than discovered by a differential that compared a build with
    # itself.
    sums="$(for c in featureless windowed headless; do
      cksum <"$out/libgpui_nim_shim.${c}.${dylib_ext}"; done | sort -u | wc -l)"
    if [ "${sums}" -ne 3 ]; then
      rm -f "$out"/*.build-stamp
      echo "FAIL: the three staged shims are not three distinct builds" >&2
      exit 1
    fi
    echo "OK: three shims in ${out}"

# Run the GUI tests with video recording.
test-gui-record:
    just test-gui --record

# THE X11/XVFB PATH CANNOT BE CAPTURED HERE, AND THIS RECIPE SAYS SO
# RATHER THAN RUNNING.
#
# THIS BLOCK SAID "CANNOT RENDER" UNTIL 2026-09-22 AND THAT WAS WRONG.
# The 2026-09-17 reading was that under Xvfb the GPUI window reaches
# `IsViewable` and paints nothing "because Xvfb has no DRI3 and wgpu
# therefore never gets a surface". Re-measured against the windowed shim:
# **it paints.** The `Xvfb -fbdir` framebuffer goes from 303 non-NUL bytes
# of 8,297,632 with no client to 5,184,303 with the window up, and the
# frame decoded out of it is the whole front-end. The `libEGL DRI3`
# warning is still emitted; wgpu falls back to a software Vulkan device.
# The 2026-09-17 reading was taken with a capture that cannot see an X
# root window, which is why it read blank.
#
# THE RECIPE STILL REFUSES, for the reason that survives: this harness
# reads frames back with `grim`, a `zwlr_screencopy_manager_v1` client,
# and that protocol does not exist on an X display; the pinned `ffmpeg`
# has no `x11grab` demuxer either. The pass-shaped failure the pixel case
# in `tests/test_gui.nim` exists to end is still real — an assertion over
# the shadow tree, the render plan and the window state machine passes
# whether or not anything reached a display — it is just not Xvfb's fault.
#
# It is a `just` recipe rather than a deleted line because
# `.github/workflows/ci.yml` used to run `just test-gui-x11`, and a
# recipe that has quietly become a no-op is worse than one that is gone.
test-gui-x11:
    #!/usr/bin/env bash
    echo "test-gui-x11 is not supported: this harness reads frames back with" >&2
    echo "grim, a zwlr_screencopy_manager_v1 client, and that protocol does" >&2
    echo "not exist on an X display (the pinned ffmpeg has no x11grab either)." >&2
    echo "NOTE: the window itself DOES paint under Xvfb -- re-measured" >&2
    echo "2026-09-22, 303 -> 5,184,303 non-NUL framebuffer bytes. The old" >&2
    echo "message here blamed DRI3 and was wrong. Use 'just test-gui'," >&2
    echo "which runs under headless sway and asserts on captured pixels." >&2
    exit 1

# Internal: actual GUI test commands (run inside headless display)
_run-gui-tests:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_gui -d:gpuiBackend --path:../isonim/src tests/test_gui.nim
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_gui_keyboard_no_keymap -d:gpuiBackend --path:../isonim/src tests/test_gui_keyboard_no_keymap.nim

# The window draws the borders, the weight and the absolute placement the
# render plan carries, and a real compositor pointer reaches an element with
# its window position (`tests/test_gui_borders.nim`). Its own recipe for
# `test-gui-keyboard`'s reason — one experiment per compositor — and built
# into its OWN target directory, so the shared `target/debug` shim every
# sibling links is never swapped for the windowed one.
test-gui-borders *ARGS:
    #!/usr/bin/env bash
    set -uo pipefail
    (cd rust && CARGO_TARGET_DIR=target/windowed cargo build --features gpui-backend) || exit $?
    ./scripts/build-virtual-pointer.sh || exit $?
    ./scripts/wayland-run-test.sh {{ARGS}} just _run-gui-borders

_run-gui-borders:
    LD_LIBRARY_PATH=rust/target/windowed/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_gui_borders -d:gpuiBackend -d:gpuiShimPath=rust/target/windowed/debug/libgpui_nim_shim.so --path:../isonim/src tests/test_gui_borders.nim

# The window paints a two-stop conic gradient (`background-image:
# conic-gradient(<c1> 0 <p>%, <c2> <p>% 100%)`, `rust/gpui-nim-shim/src/
# conic.rs`) as Chromium does: five discs at 0, 16, 50, 99 and 100 %, read
# back from a REAL window on headless sway and compared with the browser
# fixture `tests/fixtures/conic/browser-strip.ppm` (`tests/test_gui_conic.nim`;
# the fixture's generator is `tools/conic-reference/`). Built into the
# windowed target directory, as `test-gui-borders` is, so the shared
# `target/debug` shim is never swapped.
test-gui-conic *ARGS:
    #!/usr/bin/env bash
    set -uo pipefail
    (cd rust && CARGO_TARGET_DIR=target/windowed cargo build --features gpui-backend) || exit $?
    ./scripts/wayland-run-test.sh {{ARGS}} just _run-gui-conic

_run-gui-conic:
    LD_LIBRARY_PATH=rust/target/windowed/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_gui_conic -d:gpuiBackend -d:gpuiShimPath=rust/target/windowed/debug/libgpui_nim_shim.so --path:../isonim/src tests/test_gui_conic.nim

# PLAT-38 — A REAL KEY, through the compositor's own `wl_seat`, into a
# focused GPUI window, read back from the Rust-side element store.
#
# It is a SEPARATE recipe from `test-gui` on purpose. That lane's subject is
# PIXELS: `wayland-capture-frame.sh` waits for the output to go blank, then
# for a painted-and-settled frame, and asserts exact colour counts. A typist
# sending keys into the same compositor would change the screen while the
# capture was deciding whether it had settled — two experiments on one
# display, each able to fail the other for a reason belonging to neither.
#
# The shim MUST be the windowed one. `--features gpui-backend` is what makes
# `gpui_launch` enter `Application::run`; without it the window never opens,
# no compositor key can reach anything, and the suite refuses at compile time
# rather than reporting an empty population.
#
# **IT RESTORES THE DEFAULT SHIM WHEN IT IS DONE, AND THAT IS NOT TIDINESS.**
# `rust/target/debug/libgpui_nim_shim.so` is baked as an ABSOLUTE `dynlib`
# path into every Nim binary in this workspace at COMPILE time, so a recipe
# that left the WINDOWED build there would break every sibling suite that
# links the shim — `codetracer`'s dev shell carries no `libxcb` /
# `libxkbcommon`, so those binaries die with `could not load:` rather than
# with anything that names a cause. Measured 2026-09-22: PLAT-38's floor gate
# failed exactly that way after this recipe ran. `test-gui` has the same
# shape and the same hazard; it is left alone here because changing it is
# PLAT-37's to do, and the reason is recorded rather than fixed twice.
test-gui-keyboard *ARGS:
    #!/usr/bin/env bash
    set -uo pipefail
    (cd rust && cargo build --features gpui-backend) || exit $?
    ./scripts/wayland-run-test.sh {{ARGS}} just _run-gui-keyboard
    rc=$?
    # Restored WHATEVER the outcome: a failed run that left the windowed shim
    # behind would make the next unrelated suite fail for this recipe's reason.
    (cd rust && cargo build) || true
    exit $rc

_run-gui-keyboard:
    LD_LIBRARY_PATH=rust/target/debug:${LD_LIBRARY_PATH:-} nim c -r --nimcache:nimcache/test_gui_keyboard -d:gpuiBackend --path:../isonim/src tests/test_gui_keyboard.nim

# Clean build artifacts
clean:
    rm -rf nimcache tests/test_basic tests/test_bindings tests/test_cross_renderer tests/test_performance tests/test_render_integration
    cd rust && cargo clean
