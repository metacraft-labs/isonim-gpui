#!/usr/bin/env bash
# PLAT-19 — the isonim-gpui test lane.
#
# Before this existed, `.github/workflows/ci.yml` listed the suites as
# fifteen separate `run:` steps and could never have executed them: its
# `nim-tests` job checks isonim out with `path: ../isonim`, which
# actions/checkout REFUSES because the path is outside $GITHUB_WORKSPACE,
# and the `Validate Rust/Nim binding consistency` step was red at HEAD
# for six symbols. A lane made of fifteen steps that nobody has seen
# green is the shape `vm-js` had when this campaign found it.
#
# WHAT THIS LANE REPORTS, AND WHY IT REPORTS IT
# ---------------------------------------------
# Three numbers, and they are not interchangeable:
#
#   * THE VERDICT IS THE EXIT CODE. A case count is not a pass signal.
#     Measured on 2026-09-15 in this repository: with a trap-13 defect
#     present (`check` inside a plain `proc`), `tests/test_gui.nim`
#     printed SEVEN `Check failed:` lines — one per `getPlan` call site
#     — and fourteen `[OK]`s and not one `[FAILED]`. (An earlier draft
#     of this comment said eight, which is the `grep -c` hit count
#     including the declaration, not the run.) An `[OK]`-counting lane
#     would have reported 14/14.
#     So every subject's rc is captured directly — never through a pipe,
#     because `cmd | tail` yields tail's status, which is how a baseline
#     run of this very suite reported `RC=0` over three subjects that
#     did not compile.
#
#   * THE CASE COUNT IS THE ANTI-SILENT-SKIP FINGERPRINT (traps 4b/4c).
#     A subject that stops running does not fail; it ceases to exist, and
#     the run stays green. The lane totals the cases and requires the
#     total to equal `EXPECTED_CASES` below, so a suite that vanished is
#     red by name. That number is written LAST, from a run.
#
#   * THE SUBSET IS NAMED (PLAT-17's rule). By default this lane runs
#     everything except the two Cargo feature builds that link GPUI
#     itself, because those pull ~500 crates of Zed. `--with-gpui` runs
#     them. Either way the lane PRINTS which of the two it did, so a run
#     that skipped the GPUI-linking half cannot be read as a full one.
#
# Usage:
#   ci/run-suite.sh                # core lane
#   ci/run-suite.sh --with-gpui    # core lane + the GPUI-linking builds
#
# Must be run inside the dev shell (`direnv exec .` / `nix develop -c`).

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT" || exit 2

WITH_GPUI=0
for arg in "$@"; do
	case "$arg" in
	--with-gpui) WITH_GPUI=1 ;;
	*)
		echo "unknown argument: $arg" >&2
		exit 2
		;;
	esac
done

export LD_LIBRARY_PATH="$REPO_ROOT/rust/target/debug:${LD_LIBRARY_PATH:-}"
NIMCACHE_ROOT="${NIMCACHE_ROOT:-$REPO_ROOT/nimcache/lane}"

# --- The subjects. -----------------------------------------------------
#
# `unittest`-based suites print `[OK] <name>` / `[FAILED] <name>` per
# case and are counted that way. The three assert-style scripts print one
# `name: … passed` checkpoint per block instead and have no unittest
# cases at all; they are counted by checkpoint and LABELLED as such,
# rather than being silently counted as zero — a zero that is
# indistinguishable from a suite that did not run is the whole defect
# this lane exists to make impossible.
UNITTEST_SUITES=(
	tests/test_window_callback_registry.nim
	tests/test_cross_renderer.nim
	tests/test_gui.nim
	tests/test_render_integration.nim
	tests/test_structural_comparison.nim
	# NH-M1: the reactive root seam (`renderGpui`). Listed here rather than
	# only under `just test-all`, which no workflow invokes — a verification
	# test that never runs in CI stops discriminating the moment the seam
	# regresses. Needs no extra flags: `nim.cfg` already carries
	# `--path:../isonim/src`, and this script exports LD_LIBRARY_PATH.
	tests/test_render_native_gpui_reactive.nim
	# PLAT-38: the widened event ABI and element focus, against the real
	# shim. Listed here and not only under `just test-all` for the reason
	# the line above gives — a verification suite no workflow invokes stops
	# discriminating the moment the seam regresses, and this one is the
	# only place `PLAT21-VG1`/`VG2`/`VG3` are asserted inside this repo.
	tests/test_input_focus.nim
	# GWIN-M1 (T3): window chrome state, the window-environment helper and
	# the launch options through the real shim.
	tests/test_window_environment.nim
	# Whether a window can open at all: the shim's `gpui_has_window_backend`
	# (this lane links the featureless shim, which must answer 0) and
	# `display_session`'s mirror of GPUI's Linux platform choice.
	tests/test_window_backend.nim
	# The loading boundary (`isonim_gpui/loading`): isonim's conformance
	# suite, the seven scenarios every renderer runs over its own backend.
	tests/test_loading_boundary_conformance.nim
	# The GPUI boundary's fallback as the shim's tree and the window see it:
	# element identity in place, the content kept, repaints, disposal.
	tests/test_loading_fallback.nim
	# No source or test names IsoNim's retired resource, suspense or
	# transition APIs, and no IsoNim file keeps hand-written async state.
	# Reads the sources only; needs no shim.
	tests/test_no_legacy_isonim_apis.nim
)
ASSERT_SCRIPTS=(
	tests/test_basic.nim
	tests/test_bindings.nim
	tests/test_renderer.nim
)
# test_performance.nim is a BENCHMARK, not a test: it prints timings and
# asserts nothing about them. It is compiled and run by the lane so a
# benchmark that stopped building is red, and it contributes no cases.
BENCHMARKS=(
	tests/test_performance.nim
)

# Written LAST, from a run (trap 4c), on 2026-09-17:
#   139 rust unit  +  10 window-registry  +  15 cross-renderer
# +  14 gui        +  31 render-integration  +  6 structural
# +   5 gpui-reactive
# +   1 basic      +   1 bindings           + 23 renderer checkpoints
# = 245
#
# Was 240 earlier on 2026-09-17, before NH-M1's
# `test_render_native_gpui_reactive` joined the lane; that suite's five
# cases were counted from a run of it, not predicted.
#
# Was 237 on 2026-09-15. The three are RS-M14b's shutdown-flag cases in
# `rust/gpui-nim-shim/src/window.rs`
# (`test_quit_request_is_latched_and_consumed_once`,
# `test_auto_quit_deadline_round_trips_and_disarms`,
# `test_reset_windows_clears_shutdown_state`). They are in the DEFAULT
# build deliberately: the flags are what `gpui_quit` /
# `gpui_quit_after_ms` write and what the event loop's poller reads, and
# only the poller half needs a compositor.
#
# `nim: test_gui` stays at 14 because the windowed pixel suite is behind
# `when defined(gpuiBackend)` and this lane compiles without it. That
# suite's home is `just test-gui` and the `gui-tests` CI job; a count
# that moved here when the GUI lane changed would mean the two lanes had
# stopped being separable.
#
# The two `--features` runs are DELIBERATELY not in this total: they are
# conditional on `--with-gpui`, and a total that changed with a flag
# would be a fingerprint that means two different things.
# PLAT-38, 2026-09-22, written LAST and from a run (trap 4c):
#   151 rust unit  +  10 window-registry  +  15 cross-renderer
# +  14 gui        +  31 render-integration  +  6 structural
# +   0 gpui-reactive   <-- SEE BELOW, this is not a zero anybody chose
# +  26 input-focus
# +   1 basic      +   1 bindings           + 23 renderer checkpoints
# = 278
#
# Two terms moved and one of them is not this milestone's.
#
#   * rust 139 -> 151. Six are PLAT-38's `input` module; the other six
#     arrived with PLAT-37 in the same window.
#   * `test_input_focus` is new: PLAT-38's widened event ABI and element
#     focus, driven against the real shim.
#   * **`test_render_native_gpui_reactive` contributes 0 because it does
#     not COMPILE**, and it is a SIBLING drift rather than a regression
#     here: `src/isonim_gpui/reactive_root.nim` re-exports
#     `isonim/renderers/native.NativeRootAccessor` and that symbol is not
#     in the `../isonim` checkout this workspace carries
#     (`grep -rn NativeRootAccessor ../isonim/src` returns nothing).
#     `reactive_root.nim` is untouched by PLAT-38 and the lane was already
#     red on it. Its five cases are therefore ABSENT from the figure above
#     rather than predicted into it — when the sibling is repaired this
#     becomes 283 and the drift check will say so, which is the check
#     doing its job rather than a number to pre-empt.
#
# PLAT-42, 2026-09-23, written LAST and from a run (trap 4c):
#   155 rust unit  +  10 window-registry  +  15 cross-renderer
# +  14 gui        +  31 render-integration  +  6 structural
# +   5 gpui-reactive
# +  26 input-focus
# +   1 basic      +   1 bindings           + 23 renderer checkpoints
# = 287
#
#   * rust 151 -> 155. Two are the render plan's element-attribute tests
#     (`feat(plan): report element attributes`, which landed without moving
#     this figure — the lane said so by drifting); one is `frame_stats`'s;
#     one is `input::key_for_consumer`'s (the typed character delivered).
#   * gpui-reactive 0 -> 5: the prediction above, fulfilled. The workspace's
#     `../isonim` was fast-forwarded to its `dev`, which carries
#     `NativeRootAccessor`, and the suite compiles and runs its five cases.
# 2026-09-30, written LAST and from a run (trap 4c):
#   157 rust unit  +  10 window-registry  +  15 cross-renderer
# +  14 gui        +  31 render-integration  +  6 structural
# +   5 gpui-reactive
# +  27 input-focus
# +   1 basic      +   1 bindings           + 23 renderer checkpoints
# = 290
#
#   * rust 155 -> 157: `render_sync`'s per-side border/padding and
#     absolute-placement keys (the window now draws them), and `window`'s
#     host tick (`gpui_set_tick`: armed, disarmed, reset with the windows).
#   * input-focus 26 -> 27: a pointer event decodes its window position,
#     and a wheel its delta.
#   The windowed border/weight/pointer/tick suite (`tests/test_gui_borders.nim`)
#   needs a compositor and a virtual pointer and is NOT in this total; its
#   home is `just test-gui-borders`.
# GWIN-M1, 2026-10-13, written LAST and from a run (trap 4c):
#   167 rust unit  +  10 window-registry  +  15 cross-renderer
# +  14 gui        +  31 render-integration  +  6 structural
# +   5 gpui-reactive
# +  28 input-focus
# +  17 window-environment
# +   1 basic      +   1 bindings           + 23 renderer checkpoints
# = 318
#
#   * rust 157 -> 167. Seven are GWIN-M1's `window` tests (chrome state
#     and its dispatch, the default state, the button-layout syntax, GPUI's
#     fallback layout not passed off as the desktop's, the decorations
#     override, the launch options, the run-time title). The
#     other three landed since 2026-09-30 without moving this figure:
#     `clipboard`'s `write_keeps_the_text_and_one_pending_copy` (76b2a2c),
#     `render_sync`'s `test_styles_text_decoration` (a76a77d) and
#     `window`'s `test_every_arming_moves_the_generation` (11b2faa).
#   * input-focus 27 -> 28: a76a77d's modifier-change event kind.
#   * window-environment is new: GWIN-M1's T3 suite.
#   * bindings stays one checkpoint, but it was RED before this change:
#     76b2a2c declared `gpui_write_clipboard` / `gpui_clipboard_text` and
#     `test_bindings` never exercised them. Both are now covered there.
# GWIN-M2, 2026-10-16, written LAST and from a run (trap 4c): 324.
#   * rust 167 -> 173: `frame`'s five geometry tests (no frame under
#     server-side decorations, a band on every untiled side, none when
#     maximized, none on a tiled side, every edge and corner found where it
#     is with corners winning) and `window`'s content-origin round trip.
#   The frame's own window suite (`tests/test_gui_window_frame.nim`) needs a
#   compositor and GuiAssert and is NOT in this total; its home is
#   `just test-gui-window-frame`.
# GWIN-M3, 2026-10-16, written LAST and from a run (trap 4c): 329.
#   * rust 173 -> 178: `regions`' four (the attribute's values, pointer
#     listeners as implicitly no-drag, a claim lasting one press, one press
#     arming one move) and `window`'s queue of window operations.
# GWIN-M4, 2026-10-16, written LAST and from a run (trap 4c): 332.
#   * rust 178 -> 181: `regions`' fallback-title-bar button policy — a
#     configured layout followed, unsupported operations dropped, the
#     platform convention when none is configured (the cases
#     `test_window_environment.nim` runs against the Nim helper).
# 2026-10-20, written LAST and from a run (trap 4c), at `058d5e1` with the
# window-backend change uncommitted: 372.
#   * THE LANE WAS ALREADY RED BEFORE THIS CHANGE, by drift: at `058d5e1`
#     unmodified, `cargo test` passed 211 Rust cases (measured, with only
#     this change's `lib.rs` stashed), where the GWIN-M4 figure was 181 and
#     the 336 above was never annotated. So 336 -> 362 is the Rust cases that
#     landed since without moving this figure.
#   * 362 -> 372 is this change: `lib.rs`'s
#     `test_has_window_backend_matches_the_build` (+1) and the new
#     `tests/test_window_backend.nim` (+9: the shim's answer and
#     `display_session`'s mirror of GPUI's platform choice).
#   * `test_bindings` stays one checkpoint, but it was RED at `058d5e1`:
#     06acc9f declared `gpui_font_report` without exercising it there. It is
#     covered now, beside `gpui_has_window_backend`.
# 2026-10-21, written LAST and from a run (trap 4c), at `d4325e9` with the
# window-activation change uncommitted: 382.
#   * rust 212 -> 217: `window`'s four activation-edge cases (the edge and
#     only the edge, a deactivation no frame sampled, only to an opted-in
#     window, after the same sample's state dispatch) and `lib.rs`'s C-ABI
#     round trip of it.
#   * window-environment 17 -> 22: `onWindowActivated`'s five cases.
# 2026-11-08, written LAST and from a run (trap 4c), at `c374ad4`: 399.
#   * THE LANE WAS RED BY DRIFT AGAIN: four commits added default-build Rust
#     cases without moving this figure. rust 217 -> 234, every other
#     subject unchanged:
#       `d903afa` +1  (`render_sync`: a container that spaces its children)
#       `b2958f8` +13 (`render_sync`: +15 / -2, fused padded spans)
#       `fbce43d` +1  (`layout_bounds`: the laid-out bounds read-back)
#       `c374ad4` +2  (`render_sync`: pictures, italic, text-align, masks)
#     The same commits' `gpui_app.rs` and `tests/gpui_rendering.rs` cases
#     are `gpui-backend` / `gpui-headless` only, so they are counted by the
#     `--with-gpui` arms, not here.
# 2026-11-09, written LAST and from a run (trap 4c), at `de9d6e4` with the
# whole-subtree snapshot (`gpui_snapshot_tree`) uncommitted: 401.
#   * THE LANE WAS ALREADY RED BY DRIFT at `de9d6e4` unmodified: `cargo test`
#     passed 235 Rust cases there (measured in a clean worktree), where the
#     figure above counted 217, so the lane read 400 against 382.
#   * 400 -> 401 is this change: `lib.rs`'s
#     `test_snapshot_tree_preorder_with_attributes` (+1). `test_bindings`
#     stays one checkpoint (it covers the two new bindings) and
#     `test_renderer`'s snapshot checks sit in its tree-operations block.
# 2026-11-12, written LAST and from a run (trap 4c), at `62298a8` merged
# with `agents` at `9833561`: 403.
#   * The two entries above were written in parallel on two branches from
#     the same 382 base, so neither counts the other's commits. The merge
#     runs rust 238: the 234 of the `c374ad4` entry plus one default-build
#     Rust case from each of `de9d6e4` (`render_sync`), `28f1113` (`lib.rs`,
#     the +1 named above), `dd50286` (`lib.rs`) and `9833561`
#     (`layout_bounds`). Every Nim subject is unchanged (165 cases).
# 2026-11-17, written LAST and from a run (trap 4c), at `2db29d9` with the
# incremental-rendering change uncommitted: 412.
#   * THE LANE WAS ALREADY RED BY DRIFT at `2db29d9` unmodified: its
#     default-build `cargo test --lib` passed 245 Rust cases (measured in a
#     clean worktree), where the figure above counted 238, so the lane read
#     410 against 403.
#   * 410 -> 412 is this change: `render_sync`'s two incremental-plan cases
#     (the plan equals the reference walk over random histories; a change
#     rebuilds its path and nothing beside it). Its `cached_views` and probe
#     cases are `gpui-backend` only, counted by the `--with-gpui` arm. Every
#     Nim subject is unchanged (165 cases).
# 2026-11-26, written LAST and from a run (trap 4c), at `29c6c6a` (the
# `agents-to-dev-2026-11-26` cut) with its stabilisation fixes uncommitted:
# 419.
#   * THE LANE WAS RED BY DRIFT at `29c6c6a`: three commits added cases
#     without moving this figure, and `29c6c6a` itself left
#     `cargo test` uncompilable (its `input.rs` test still destructured the
#     four-field payload), so the lane read 0 Rust cases there. With that
#     test repaired, rust 247 -> 253 and input-focus 28 -> 29, every other
#     subject unchanged:
#       `1489587` +1 (`lib.rs`: the string-out exports share one protocol)
#       `691815d` +5 (`conic`: the gradient's parse and its sector)
#       `29c6c6a` +1 (`test_input_focus`: a key event's platform time)
#     `936f27d`'s text-decoration case is in `gpui_app.rs`, which the default
#     build does not compile; it is counted by the `--with-gpui` arms.
# 2026-11-29, written LAST and from a run (trap 4c), at `48836f8` with the
# loading boundary uncommitted: 426, then 431 with its fallback suite, then
# 439 with the grep gate on the retired async APIs.
#   * 419 at `48836f8` unmodified (measured: the lane OK, with and without
#     `--with-gpui`), so no drift this time.
#   * 419 -> 426 is this change: `test_loading_boundary_conformance`'s seven
#     cases (isonim's loading-boundary conformance suite over the shim).
#   * 426 -> 431: `test_loading_fallback`'s five cases (the fallback in the
#     shim's element tree).
#   * 431 -> 439: `test_no_legacy_isonim_apis`'s eight cases (the grep gate
#     on the retired async APIs, with its planted controls).
# 2026-12-05, from a run at `3883f9d` (isonim pinned at `dc62a0bf`): 441.
#   * 439 -> 441: `test_loading_boundary_conformance`'s seven cases became
#     nine. isonim's shared conformance suite gained two scenarios between
#     the pins `db4c4a4c` and `dc62a0bf` (isonim `a903da00`, `d3a00ab5`).
#     No other subject's count moved.
# 2026-12-18, written LAST and from a run (trap 4c), at `1aead14` with the
# style read-back (`gpui_get_style`) uncommitted: 443.
#   * 441 at `1aead14` unmodified (measured: the lane OK), so no drift.
#   * rust 253 -> 254: `lib.rs`'s `test_get_style_reads_the_stored_value`.
#   * renderer checkpoints 23 -> 24: `test_renderer`'s `style read-back
#     passed`.
#   The `--with-gpui` arms passed too (310 and 278, not in this total).
# 2026-12-28, written LAST and from a run (trap 4c), with the empty-attribute
# presence query (`gpui_has_attribute`) uncommitted: 444.
#   * 443 at `agents` unmodified would have been the previous figure; this
#     run is 444 because rust 254 -> 255: `lib.rs`'s
#     `test_has_attribute_distinguishes_empty_from_absent`.
#   * `test_bindings` stays one checkpoint (it covers the new binding) and
#     `test_renderer`'s empty-value checks sit in its tree-operations block.
#   The GPUI reconciler identity suite (`tests/test_gpui_reconciler_identity.nim`)
#   is still run by `just test-reconciler`, not by this lane, as before.
EXPECTED_CASES=444

total_cases=0
failed_steps=()
declare -a REPORT

echo "=========================================================="
echo "isonim-gpui lane   (gpui-linking builds: $([ "$WITH_GPUI" -eq 1 ] && echo INCLUDED || echo 'EXCLUDED — pass --with-gpui'))"
echo "=========================================================="

# --- 0. Gates ----------------------------------------------------------
run_gate() {
	local name="$1"
	shift
	echo ""
	echo "--- $name"
	local out rc
	out="$("$@" 2>&1)"
	rc=$?
	printf '%s\n' "$out"
	[ "$rc" -eq 0 ] || failed_steps+=("$name (rc=$rc)")
	REPORT+=("$(printf '%-46s rc=%-3s cases=%s' "$name" "$rc" "n/a (gate)")")
}

run_gate "gate: GPUI pin is one version" ./tools/check_gpui_pin.sh
run_gate "gate: Rust exports == Nim bindings" ./tools/check_bindings.sh
# The same claim, enumerated in the LINKED IMAGE rather than in the
# source text. The gate above is `cfg`-blind and passed 62 == 62 on a
# default build that exported 56, while every GPUI launcher died at load
# with "could not import: gpui_bump_generation". Traps §18.
run_gate "gate: Nim bindings == built shim exports" ./tools/check_exported_symbols.sh
run_gate "gate: explicit shim path controls the loader" bash ci/test-shim-path.sh
run_gate "gate: the shim input digest sees every input state" bash ci/test-shim-input-digest.sh
run_gate "gate: trap-13 assertion-helper sweep" python3 tools/trap13-assertion-helper-sweep.py tests src

# --- 1. The Rust shim --------------------------------------------------
# A failing cargo step must show its CAUSE, not just its summary. The
# filtered views below (`tail -5`, the `^test result|^running|^error` grep)
# keep a passing log short, but on a failure they reduce a link error to
# "error: linking with `cc` failed: exit status: 1" and drop rustc's
# `note:` block -- the linker command line and the undefined symbols or
# missing `-l` libraries it reports. That is how the linux-arm64
# `--with-gpui` lane failed on CI with no diagnosable output. Print the
# tail of the captured output (the whole of it when shorter) whenever the
# step exits non-zero. Pass/fail and case counting are untouched: this
# only adds output.
CARGO_FAILURE_TAIL_LINES=200
show_cargo_failure() { # step-name, rc, captured-output
	[ "$2" -eq 0 ] && return 0
	echo "--- $1 FAILED (rc=$2); last $CARGO_FAILURE_TAIL_LINES lines of its output:"
	printf '%s\n' "$3" | tail -n "$CARGO_FAILURE_TAIL_LINES"
	echo "--- end of $1 output"
}

echo ""
echo "--- rust: cargo build"
cargo_out="$(cd rust && cargo build 2>&1)"
cargo_rc=$?
printf '%s\n' "$cargo_out" | tail -5
show_cargo_failure "rust: cargo build" "$cargo_rc" "$cargo_out"
[ "$cargo_rc" -eq 0 ] || failed_steps+=("rust: cargo build (rc=$cargo_rc)")
REPORT+=("$(printf '%-46s rc=%-3s cases=%s' "rust: cargo build" "$cargo_rc" "n/a")")

echo ""
echo "--- rust: cargo test"
cargo_out="$(cd rust && cargo test 2>&1)"
cargo_rc=$?
printf '%s\n' "$cargo_out" | grep -E '^test result|^running|^error' || true
show_cargo_failure "rust: cargo test" "$cargo_rc" "$cargo_out"
[ "$cargo_rc" -eq 0 ] || failed_steps+=("rust: cargo test (rc=$cargo_rc)")
rust_cases="$(printf '%s\n' "$cargo_out" |
	sed -n 's/^test result: ok\. \([0-9]\{1,\}\) passed.*/\1/p' |
	awk '{s+=$1} END {print s+0}')"
rust_failed="$(printf '%s\n' "$cargo_out" |
	sed -n 's/^test result: .*\. [0-9]\{1,\} passed; \([0-9]\{1,\}\) failed.*/\1/p' |
	awk '{s+=$1} END {print s+0}')"
if [ "$rust_cases" -lt 1 ]; then
	echo "REFUSING: parsed 0 Rust cases out of a run that exited $cargo_rc." >&2
	echo "The parser has stopped reading cargo's output; the total below" >&2
	echo "would be an undercount that looks like a clean lane (trap 4)." >&2
	failed_steps+=("rust: case parser read nothing")
fi
total_cases=$((total_cases + rust_cases))
REPORT+=("$(printf '%-46s rc=%-3s cases=%s (failed=%s)' "rust: cargo test" "$cargo_rc" "$rust_cases" "$rust_failed")")

if [ "$WITH_GPUI" -eq 1 ]; then
	for feat in gpui-backend gpui-headless; do
		echo ""
		echo "--- rust: cargo test --features $feat"
		cargo_out="$(cd rust && cargo test --features "$feat" 2>&1)"
		cargo_rc=$?
		printf '%s\n' "$cargo_out" | grep -E '^test result|^running|^error' || true
		show_cargo_failure "rust: cargo test --features $feat" "$cargo_rc" "$cargo_out"
		[ "$cargo_rc" -eq 0 ] || failed_steps+=("rust: cargo test --features $feat (rc=$cargo_rc)")
		feat_cases="$(printf '%s\n' "$cargo_out" |
			sed -n 's/^test result: ok\. \([0-9]\{1,\}\) passed.*/\1/p' |
			awk '{s+=$1} END {print s+0}')"
		REPORT+=("$(printf '%-46s rc=%-3s cases=%s (not in total)' "rust: --features $feat" "$cargo_rc" "$feat_cases")")
	done

	# What the CSS list (`isonim_gpui/css_capabilities`) says against what
	# GPUI is given, which only a shim with GPUI in it can tell. The suites
	# below need the featureless shim back, which the second build restores.
	echo ""
	echo "--- nim: tests/test_renderer_css_capabilities.nim (shim with gpui-headless)"
	css_out="$( (cd rust && cargo build --features gpui-headless) 2>&1 &&
		nim c -r --hints:off --warnings:off \
			--nimcache:"$NIMCACHE_ROOT/test_renderer_css_capabilities" \
			tests/test_renderer_css_capabilities.nim 2>&1)"
	css_rc=$?
	printf '%s\n' "$css_out" | tail -25
	css_cases="$(printf '%s\n' "$css_out" | grep -c -E '^[[:space:]]*\[OK\] ')"
	[ "$css_rc" -eq 0 ] && [ "$css_cases" -ge 1 ] ||
		failed_steps+=("nim: test_renderer_css_capabilities (rc=$css_rc, $css_cases cases)")
	REPORT+=("$(printf '%-46s rc=%-3s cases=%s (not in total)' "nim: test_renderer_css_capabilities" "$css_rc" "$css_cases")")
	(cd rust && cargo build) >/dev/null 2>&1 || failed_steps+=("rust: cargo build after the CSS suite")
else
	REPORT+=("$(printf '%-46s %s' "nim: test_renderer_css_capabilities" "NOT RUN — pass --with-gpui")")
	REPORT+=("$(printf '%-46s %s' "rust: --features gpui-backend" "NOT RUN — pass --with-gpui")")
	REPORT+=("$(printf '%-46s %s' "rust: --features gpui-headless" "NOT RUN — pass --with-gpui")")
fi

# --- 2. The Nim suites -------------------------------------------------
run_nim() { # file, kind
	local file="$1" kind="$2"
	local base cache out rc cases
	base="$(basename "$file" .nim)"
	cache="$NIMCACHE_ROOT/$base"
	echo ""
	echo "--- nim: $file"
	out="$(nim c -r --hints:off --warnings:off --nimcache:"$cache" "$file" 2>&1)"
	rc=$?
	printf '%s\n' "$out" | tail -25
	[ "$rc" -eq 0 ] || failed_steps+=("nim: $file (rc=$rc)")

	case "$kind" in
	unittest)
		cases="$(printf '%s\n' "$out" | grep -c -E '^[[:space:]]*\[(OK|FAILED)\] ')"
		if [ "$rc" -eq 0 ] && [ "$cases" -lt 1 ]; then
			echo "REFUSING: $file exited 0 and produced no [OK]/[FAILED] lines." >&2
			failed_steps+=("nim: $file ran no cases")
		fi
		total_cases=$((total_cases + cases))
		REPORT+=("$(printf '%-46s rc=%-3s cases=%s' "nim: $base" "$rc" "$cases")")
		;;
	assert)
		# Not "^${base}:" — `test_basic.nim` prints its checkpoint as
		# `isonim-gpui: compile check passed`, so a basename-anchored
		# pattern read ZERO out of a suite that ran, which the lane
		# correctly refused rather than totalling as nothing.
		# Anchored to the CHECKPOINT FORM (`<prefix>: <text> passed`), not
		# to the basename: `test_basic.nim` prints its checkpoint as
		# `isonim-gpui: compile check passed`, so a `^${base}:` pattern
		# read ZERO out of a suite that had run — which the lane refused,
		# correctly, rather than totalling it as nothing. Not anchored at
		# the END either: one line reads `… passed (150 callbacks)`.
		cases="$(printf '%s\n' "$out" | grep -c -E '^[^ :]+: .*(passed|verified)')"
		if [ "$rc" -eq 0 ] && [ "$cases" -lt 1 ]; then
			echo "REFUSING: $file exited 0 and printed no checkpoints." >&2
			failed_steps+=("nim: $file printed no checkpoints")
		fi
		total_cases=$((total_cases + cases))
		REPORT+=("$(printf '%-46s rc=%-3s cases=%s (assert-style checkpoints)' "nim: $base" "$rc" "$cases")")
		;;
	bench)
		REPORT+=("$(printf '%-46s rc=%-3s cases=%s' "nim: $base" "$rc" "0 (benchmark, asserts nothing)")")
		;;
	esac
}

for f in "${UNITTEST_SUITES[@]}"; do run_nim "$f" unittest; done
for f in "${ASSERT_SCRIPTS[@]}"; do run_nim "$f" assert; done
for f in "${BENCHMARKS[@]}"; do run_nim "$f" bench; done

# --- 3. The tally ------------------------------------------------------
echo ""
echo "=========================================================="
echo "isonim-gpui lane — per-subject report"
echo "=========================================================="
printf '%s\n' "${REPORT[@]}"
echo "----------------------------------------------------------"
echo "TOTAL CASES: $total_cases   (expected $EXPECTED_CASES)"
if [ "$WITH_GPUI" -eq 0 ]; then
	echo "SUBSET RUN:  everything EXCEPT 'cargo test --features gpui-backend'"
	echo "             and '--features gpui-headless'. Those two are the only"
	echo "             steps that compile GPUI itself; the three Rust"
	echo "             integration test files are each #![cfg(feature=...)]"
	echo "             and report 'running 0 tests' without them."
fi

if [ "$total_cases" -ne "$EXPECTED_CASES" ]; then
	echo ""
	echo "CASE COUNT DRIFT: the lane ran $total_cases cases, not $EXPECTED_CASES."
	echo "A count that moves demands an explanation: either a suite stopped"
	echo "running (which does not fail — it ceases to exist) or cases were"
	echo "added. If they were added, update EXPECTED_CASES in $0 from THIS run."
	failed_steps+=("case count drift: $total_cases != $EXPECTED_CASES")
fi

echo ""
if [ "${#failed_steps[@]}" -eq 0 ]; then
	echo "LANE RESULT: OK — $total_cases cases, 0 failing steps."
	exit 0
fi
echo "LANE RESULT: FAILED — ${#failed_steps[@]} step(s):"
printf '  - %s\n' "${failed_steps[@]}"
exit 1
