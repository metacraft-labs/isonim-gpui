//! C FFI shim for GPUI, exposing the 13 procs required by IsoNim's RendererBackend.
//!
//! Each function uses `extern "C"` with `#[no_mangle]` so Nim can link against the
//! compiled cdylib. Element handles are opaque pointers managed on the Rust side.
//!
//! ## Architecture
//!
//! GPUI is a hybrid immediate/retained mode GPU-accelerated UI framework. IsoNim
//! needs imperative tree manipulation. We bridge this by:
//!
//! 1. Maintaining a **shadow tree** of `Node` structs in Rust (`tree` module).
//! 2. Exposing the 13 RendererBackend operations as `extern "C"` functions that
//!    manipulate this tree imperatively.
//! 3. A separate render-sync step (M4+) will translate the shadow tree into
//!    GPUI's element model (div, text, img) for actual rendering.
//!
//! Element handles (`*mut GpuiElement`) are thin wrappers around `NodeId` values.
//! They are heap-allocated so the Nim side can hold them as opaque pointers.
//!
//! ## GPUI API Background
//!
//! GPUI's element model is declarative. Elements are created via builder functions:
//! - `div()` -> `Div` (general-purpose flexbox container, the workhorse)
//! - `img()` -> `Img` (image rendering with caching)
//! - `svg()` -> `Svg` (SVG rendering)
//! - `canvas()` -> `Canvas` (custom painting)
//! - Strings implement `IntoElement` for text content
//!
//! Children are added via `.child(elem)` / `.children(iter)` (ParentElement trait).
//! Styling uses Tailwind-inspired builder methods: `.bg()`, `.flex()`, `.w()`, etc.
//! Events use `.on_mouse_up()`, `.on_key_down()`, `.on_action()`, etc.
//!
//! State is managed through `Entity<T>` handles owned by the `App` context.
//! Views implement `Render` (stateful, `&mut self`) or `RenderOnce` (stateless,
//! consumes `self`). Re-renders are triggered by `cx.notify()`.
//!
//! Since GPUI has NO imperative DOM API (no appendChild, no removeChild), the
//! shadow tree is essential: IsoNim mutates it imperatively, and the render-sync
//! step translates it to GPUI's declarative builders each frame.

// Modules are pub so integration tests can access the shadow tree, render plan,
// and window state.
// PLAT-38: element focus and payload-carrying event delivery. Feature-less —
// it is part of the shadow tree's contract, not of the GPUI backend, so the
// exported symbol set does not depend on which features the cdylib was built
// with (see `gpui_headless_unavailable.rs`'s module docs for what that rule
// exists to prevent).
pub mod frame;
pub mod regions;
pub mod input;
// PLAT-50 (CodeTracer): the system clipboard, for a click that copies.
// Feature-less for `input`'s reason.
pub mod clipboard;
// PLAT-42: frame timing. Feature-less for `input`'s reason.
pub mod frame_stats;
// CTF-P1b (CodeTracer): where the window laid an opted-in element out, read
// back for a host comparing its layout with another renderer's. Feature-less
// for `input`'s reason.
pub mod layout_bounds;
// The text an element that declares `text-overflow`
// drew, and the characters its cut drops before the ellipsis. Feature-less
// store for `input`'s reason; the element itself needs a GPUI feature.
pub mod cut_text;
// The two-stop conic gradient (`background-image`): its parse and the
// sector it paints, pure and feature-less; `gpui_app` paints with it.
pub mod conic;
pub mod render_sync;
#[allow(dead_code)]
pub mod tree;
#[allow(dead_code)]
pub mod window;
// RS-M14 Phase 2: `gpui_app` is reused by the new headless rendering path
// (`gpui_headless`) — both features need access to `NimRootView`,
// `render_plan_to_gpui`, and the style/colour helpers. The
// `launch_gpui_app` function itself is still gpui-backend-only; we just
// widen the module-level gate so its inner items are visible to the
// headless path too.
#[cfg(any(feature = "gpui-backend", feature = "gpui-headless"))]
pub mod gpui_app;
// Cached GPUI views at measured subtree boundaries, invalidated by the
// shadow tree's dirty marks (the module documentation has the policy).
#[cfg(any(feature = "gpui-backend", feature = "gpui-headless"))]
pub mod cached_views;
// macOS only, and it is the reason `gpui_launch` returns at all on that
// platform: `MacPlatform::quit` is `-[NSApplication terminate:]`, which
// does not unwind. Read this module's header before touching the shutdown
// poller. The file carries its own `#![cfg(…)]`, so the `mod` here is
// unconditional and the module is empty off macOS.
#[cfg(feature = "gpui-headless")]
pub mod gpui_headless;
pub mod mac_event_loop;
// macOS only, and the reason the `wide` viewport is honoured at all on a
// display narrower than it: gpui's window class inherits `NSWindow`'s
// `constrainFrameRect:toScreen:`, which fits the window to the screen's
// visible frame, and Chromium — hence the Electron front-end this one is
// being matched to — overrides exactly that. The file carries its own
// `#![cfg(…)]`, so the `mod` here is unconditional and the module is empty
// off macOS.
pub mod mac_window_frame;
// …and its feature-less counterpart, so the cdylib's EXPORTED SYMBOL SET
// does not depend on which features it was built with. Without this a
// plain `cargo build` produced 56 exports while `bindings.nim` imported
// 62 under one `{.push dynlib.}`, and every GPUI launcher died before
// `main` with "could not import: gpui_bump_generation". Read
// `gpui_headless_unavailable.rs`'s module docs before changing either
// gate.
#[cfg(not(feature = "gpui-headless"))]
pub mod gpui_headless_unavailable;

use std::ffi::CStr;
use std::os::raw::c_char;
use std::sync::Mutex;

use tree::{EventListener, Node, NodeId, Tree};

/// The two-call sizing protocol every string-returning export of this shim
/// shares: called with a null `buf` (or `buf_len == 0`) it writes nothing and
/// answers the byte length of `s`; called with a buffer it writes as much of
/// `s` as fits with room for a NUL terminator, NUL-terminates it, and answers
/// the full length again, so a caller sees truncation by comparing the answer
/// with the size it passed. One implementation, so the terminator rule and
/// the truncation rule cannot differ between exports.
pub(crate) fn write_str_out(s: &str, buf: *mut u8, buf_len: u64) -> u64 {
    let bytes = s.as_bytes();
    let needed = bytes.len() as u64;
    if buf.is_null() || buf_len == 0 {
        return needed;
    }
    let to_copy = std::cmp::min(bytes.len(), (buf_len - 1) as usize);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf, to_copy);
        *buf.add(to_copy) = 0;
    }
    needed
}
use window::{CloseCallback, FocusCallback, ResizeCallback};

/// Global shadow tree protected by a mutex.
/// All extern "C" functions lock this to perform tree operations.
pub static TREE: std::sync::LazyLock<Mutex<Tree>> =
    std::sync::LazyLock::new(|| Mutex::new(Tree::new()));

/// Global root node ID for the render-sync bridge.
/// Set by `gpui_launch()` so the GPUI view knows which node is the root.
pub static ROOT_NODE_ID: std::sync::LazyLock<Mutex<NodeId>> =
    std::sync::LazyLock::new(|| Mutex::new(NodeId::NULL));

/// Global event dispatcher function pointer, registered by Nim via
/// `gpui_set_event_dispatcher`. When set, event listeners that have a
/// `callback_id > 0` are dispatched through this function instead of
/// calling a C function pointer directly.
///
/// **PLAT-38 WIDENED THIS, AND THE SECOND PARAMETER IS THE WHOLE POINT OF
/// THAT MILESTONE.** It used to be `extern "C" fn(callback_id: i32)`, so the
/// only thing a dispatched event could tell its handler was *which handler it
/// was* — a key could not be delivered, and the one binding that needed to
/// encoded the key in the event NAME (`vockey:Down`) because the name was the
/// only channel with any room in it. `payload` is null for an event that
/// carries nothing (a click), and points at a caller-stack
/// `GpuiEventPayload` for the duration of the call otherwise; a handler that
/// needs it past the call must copy it.
pub type EventDispatcher = extern "C" fn(callback_id: i32, payload: *const input::GpuiEventPayload);

pub(crate) static EVENT_DISPATCHER: std::sync::LazyLock<Mutex<Option<EventDispatcher>>> =
    std::sync::LazyLock::new(|| Mutex::new(None));

/// Lock the global tree, recovering from poison if needed.
/// Since the tree is always in a valid (if inconsistent) state after a panic,
/// we simply clear the poison and continue.
pub fn lock_tree() -> std::sync::MutexGuard<'static, Tree> {
    match TREE.lock() {
        Ok(guard) => guard,
        Err(poisoned) => poisoned.into_inner(),
    }
}

/// Opaque handle to a GPUI element. Wraps a NodeId.
/// Allocated on the heap via Box so Nim holds a stable pointer.
#[repr(C)]
pub struct GpuiElement {
    node_id: u64,
}

/// Helper: convert a raw C string pointer to a Rust &str.
/// Returns "" if the pointer is null or not valid UTF-8.
pub(crate) unsafe fn cstr_to_str<'a>(ptr: *const c_char) -> &'a str {
    if ptr.is_null() {
        return "";
    }
    match CStr::from_ptr(ptr).to_str() {
        Ok(s) => s,
        Err(_) => "",
    }
}

/// Helper: allocate a GpuiElement handle on the heap for the given NodeId.
/// Returns null if the id is NULL.
pub(crate) fn node_id_to_handle(id: NodeId) -> *mut GpuiElement {
    if id.is_null() {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(GpuiElement { node_id: id.0 }))
}

/// Helper: extract NodeId from a handle pointer. Returns NodeId::NULL if null.
pub(crate) unsafe fn handle_to_node_id(handle: *mut GpuiElement) -> NodeId {
    if handle.is_null() {
        NodeId::NULL
    } else {
        NodeId((*handle).node_id)
    }
}

// ===========================================================================
// 13 RendererBackend extern "C" functions
// ===========================================================================

// ---------------------------------------------------------------------------
// 1. createElement
// ---------------------------------------------------------------------------

/// Create a new element with the given tag name.
///
/// Returns a heap-allocated handle that the caller (Nim) must hold.
/// The element is added to the global shadow tree but not attached to any parent.
///
/// **GPUI mapping:** During render-sync, the tag determines which GPUI builder
/// is used (div, img, svg, or text container). See `tree::tag_to_gpui_kind`.
#[no_mangle]
pub extern "C" fn gpui_create_element(tag: *const c_char) -> *mut GpuiElement {
    let tag_str = unsafe { cstr_to_str(tag) };
    let node = Node::new_element(tag_str);
    let mut tree = lock_tree();
    let id = tree.insert(node);
    node_id_to_handle(id)
}

// ---------------------------------------------------------------------------
// 2. createTextNode
// ---------------------------------------------------------------------------

/// Create a text node with the given content.
#[no_mangle]
pub extern "C" fn gpui_create_text_node(text: *const c_char) -> *mut GpuiElement {
    let text_str = unsafe { cstr_to_str(text) };
    let node = Node::new_text(text_str);
    let mut tree = lock_tree();
    let id = tree.insert(node);
    node_id_to_handle(id)
}

// ---------------------------------------------------------------------------
// 3. appendChild
// ---------------------------------------------------------------------------

/// Append `child` as the last child of `parent`.
#[no_mangle]
pub extern "C" fn gpui_append_child(parent: *mut GpuiElement, child: *mut GpuiElement) {
    let parent_id = unsafe { handle_to_node_id(parent) };
    let child_id = unsafe { handle_to_node_id(child) };
    if parent_id.is_null() || child_id.is_null() {
        return;
    }
    let mut tree = lock_tree();
    tree.append_child(parent_id, child_id);
    window::request_repaint();
}

// ---------------------------------------------------------------------------
// 4. insertBefore
// ---------------------------------------------------------------------------

/// Insert `child` before `reference` within `parent`.
/// If `reference` is null, appends child instead.
#[no_mangle]
pub extern "C" fn gpui_insert_before(
    parent: *mut GpuiElement,
    child: *mut GpuiElement,
    reference: *mut GpuiElement,
) {
    let parent_id = unsafe { handle_to_node_id(parent) };
    let child_id = unsafe { handle_to_node_id(child) };
    let ref_id = unsafe { handle_to_node_id(reference) };
    if parent_id.is_null() || child_id.is_null() {
        return;
    }
    let mut tree = lock_tree();
    tree.insert_before(parent_id, child_id, ref_id);
    window::request_repaint();
}

// ---------------------------------------------------------------------------
// 5. removeChild
// ---------------------------------------------------------------------------

/// Remove `child` from `parent`.
#[no_mangle]
pub extern "C" fn gpui_remove_child(parent: *mut GpuiElement, child: *mut GpuiElement) {
    let parent_id = unsafe { handle_to_node_id(parent) };
    let child_id = unsafe { handle_to_node_id(child) };
    if parent_id.is_null() || child_id.is_null() {
        return;
    }
    let mut tree = lock_tree();
    tree.remove_child(parent_id, child_id);
    window::request_repaint();
}

// ---------------------------------------------------------------------------
// 6. setAttribute
// ---------------------------------------------------------------------------

/// Set attribute `name` to `value` on `node`.
#[no_mangle]
pub extern "C" fn gpui_set_attribute(
    node: *mut GpuiElement,
    name: *const c_char,
    value: *const c_char,
) {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return;
    }
    let name_str = unsafe { cstr_to_str(name) };
    let value_str = unsafe { cstr_to_str(value) };
    let mut tree = lock_tree();
    if let Some(n) = tree.get_mut(node_id) {
        n.attributes
            .insert(name_str.to_string(), value_str.to_string());
        window::request_repaint();
    }
}

// ---------------------------------------------------------------------------
// 7. removeAttribute
// ---------------------------------------------------------------------------

/// Remove attribute `name` from `node`.
#[no_mangle]
pub extern "C" fn gpui_remove_attribute(node: *mut GpuiElement, name: *const c_char) {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return;
    }
    let name_str = unsafe { cstr_to_str(name) };
    let mut tree = lock_tree();
    if let Some(n) = tree.get_mut(node_id) {
        n.attributes.remove(name_str);
        window::request_repaint();
    }
}

// ---------------------------------------------------------------------------
// 7b. setImageRgba — the pixels an `img` element shows
// ---------------------------------------------------------------------------

static IMAGE_GENERATION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

/// The attribute an `img` element with pixels carries: `<width>x<height>`, so
/// a reader of the render plan sees which elements draw a picture and at
/// what size.
pub const IMAGE_SIZE_ATTRIBUTE: &str = "data-gpui-image";

/// Give `node` (an `img` element) the `width` x `height` RGBA8888 pixels at
/// `data` (`len` bytes, `width * height * 4`) to draw, stretched to the
/// element's box. The bytes are copied. A null `data`, an empty extent or a
/// length that does not match clears the picture (the element then draws its
/// placeholder) and answers 0; a picture set answers 1.
#[no_mangle]
pub extern "C" fn gpui_set_image_rgba(
    node: *mut GpuiElement,
    data: *const u8,
    len: usize,
    width: u32,
    height: u32,
) -> i32 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let expected = (width as usize) * (height as usize) * 4;
    let image = if data.is_null() || width == 0 || height == 0 || len != expected {
        None
    } else {
        let src = unsafe { std::slice::from_raw_parts(data, len) };
        let mut bgra = Vec::with_capacity(len);
        for px in src.chunks_exact(4) {
            bgra.extend_from_slice(&[px[2], px[1], px[0], px[3]]);
        }
        Some(crate::tree::NodeImage {
            width,
            height,
            bgra: std::sync::Arc::new(bgra),
            generation: IMAGE_GENERATION.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
        })
    };
    let set = image.is_some();
    let mut tree = lock_tree();
    if let Some(n) = tree.get_mut(node_id) {
        match &image {
            Some(im) => {
                n.attributes.insert(
                    IMAGE_SIZE_ATTRIBUTE.to_string(),
                    format!("{}x{}", im.width, im.height),
                );
            }
            None => {
                n.attributes.remove(IMAGE_SIZE_ATTRIBUTE);
            }
        }
        n.image = image;
        window::request_repaint();
        if set { 1 } else { 0 }
    } else {
        0
    }
}

// ---------------------------------------------------------------------------
// 8. setTextContent
// ---------------------------------------------------------------------------

/// Set the text content of `node`.
#[no_mangle]
pub extern "C" fn gpui_set_text_content(node: *mut GpuiElement, text: *const c_char) {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return;
    }
    let text_str = unsafe { cstr_to_str(text) };
    let mut tree = lock_tree();
    if let Some(n) = tree.get_mut(node_id) {
        n.set_text_content(text_str);
        window::request_repaint();
    }
}

// ---------------------------------------------------------------------------
// 9. setStyle
// ---------------------------------------------------------------------------

/// Set a style property on `node`.
#[no_mangle]
pub extern "C" fn gpui_set_style(
    node: *mut GpuiElement,
    prop: *const c_char,
    value: *const c_char,
) {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return;
    }
    let prop_str = unsafe { cstr_to_str(prop) };
    let value_str = unsafe { cstr_to_str(value) };
    let mut tree = lock_tree();
    if let Some(n) = tree.get_mut(node_id) {
        n.styles.insert(prop_str.to_string(), value_str.to_string());
        window::request_repaint();
    }
}

// ---------------------------------------------------------------------------
// 10. addEventListener
// ---------------------------------------------------------------------------

/// C function pointer type for event callbacks from Nim.
///
/// **PLAT-38 WIDENED THIS TOO.** It was `extern "C" fn()`. Widening only the
/// dispatcher would have left the legacy direct-pointer path payload-free,
/// so half the shim's event surface would still be unable to carry a key and
/// a grep for `extern "C" fn()` would still find one. The parameter is null
/// when the event carries nothing.
pub type EventCallback = extern "C" fn(payload: *const input::GpuiEventPayload);

/// Register a callback for `event` on `node`.
/// The `handler` is a C function pointer that Nim will pass in.
/// Legacy API — uses direct function pointer dispatch (callback_id = 0).
#[no_mangle]
pub extern "C" fn gpui_add_event_listener(
    node: *mut GpuiElement,
    event: *const c_char,
    handler: EventCallback,
) {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return;
    }
    let event_str = unsafe { cstr_to_str(event) };
    let mut tree = lock_tree();
    if let Some(n) = tree.get_mut(node_id) {
        let listener = EventListener {
            callback: handler,
            callback_id: 0,
        };
        n.event_listeners
            .entry(event_str.to_string())
            .or_default()
            .push(listener);
    }
}

/// No-op function pointer used as placeholder for dispatcher-based listeners.
extern "C" fn _noop_callback(_payload: *const input::GpuiEventPayload) {}

/// Register a callback ID for `event` on `node`.
/// The `callback_id` is dispatched via the global event dispatcher registered
/// by `gpui_set_event_dispatcher`.
#[no_mangle]
pub extern "C" fn gpui_add_event_listener_id(
    node: *mut GpuiElement,
    event: *const c_char,
    callback_id: i32,
) {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return;
    }
    let event_str = unsafe { cstr_to_str(event) };
    let mut tree = lock_tree();
    if let Some(n) = tree.get_mut(node_id) {
        let listener = EventListener {
            callback: _noop_callback,
            callback_id,
        };
        n.event_listeners
            .entry(event_str.to_string())
            .or_default()
            .push(listener);
    }
}

/// Register the global event dispatcher function.
/// When set, event listeners with `callback_id > 0` are dispatched through
/// this function instead of calling their C function pointer directly.
#[no_mangle]
pub extern "C" fn gpui_set_event_dispatcher(dispatcher: EventDispatcher) {
    let mut guard = EVENT_DISPATCHER.lock().unwrap_or_else(|p| p.into_inner());
    *guard = Some(dispatcher);
}

// ---------------------------------------------------------------------------
// 11. firstChild
// ---------------------------------------------------------------------------

/// Return the first child of `node`, or null if it has no children.
#[no_mangle]
pub extern "C" fn gpui_first_child(node: *mut GpuiElement) -> *mut GpuiElement {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return std::ptr::null_mut();
    }
    let tree = lock_tree();
    let child_id = tree.first_child(node_id);
    node_id_to_handle(child_id)
}

// ---------------------------------------------------------------------------
// 12. nextSibling
// ---------------------------------------------------------------------------

/// Return the next sibling of `node`, or null.
#[no_mangle]
pub extern "C" fn gpui_next_sibling(node: *mut GpuiElement) -> *mut GpuiElement {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return std::ptr::null_mut();
    }
    let tree = lock_tree();
    let sibling_id = tree.next_sibling(node_id);
    node_id_to_handle(sibling_id)
}

// ---------------------------------------------------------------------------
// 13. parentNode
// ---------------------------------------------------------------------------

/// Return the parent of `node`, or null.
#[no_mangle]
pub extern "C" fn gpui_parent_node(node: *mut GpuiElement) -> *mut GpuiElement {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return std::ptr::null_mut();
    }
    let tree = lock_tree();
    let parent_id = tree.parent_node(node_id);
    node_id_to_handle(parent_id)
}

// ===========================================================================
// Window / event loop management
// ===========================================================================

/// Launch a GPUI window.
///
/// This creates a root element in the shadow tree and starts the GPUI event loop.
/// The `title` parameter sets the window title.
/// The `width` and `height` parameters set the initial window size.
/// The `root_builder` callback is called with the root element handle so the
/// Nim side can build the initial tree before the event loop starts.
///
/// **Note:** Without the `gpui-backend` feature this is a placeholder that creates
/// the root element and calls the builder callback but does NOT start an actual
/// GPUI window. The actual GPUI integration will be completed in M4+.
pub type RootBuilderCallback = extern "C" fn(root: *mut GpuiElement);

#[no_mangle]
#[allow(unused_variables)]
pub extern "C" fn gpui_launch(
    title: *const c_char,
    width: f64,
    height: f64,
    root_builder: RootBuilderCallback,
) {
    let title_str = unsafe { cstr_to_str(title) };

    // Create a root element in the shadow tree
    let root_node = Node::new_element("root");
    let root_id = {
        let mut tree = lock_tree();
        tree.insert(root_node)
    };

    // Store the root ID globally so the GPUI view can find it
    {
        let mut root = ROOT_NODE_ID.lock().unwrap_or_else(|p| p.into_inner());
        *root = root_id;
    }

    let root_handle = node_id_to_handle(root_id);

    // GWIN: the window is registered BEFORE the root builder runs,
    // so the application can find it (`gpui_launch_window_id`) and register
    // its resize and window-state callbacks for the window being launched.
    #[cfg(feature = "gpui-backend")]
    let win_id = {
        let id = window::create_window(title_str, width, height);
        window::LAUNCH_WINDOW_ID.store(id, std::sync::atomic::Ordering::Release);
        id
    };

    // Call back to Nim so it can build the initial tree
    root_builder(root_handle);

    // When the gpui-backend feature is enabled, launch the actual GPUI
    // window with the shadow tree renderer as the root view.
    #[cfg(feature = "gpui-backend")]
    {
        gpui_app::launch_gpui_app(title_str, width, height, win_id);
        window::LAUNCH_WINDOW_ID.store(0, std::sync::atomic::Ordering::Release);
    }

    // Without the feature, the function returns after building the shadow tree.
    // This is the existing behavior used for testing and headless operation.
    #[cfg(not(feature = "gpui-backend"))]
    {
        let _ = title_str;
    }
}

/// Returns 1 if this build of the shim can open a window — that is, if it
/// was compiled with `--features gpui-backend`, so `gpui_launch` enters
/// GPUI's event loop — and 0 otherwise.
///
/// WHY AN APPLICATION NEEDS TO ASK. Without the feature `gpui_launch` builds
/// the shadow tree, calls the root builder and RETURNS, by design (that is
/// the stub the test suites and the render-plan tooling run against). An
/// application that calls it to show a window therefore sees an ordinary
/// return and has no way to tell "the user closed the window" from "there
/// never was one" — so it exits 0 having shown nothing, and says nothing.
/// Asking first lets it refuse by name instead (CodeTracer's GPUI front-end
/// does, with exit 3).
///
/// It answers about the WINDOWED feature only. `gpui-headless` renders
/// off-screen through `gpui_render_to_pixels` and opens no window, so a
/// headless-only build answers 0, which is the truth about `gpui_launch`.
///
/// The symbol exists in EVERY build, for the reason the shutdown exports
/// below give: a symbol that came and went with a Cargo feature could not be
/// imported unconditionally from Nim, and the question would be answered by
/// a load failure instead of by a value.
#[no_mangle]
pub extern "C" fn gpui_has_window_backend() -> u8 {
    u8::from(cfg!(feature = "gpui-backend"))
}

/// RS-M14 Phase 2: set the global `ROOT_NODE_ID` to the given element
/// handle. Callers that build the shadow tree *without* going through
/// `gpui_launch` (e.g. the GPUI streaming adapter in
/// `isonim_render_serve`) must call this before invoking
/// `gpui_render_to_pixels` so the headless `NimRootView` finds the
/// correct tree root to render. Passing a null handle resets the root
/// to `NodeId::NULL`, which causes the renderer to fall back to its
/// "No shadow tree root" placeholder element.
#[no_mangle]
pub extern "C" fn gpui_set_root_element(handle: *mut GpuiElement) {
    let node_id = unsafe { handle_to_node_id(handle) };
    let mut root = ROOT_NODE_ID.lock().unwrap_or_else(|p| p.into_inner());
    *root = node_id;
}

/// Trigger all event listeners for the given event on the given node.
/// This is called by the GPUI event loop (M4+) when an event occurs,
/// or can be called directly for testing.
///
/// **THE BODY MOVED IN PLAT-38, AND WHERE IT MOVED TO IS LOAD-BEARING.** This
/// function and `render_sync::gpui_render::dispatch_shadow_event` used to be
/// two byte-identical copies of one twenty-line routine — one reached from
/// the C ABI, one reached from the real GPUI event handlers. PLAT-38's gate
/// reads the element store after a key that entered *through the compositor*,
/// which is the second copy, while every other case drives the first; two
/// copies of one predicate is `Verification-Harness-Traps.md` §30, and here
/// it would have meant the suite grading a different function from the one
/// the compositor runs. Both now call `input::deliver`.
#[no_mangle]
pub extern "C" fn gpui_dispatch_event(node: *mut GpuiElement, event: *const c_char) {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return;
    }
    let event_str = unsafe { cstr_to_str(event) };
    input::deliver(node_id, event_str, None);
}

/// Free a GpuiElement handle.
/// This deallocates the handle pointer but does NOT remove the node from the tree.
/// Call gpui_remove_child first to detach the node, then gpui_destroy_element
/// to free the handle memory.
#[no_mangle]
pub extern "C" fn gpui_destroy_element(handle: *mut GpuiElement) {
    if !handle.is_null() {
        unsafe {
            drop(Box::from_raw(handle));
        }
    }
}

/// Remove a node and all its descendants from the shadow tree entirely.
/// This is for cleanup — it removes the node from the tree store (not just
/// from its parent's children list). The handle is also freed.
#[no_mangle]
pub extern "C" fn gpui_destroy_tree(handle: *mut GpuiElement) {
    if handle.is_null() {
        return;
    }
    let node_id = unsafe { handle_to_node_id(handle) };

    // Collect all descendant IDs via BFS
    let ids_to_remove = {
        let tree = lock_tree();
        let mut to_visit = vec![node_id];
        let mut to_remove = Vec::new();
        while let Some(id) = to_visit.pop() {
            to_remove.push(id);
            if let Some(n) = tree.get(id) {
                to_visit.extend_from_slice(&n.children);
            }
        }
        to_remove
    };

    {
        let mut tree = lock_tree();
        for id in &ids_to_remove {
            tree.remove(*id);
        }
    }

    // Free the handle
    unsafe {
        drop(Box::from_raw(handle));
    }
}

/// Reset the global tree (useful for testing).
#[no_mangle]
pub extern "C" fn gpui_reset_tree() {
    let mut tree = lock_tree();
    *tree = Tree::new();
    let mut root = ROOT_NODE_ID.lock().unwrap_or_else(|p| p.into_inner());
    *root = NodeId::NULL;
}

/// Stable identity of the shadow-tree node a handle refers to.
///
/// **This is not redundant with the handle pointer, and assuming it was
/// is a real bug this export exists to remove.** `gpui_nth_child`,
/// `gpui_first_child`, `gpui_parent_node` and friends each mint a FRESH
/// `Box` (see `node_id_to_handle`), so two handles to the same node
/// compare unequal as pointers. Anything that needs "is this the same
/// node?" — the IsoNim reconciler's positional fallback, and every test
/// that asserts a subtree survived a hot reload rather than being
/// rebuilt — has to compare this instead.
///
/// Returns 0 for a null handle and for the null node, which are the same
/// answer on purpose: neither is a node.
#[no_mangle]
pub extern "C" fn gpui_node_id(handle: *mut GpuiElement) -> u64 {
    let id = unsafe { handle_to_node_id(handle) };
    if id.is_null() {
        return 0;
    }
    id.0
}

/// Get the number of nodes in the global tree (useful for debugging/testing).
#[no_mangle]
pub extern "C" fn gpui_tree_node_count() -> u64 {
    let tree = lock_tree();
    tree.len() as u64
}

// ---------------------------------------------------------------------------
// Tree inspection functions (for cross-renderer testing)
// ---------------------------------------------------------------------------

/// Get the number of children of a node.
/// Returns 0 if the node is null or not found.
#[no_mangle]
pub extern "C" fn gpui_child_count(node: *mut GpuiElement) -> u64 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let tree = lock_tree();
    tree.get(node_id)
        .map(|n| n.children.len() as u64)
        .unwrap_or(0)
}

/// Get the text content of a node and all its descendants (recursive).
/// For text nodes, returns the text. For element nodes, concatenates
/// all descendant text. The result is written into the provided buffer.
/// Returns the number of bytes needed (excluding null terminator),
/// or 0 if the node is not found.
#[no_mangle]
pub extern "C" fn gpui_get_text_content(node: *mut GpuiElement, buf: *mut u8, buf_len: u64) -> u64 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let tree = lock_tree();
    write_str_out(&tree.collect_text(node_id), buf, buf_len)
}

/// Get an attribute value from a node.
/// Returns the number of bytes in the attribute value (excluding null),
/// or 0 if the attribute is not found. Writes into `buf` if provided.
#[no_mangle]
pub extern "C" fn gpui_get_attribute(
    node: *mut GpuiElement,
    name: *const c_char,
    buf: *mut u8,
    buf_len: u64,
) -> u64 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let name_str = unsafe { cstr_to_str(name) };
    let tree = lock_tree();
    match tree.get(node_id).and_then(|n| n.attributes.get(name_str)) {
        Some(value) => write_str_out(value, buf, buf_len),
        None => 0,
    }
}

/// Whether `node` currently carries attribute `name`.
///
/// `gpui_get_attribute` returns 0 both when the name is absent and when it
/// is present with an empty value, so a caller that needs to tell those
/// apart asks this first. 1 when the attribute is present, 0 when it is
/// not, when `node` is null, or when the node is not in the tree.
#[no_mangle]
pub extern "C" fn gpui_has_attribute(node: *mut GpuiElement, name: *const c_char) -> u8 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let name_str = unsafe { cstr_to_str(name) };
    let tree = lock_tree();
    match tree.get(node_id) {
        Some(n) if n.attributes.contains_key(name_str) => 1,
        _ => 0,
    }
}

/// Get a style property from a node, exactly as `gpui_set_style` stored it.
///
/// Same buffer and return conventions as `gpui_get_attribute`: the number of
/// bytes in the value (excluding the NUL), written into `buf` when one is
/// provided, or 0 when the node is missing or the property was never set.
#[no_mangle]
pub extern "C" fn gpui_get_style(
    node: *mut GpuiElement,
    prop: *const c_char,
    buf: *mut u8,
    buf_len: u64,
) -> u64 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let prop_str = unsafe { cstr_to_str(prop) };
    let tree = lock_tree();
    match tree.get(node_id).and_then(|n| n.styles.get(prop_str)) {
        Some(value) => write_str_out(value, buf, buf_len),
        None => 0,
    }
}

/// The whole subtree under `root`, in ONE call: every node in pre-order
/// (a node, then each of its children's subtrees in child order), each as
///
///   * its node id, a u64, little-endian (`gpui_node_id`'s value);
///   * the index of its parent in this sequence, a u32, little-endian, and
///     `u32::MAX` for `root` itself;
///   * how many attributes it carries, a u32, little-endian;
///   * each attribute as `name\0value\0`, in name order -- the ones the
///     program set: `__`-prefixed keys are the shim's own storage
///     (`__text_content`), left out as render-sync leaves them out.
///
/// Written into `buf` (at most `buf_len` bytes); returns the number of bytes
/// the whole encoding needs, or 0 when `root` is null or not in the tree.
///
/// A caller that classifies every element of a window after each redraw --
/// which kind of control it is, which rows take clicks -- would otherwise
/// walk it with `gpui_child_count` / `gpui_nth_child` and ask
/// `gpui_get_attribute` once per attribute NAME it knows, each a lock of the
/// tree and nearly every answer "absent": about 50 ms a redraw over a
/// thousand elements. Attribute names and values come from C strings, so
/// neither can contain the NUL that ends them. `gpui_element_of_node_id`
/// turns an id from here into a handle, for the few elements the caller
/// then changes.
#[no_mangle]
pub extern "C" fn gpui_snapshot_tree(root: *mut GpuiElement, buf: *mut u8, buf_len: u64) -> u64 {
    let root_id = unsafe { handle_to_node_id(root) };
    if root_id.is_null() {
        return 0;
    }
    let tree = lock_tree();
    if tree.get(root_id).is_none() {
        return 0;
    }
    let mut out = Vec::new();
    // (node, its parent's index) -- children pushed in reverse so they are
    // popped, and so encoded, in child order.
    let mut stack: Vec<(NodeId, u32)> = vec![(root_id, u32::MAX)];
    let mut index: u32 = 0;
    while let Some((id, parent)) = stack.pop() {
        let Some(node) = tree.get(id) else { continue };
        out.extend_from_slice(&id.0.to_le_bytes());
        out.extend_from_slice(&parent.to_le_bytes());
        let mut pairs: Vec<(&String, &String)> = node
            .attributes
            .iter()
            .filter(|(k, _)| !k.starts_with("__"))
            .collect();
        pairs.sort_unstable_by(|a, b| a.0.cmp(b.0));
        out.extend_from_slice(&(pairs.len() as u32).to_le_bytes());
        for (name, value) in pairs {
            out.extend_from_slice(name.as_bytes());
            out.push(0);
            out.extend_from_slice(value.as_bytes());
            out.push(0);
        }
        for child in node.children.iter().rev() {
            stack.push((*child, index));
        }
        index += 1;
    }
    let needed = out.len() as u64;
    if buf.is_null() || buf_len == 0 {
        return needed;
    }
    let to_copy = std::cmp::min(out.len(), buf_len as usize);
    unsafe {
        std::ptr::copy_nonoverlapping(out.as_ptr(), buf, to_copy);
    }
    needed
}

/// A handle for the node `id` names (an id `gpui_snapshot_tree` or
/// `gpui_node_id` answered), or null when no such node is in the tree.
#[no_mangle]
pub extern "C" fn gpui_element_of_node_id(id: u64) -> *mut GpuiElement {
    let tree = lock_tree();
    match tree.get(NodeId(id)) {
        Some(_) => node_id_to_handle(NodeId(id)),
        None => std::ptr::null_mut(),
    }
}

/// Get the Nth child of a node (0-indexed).
/// Returns null if out of bounds or node not found.
#[no_mangle]
pub extern "C" fn gpui_nth_child(node: *mut GpuiElement, index: u64) -> *mut GpuiElement {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return std::ptr::null_mut();
    }
    let tree = lock_tree();
    if let Some(n) = tree.get(node_id) {
        if (index as usize) < n.children.len() {
            return node_id_to_handle(n.children[index as usize]);
        }
    }
    std::ptr::null_mut()
}

/// Get the tag name of a node. Returns 0 for text nodes.
/// Writes into `buf` if provided, returns the number of bytes needed.
#[no_mangle]
pub extern "C" fn gpui_get_tag(node: *mut GpuiElement, buf: *mut u8, buf_len: u64) -> u64 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let tree = lock_tree();
    match tree.get(node_id).and_then(|n| n.tag()) {
        Some(tag) => write_str_out(tag, buf, buf_len),
        None => 0,
    }
}

/// Get the GPUI element kind for a node.
/// Returns: 0 = not found, 1 = Div, 2 = TextContainer, 3 = Img, 4 = Svg, 5 = TextNode.
#[no_mangle]
pub extern "C" fn gpui_get_element_kind(node: *mut GpuiElement) -> u8 {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return 0;
    }
    let tree = lock_tree();
    match tree.get(node_id) {
        Some(n) => match n.gpui_kind {
            tree::GpuiElementKind::Div => 1,
            tree::GpuiElementKind::TextContainer => 2,
            tree::GpuiElementKind::Img => 3,
            tree::GpuiElementKind::Svg => 4,
            tree::GpuiElementKind::TextNode => 5,
        },
        None => 0,
    }
}

// ---------------------------------------------------------------------------
// Window management
// ---------------------------------------------------------------------------

/// Create a new window with the given title and initial size.
/// Returns a window ID (> 0) on success, 0 on failure.
#[no_mangle]
pub extern "C" fn gpui_create_window(title: *const c_char, width: f64, height: f64) -> u32 {
    let title_str = unsafe { cstr_to_str(title) };
    window::create_window(title_str, width, height)
}

/// Show a window (transition from Created to Visible state).
///
/// Without the `gpui-backend` feature this just updates the internal state.
/// With the feature enabled, this starts the GPUI event loop for the window.
///
/// Returns 1 on success, 0 if the window was not in Created state or not found.
#[no_mangle]
pub extern "C" fn gpui_show_window(window_id: u32) -> u8 {
    if window::show_window(window_id) {
        1
    } else {
        0
    }
}

/// Request that a window be closed. If an on_close callback is registered
/// and returns 0, the close is denied.
/// Returns 1 if the window was closed, 0 if denied or not found.
#[no_mangle]
pub extern "C" fn gpui_close_window(window_id: u32) -> u8 {
    if window::close_window(window_id) {
        1
    } else {
        0
    }
}

/// Destroy a window and remove it from the registry.
#[no_mangle]
pub extern "C" fn gpui_destroy_window(window_id: u32) {
    window::destroy_window(window_id);
}

/// Get the current state of a window.
/// Returns: 0 = not found, 1 = Created, 2 = Visible, 3 = CloseRequested, 4 = Closed.
#[no_mangle]
pub extern "C" fn gpui_window_state(window_id: u32) -> u8 {
    match window::window_state(window_id) {
        None => 0,
        Some(window::WindowState::Created) => 1,
        Some(window::WindowState::Visible) => 2,
        Some(window::WindowState::CloseRequested) => 3,
        Some(window::WindowState::Closed) => 4,
    }
}

/// Get the current width of a window. Returns 0.0 if not found.
#[no_mangle]
pub extern "C" fn gpui_window_width(window_id: u32) -> f64 {
    window::window_size(window_id)
        .map(|(w, _)| w)
        .unwrap_or(0.0)
}

/// Get the current height of a window. Returns 0.0 if not found.
#[no_mangle]
pub extern "C" fn gpui_window_height(window_id: u32) -> f64 {
    window::window_size(window_id)
        .map(|(_, h)| h)
        .unwrap_or(0.0)
}

/// Request a repaint of the window. This signals that the shadow tree has
/// changed and the window should re-render on the next frame.
#[no_mangle]
pub extern "C" fn gpui_request_repaint() {
    window::request_repaint();
}

/// Check if a repaint has been requested (and clear the flag).
/// Returns 1 if a repaint was pending, 0 otherwise.
#[no_mangle]
pub extern "C" fn gpui_take_repaint_request() -> u8 {
    if window::take_repaint_request() {
        1
    } else {
        0
    }
}

// ---------------------------------------------------------------------------
// Shutdown (RS-M14b)
// ---------------------------------------------------------------------------
//
// `gpui_launch` under `gpui-backend` blocks in `Application::run`. These
// three are the only way to get it to return; see the "Shutdown" section
// of `window.rs` for why a flag rather than a handle.
//
// All three exist in EVERY build, not just `gpui-backend` ones. Without
// the feature `gpui_launch` never enters an event loop, so `gpui_quit` has
// nothing to stop — but the flags still round-trip, which is what
// `gpui_quit_requested` is for and what the default-build Rust unit tests
// in `window.rs` check. A symbol that appears and disappears with a Cargo
// feature would also put `tools/check_bindings.sh` in the position of
// having to know which feature set it was scanning.

/// Ask a running GPUI event loop to terminate, so `gpui_launch` returns.
///
/// Safe to call from any thread and at any time. The request is latched;
/// the in-loop poller consumes it within one frame interval (~16 ms). If
/// no loop is running the request is dropped when the next `gpui_launch`
/// starts, so it cannot silently terminate a later window.
#[no_mangle]
pub extern "C" fn gpui_quit() {
    window::request_quit();
}

/// Arm an automatic quit `ms` milliseconds after the event loop starts;
/// 0 disarms it. Must be called BEFORE `gpui_launch`, which reads it once
/// and resets it to 0 when the loop returns.
///
/// This is a backstop, not a substitute for `gpui_quit`: it bounds the
/// runtime of a windowed test even when whatever was supposed to request
/// the quit never ran, so "the harness broke" surfaces as a failed
/// assertion rather than as a job that has to be killed.
#[no_mangle]
pub extern "C" fn gpui_quit_after_ms(ms: u32) {
    window::set_auto_quit_ms(ms);
}

/// Returns 1 if a quit has been requested and not yet consumed.
/// Observation only — unlike `gpui_take_repaint_request` this does not
/// clear the flag, because the only consumer that may clear it is the
/// event loop's own poller.
#[no_mangle]
pub extern "C" fn gpui_quit_requested() -> u8 {
    u8::from(window::quit_requested())
}

/// Arm a PERIODIC callback into the host: `callback` runs every
/// `interval_ms` milliseconds on the event loop's own (main) thread, from
/// inside the loop, and a repaint is requested after it — so a host whose
/// state moves without any input (a view of the file system, refreshed on a
/// clock the way a web page's `setTimeout` would) can redraw. `0` or a null
/// callback disarms it. Exists in every build; without `gpui-backend` there
/// is no loop to tick, and the registration only round-trips.
#[no_mangle]
pub extern "C" fn gpui_set_tick(interval_ms: u32, callback: Option<window::TickCallback>) {
    window::set_tick(interval_ms, callback);
}

/// Register a callback for window resize events.
/// The callback receives (width: f64, height: f64).
#[no_mangle]
pub extern "C" fn gpui_on_resize(window_id: u32, callback: ResizeCallback) {
    window::with_window_mut(window_id, |w| {
        w.on_resize = Some(callback);
    });
}

/// Register a callback for window focus events.
/// The callback receives (focused: u8) where 1 = focused, 0 = unfocused.
#[no_mangle]
pub extern "C" fn gpui_on_focus(window_id: u32, callback: FocusCallback) {
    window::with_window_mut(window_id, |w| {
        w.on_focus = Some(callback);
    });
}

/// Register a callback for window close requests.
/// The callback should return 1 to allow close, 0 to prevent it.
#[no_mangle]
pub extern "C" fn gpui_on_close(window_id: u32, callback: CloseCallback) {
    window::with_window_mut(window_id, |w| {
        w.on_close = Some(callback);
    });
}

// ---------------------------------------------------------------------------
// PLAT-19 — window lifecycle callbacks routed by WINDOW ID
// ---------------------------------------------------------------------------
//
// `gpui_on_resize` / `_focus` / `_close` above take a bare function
// pointer that carries no window id, so a consumer with N windows needs
// N distinct function pointers — which on the Nim side meant a fixed
// pool of hand-written `cdecl` trampolines, misrouting at TWO windows
// and aborting (or, under `-d:danger`, segfaulting) at five. See
// `tests/test_window_callback_registry.nim` for the measurements.
//
// The replacement is the shape element events already use: ONE
// process-wide dispatcher per event kind, plus a per-window opt-in, with
// the id delivered as the first argument. The legacy entry points are
// retained and still work; a window that has opted in prefers the
// dispatcher.

/// Register the process-wide resize dispatcher.
#[no_mangle]
pub extern "C" fn gpui_set_window_resize_dispatcher(dispatcher: window::WindowResizeDispatcher) {
    window::set_resize_dispatcher(dispatcher);
}

/// Register the process-wide focus dispatcher.
#[no_mangle]
pub extern "C" fn gpui_set_window_focus_dispatcher(dispatcher: window::WindowFocusDispatcher) {
    window::set_focus_dispatcher(dispatcher);
}

/// Register the process-wide close dispatcher. It returns 1 to allow the
/// close and 0 to prevent it, exactly like `CloseCallback`.
#[no_mangle]
pub extern "C" fn gpui_set_window_close_dispatcher(dispatcher: window::WindowCloseDispatcher) {
    window::set_close_dispatcher(dispatcher);
}

/// Opt `window_id` into dispatcher-based resize delivery.
/// Returns 1 if the window exists, 0 otherwise.
#[no_mangle]
pub extern "C" fn gpui_on_resize_id(window_id: u32) -> u8 {
    u8::from(window::enable_resize_dispatch(window_id))
}

/// Opt `window_id` into dispatcher-based focus delivery.
#[no_mangle]
pub extern "C" fn gpui_on_focus_id(window_id: u32) -> u8 {
    u8::from(window::enable_focus_dispatch(window_id))
}

/// Opt `window_id` into dispatcher-based close delivery.
#[no_mangle]
pub extern "C" fn gpui_on_close_id(window_id: u32) -> u8 {
    u8::from(window::enable_close_dispatch(window_id))
}

/// Simulate a resize event on a window (for testing / event bridging).
#[no_mangle]
pub extern "C" fn gpui_notify_resize(window_id: u32, width: f64, height: f64) {
    window::notify_resize(window_id, width, height);
}

/// Simulate a focus event on a window (for testing / event bridging).
/// `focused`: 1 = gained focus, 0 = lost focus.
#[no_mangle]
pub extern "C" fn gpui_notify_focus(window_id: u32, focused: u8) {
    window::notify_focus(window_id, focused != 0);
}

// ---------------------------------------------------------------------------
// GWIN — window chrome state
// ---------------------------------------------------------------------------
//
// Sampled from the live GPUI window once per frame. Every query takes the
// window id like `gpui_window_width`; an unknown id answers as a window
// nothing has been sampled for (`ChromeState::default`).

fn chrome_of(window_id: u32) -> window::ChromeState {
    window::chrome_state(window_id).unwrap_or_default()
}

/// `0` the compositor draws the frame, `1` the application is expected to.
#[no_mangle]
pub extern "C" fn gpui_window_decorations(window_id: u32) -> u8 {
    chrome_of(window_id).decorations
}

/// Tiled edges: top 1, right 2, bottom 4, left 8.
#[no_mangle]
pub extern "C" fn gpui_window_tiling(window_id: u32) -> u8 {
    chrome_of(window_id).tiling
}

/// Supported controls: minimize 1, maximize 2, fullscreen 4, window menu 8.
#[no_mangle]
pub extern "C" fn gpui_window_controls(window_id: u32) -> u8 {
    chrome_of(window_id).controls
}

#[no_mangle]
pub extern "C" fn gpui_window_is_maximized(window_id: u32) -> u8 {
    u8::from(chrome_of(window_id).maximized)
}

#[no_mangle]
pub extern "C" fn gpui_window_is_active(window_id: u32) -> u8 {
    u8::from(chrome_of(window_id).active)
}

/// The desktop's button layout in GNOME `button-layout` syntax
/// (`"close:minimize,maximize"`), or `""` when the platform reports none.
/// Free with `gpui_free_string`.
#[no_mangle]
pub extern "C" fn gpui_window_button_layout(window_id: u32) -> *mut c_char {
    std::ffi::CString::new(chrome_of(window_id).button_layout)
        .unwrap_or_default()
        .into_raw()
}

/// Register the process-wide window-state dispatcher.
#[no_mangle]
pub extern "C" fn gpui_set_window_state_dispatcher(dispatcher: window::WindowStateDispatcher) {
    window::set_state_dispatcher(dispatcher);
}

/// Opt `window_id` into window-state delivery. Returns 1 if it exists.
#[no_mangle]
pub extern "C" fn gpui_on_window_state_id(window_id: u32) -> u8 {
    u8::from(window::enable_state_dispatch(window_id))
}

/// Register the process-wide window-ACTIVATION dispatcher: called with the
/// window's id when that window goes from inactive to active — the user
/// came back to it from another program. Fired from the same per-frame
/// sample as the window-state dispatcher, after it, on the event loop's
/// thread. See `window::WindowActivatedDispatcher`.
#[no_mangle]
pub extern "C" fn gpui_set_window_activated_dispatcher(
    dispatcher: window::WindowActivatedDispatcher,
) {
    window::set_activated_dispatcher(dispatcher);
}

/// Opt `window_id` into activation delivery. Returns 1 if it exists.
#[no_mangle]
pub extern "C" fn gpui_on_window_activated_id(window_id: u32) -> u8 {
    u8::from(window::enable_activated_dispatch(window_id))
}

/// Record an activation change as if the platform had reported it (for
/// testing / event bridging, like `gpui_notify_window_state`): what GPUI's
/// activation observer tells the shim the moment it happens, frame or no
/// frame. `active` 0 marks the window as having been inactive, so the next
/// active state sample is an activation even when no sample saw it
/// inactive: a window on another workspace draws no frame while the user is
/// away. Dispatches nothing itself. Returns 1 if the window exists.
#[no_mangle]
pub extern "C" fn gpui_notify_window_activation(window_id: u32, active: u8) -> u8 {
    u8::from(window::note_activation(window_id, active != 0))
}

/// Record a chrome state as if the window had reported it (for testing /
/// event bridging, like `gpui_notify_resize`). `button_layout` may be null.
/// An `active` of 1 after 0 is an activation, delivered exactly as a live
/// window's (`gpui_on_window_activated_id`).
#[no_mangle]
pub extern "C" fn gpui_notify_window_state(
    window_id: u32,
    decorations: u8,
    tiling: u8,
    controls: u8,
    maximized: u8,
    active: u8,
    button_layout: *const c_char,
) {
    let layout = unsafe { cstr_to_str(button_layout) }.to_string();
    window::update_chrome_state(
        window_id,
        window::ChromeState {
            decorations,
            tiling,
            controls,
            maximized: maximized != 0,
            active: active != 0,
            button_layout: layout,
        },
    );
}

// ---------------------------------------------------------------------------
// GWIN — identity, minimum size, initial state, title
// ---------------------------------------------------------------------------

/// Register a font file (TrueType/OpenType) for every launch of this process,
/// so `font-family` can name its family. Returns 1 on success, 0 if the file
/// cannot be read (the reason is printed to stderr). Call before `gpui_launch`.
#[no_mangle]
pub extern "C" fn gpui_add_font_file(path: *const c_char) -> u8 {
    match window::add_font_file(unsafe { cstr_to_str(path) }) {
        Ok(()) => 1,
        Err(e) => {
            eprintln!("gpui-nim-shim: gpui_add_font_file: {e}");
            0
        }
    }
}

/// What the text system RESOLVED for the faces this process draws in, as a
/// JSON string, or NULL before a launch has registered fonts.
///
/// Free with `gpui_free_string`. The same JSON is written to the file named
/// by `GPUI_FONT_REPORT_PATH` when that variable is set, which is how a
/// capture lane records it without having to call back into a running window.
#[no_mangle]
pub extern "C" fn gpui_font_report() -> *mut c_char {
    let Some(json) = window::font_report() else {
        return std::ptr::null_mut();
    };
    match std::ffi::CString::new(json) {
        Ok(s) => s.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

/// The registry id of the window `gpui_launch` is opening (valid inside the
/// root builder and while the loop runs), 0 otherwise.
#[no_mangle]
pub extern "C" fn gpui_launch_window_id() -> u32 {
    window::launch_window_id()
}

/// Before `gpui_launch`: the Wayland `app_id` / X11 `WM_CLASS`.
#[no_mangle]
pub extern "C" fn gpui_set_app_id(app_id: *const c_char) {
    window::set_launch_app_id(unsafe { cstr_to_str(app_id) });
}

/// Before `gpui_launch`: the smallest content size. Non-positive clears it.
#[no_mangle]
pub extern "C" fn gpui_set_min_window_size(width: f64, height: f64) {
    window::set_launch_min_size(width, height);
}

/// Before `gpui_launch`: `1` opens the window maximized (the launch size is
/// then the restore size), `0` windowed and centred.
#[no_mangle]
pub extern "C" fn gpui_set_initial_window_state(maximized: u8) {
    window::set_launch_maximized(maximized != 0);
}

/// Change a window's title; applied to the platform window on the next
/// frame. Returns 1 if the window exists.
#[no_mangle]
pub extern "C" fn gpui_set_window_title(window_id: u32, title: *const c_char) -> u8 {
    u8::from(window::set_window_title(window_id, unsafe {
        cstr_to_str(title)
    }))
}

// ---------------------------------------------------------------------------
// GWIN — window operations from outside a title-bar press
// ---------------------------------------------------------------------------
//
// For a menu entry or a key binding. Each latches a request that the next
// frame carries out on the launched window; callable from any thread.

/// Minimize the window (where the platform supports it).
#[no_mangle]
pub extern "C" fn gpui_window_minimize() {
    window::request_window_op(window::WindowOp::Minimize);
}

/// Maximize the window, or restore it if it is maximized.
#[no_mangle]
pub extern "C" fn gpui_window_toggle_maximize() {
    window::request_window_op(window::WindowOp::ToggleMaximize);
}

/// Enter or leave fullscreen.
#[no_mangle]
pub extern "C" fn gpui_window_toggle_fullscreen() {
    window::request_window_op(window::WindowOp::ToggleFullscreen);
}

/// Close the window through its normal close path: the application's close
/// callback decides, as it does for a close the compositor asks for.
#[no_mangle]
pub extern "C" fn gpui_window_request_close() {
    window::request_window_op(window::WindowOp::Close);
}

/// Reset all windows (for testing).
#[no_mangle]
pub extern "C" fn gpui_reset_windows() {
    window::reset_windows();
}

// ---------------------------------------------------------------------------
// Render plan inspection FFI (G1-G)
// ---------------------------------------------------------------------------

/// Build a render plan from the shadow tree rooted at `root` and return it as
/// a JSON string. The caller must free the returned string with `gpui_free_string`.
///
/// Returns null if the handle is null or the node doesn't exist.
///
/// JSON format:
/// ```json
/// {
///   "kind": "Div",
///   "tag": "div",
///   "text": null,
///   "has_click_handler": false,
///   "has_input_handler": false,
///   "event_names": [],
///   "styles": { "w": "100%", ... },
///   "children": [ ... ]
/// }
/// ```
#[no_mangle]
pub extern "C" fn gpui_render_plan_json(root: *mut GpuiElement) -> *mut c_char {
    let node_id = unsafe { handle_to_node_id(root) };
    if node_id.is_null() {
        return std::ptr::null_mut();
    }
    let tree = lock_tree();
    let plan = match render_sync::build_render_plan(&tree, node_id) {
        Some(p) => p,
        None => return std::ptr::null_mut(),
    };
    drop(tree);

    let json = render_plan_to_json(&plan);
    match std::ffi::CString::new(json) {
        Ok(cs) => cs.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

static WINDOW_CURSOR: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// The cursor that wins over every element's own while it is set; `None`
/// when no gesture holds one.
pub(crate) fn window_cursor() -> Option<String> {
    WINDOW_CURSOR
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .clone()
}

/// Set the window-level cursor (a CSS name), or clear it with null or `""`.
/// Set while a gesture is in flight; cleared on its release and on its cancel.
#[no_mangle]
pub extern "C" fn gpui_set_window_cursor(name: *const c_char) {
    let wanted = if name.is_null() {
        None
    } else {
        let text = unsafe { std::ffi::CStr::from_ptr(name) }.to_string_lossy();
        (!text.is_empty()).then(|| text.into_owned())
    };
    let mut slot = WINDOW_CURSOR.lock().unwrap_or_else(|p| p.into_inner());
    if *slot != wanted {
        *slot = wanted;
        drop(slot);
        window::REPAINT_REQUESTED.store(true, std::sync::atomic::Ordering::Release);
    }
}

/// The window-level cursor now set, `""` for none. Free with
/// `gpui_free_string`.
#[no_mangle]
pub extern "C" fn gpui_window_cursor() -> *mut c_char {
    std::ffi::CString::new(window_cursor().unwrap_or_default())
        .map(|c| c.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

/// The style `node` is drawn with, as text (`gpui_app::describe_drawn_style`),
/// for a test that compares it with and without a declaration. The render plan
/// holds what was parsed; this is what GPUI gets. Null for a null or missing
/// node, and in a build without GPUI. Free with `gpui_free_string`.
#[no_mangle]
pub extern "C" fn gpui_drawn_style(node: *mut GpuiElement) -> *mut c_char {
    let node_id = unsafe { handle_to_node_id(node) };
    if node_id.is_null() {
        return std::ptr::null_mut();
    }
    #[cfg(any(feature = "gpui-backend", feature = "gpui-headless"))]
    {
        let styles = match lock_tree().get(node_id) {
            Some(n) => render_sync::GpuiStyles::from_node(n),
            None => return std::ptr::null_mut(),
        };
        if let Ok(text) = std::ffi::CString::new(gpui_app::describe_drawn_style(&styles)) {
            return text.into_raw();
        }
    }
    std::ptr::null_mut()
}

/// Free a string returned by `gpui_render_plan_json` or `gpui_drawn_style`.
#[no_mangle]
pub extern "C" fn gpui_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            drop(std::ffi::CString::from_raw(ptr));
        }
    }
}

/// Return the total element count in the render plan rooted at `root`.
/// Returns 0 if the handle is null or the node doesn't exist.
#[no_mangle]
pub extern "C" fn gpui_render_plan_element_count(root: *mut GpuiElement) -> u32 {
    let node_id = unsafe { handle_to_node_id(root) };
    if node_id.is_null() {
        return 0;
    }
    let tree = lock_tree();
    match render_sync::build_render_plan(&tree, node_id) {
        Some(plan) => render_sync::count_render_nodes(&plan) as u32,
        None => 0,
    }
}

/// Verify that a render plan can be built from the shadow tree rooted at `root`.
/// Returns 1 if valid, 0 if there are issues (null handle, missing node, etc.).
#[no_mangle]
pub extern "C" fn gpui_verify_render_plan(root: *mut GpuiElement) -> u8 {
    let node_id = unsafe { handle_to_node_id(root) };
    if node_id.is_null() {
        return 0;
    }
    let tree = lock_tree();
    match render_sync::build_render_plan(&tree, node_id) {
        Some(_) => 1,
        None => 0,
    }
}

/// Escape a string for inclusion inside a JSON string literal, per RFC 8259
/// §7.
///
/// **THIS REPLACES FOUR HAND-WRITTEN `replace` CHAINS AND THE REASON IS A
/// MEASUREMENT, NOT TIDINESS.** Those chains escaped `\` and `"` and nothing
/// else. RFC 8259 §7 also forbids every unescaped code point below `U+0020`,
/// so the moment a text node carried a newline — which is the normal case for
/// a node holding a line of source, a docstring or a captured stdout line —
/// `gpui_render_plan_json` emitted a document no conforming parser accepts.
///
/// Observed 2026-09-22 from a real `codetracer-gpui --plan-out` artefact: a
/// 59 kB plan whose state pane carried Python's `builtins` docstring failed
/// `json.load` at byte 39045 with *"Invalid control character"*. It had gone
/// unnoticed because the consumer that mattered most, Nim's `std/json`, is
/// LENIENT about control characters inside strings and parsed it happily —
/// two parsers, one document, one verdict each, and the strict one was never
/// asked. `test_render_plan_json_escaping` existed and tested quotes only.
///
/// The short escapes are used where RFC 8259 names one, and `\u00XX` for the
/// rest of the C0 range. `DEL` (`U+007F`) is deliberately NOT escaped: it is
/// legal unescaped JSON, and escaping it would make this function's output
/// differ from `serde_json`'s for no reason.
fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 8);
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

/// Internal helper: serialize a RenderNode to a JSON string.
fn render_plan_to_json(plan: &render_sync::RenderNode) -> String {
    fn node_to_string(plan: &render_sync::RenderNode) -> String {
        let kind = format!("{:?}", plan.kind);
        let tag = &plan.tag;
        let text = match &plan.text {
            Some(t) => format!("\"{}\"", json_escape(t)),
            None => "null".to_string(),
        };

        let mut style_entries = Vec::new();
        let s = &plan.styles;
        macro_rules! push_style {
            ($field:ident, $name:expr) => {
                if let Some(ref v) = s.$field {
                    style_entries.push(format!("\"{}\":\"{}\"", $name, json_escape(v)));
                }
            };
        }
        push_style!(bg, "bg");
        push_style!(w, "w");
        push_style!(h, "h");
        push_style!(min_w, "min_w");
        push_style!(min_h, "min_h");
        push_style!(max_w, "max_w");
        push_style!(max_h, "max_h");
        push_style!(p, "p");
        push_style!(m, "m");
        push_style!(flex_direction, "flex_direction");
        push_style!(gap, "gap");
        push_style!(text_size, "text_size");
        push_style!(text_color, "text_color");
        push_style!(rounded, "rounded");
        push_style!(rounded_tl, "rounded_tl");
        push_style!(rounded_tr, "rounded_tr");
        push_style!(rounded_br, "rounded_br");
        push_style!(rounded_bl, "rounded_bl");
        push_style!(items, "items");
        push_style!(justify, "justify");
        push_style!(border_width, "border_width");
        push_style!(border_color, "border_color");
        push_style!(border_style, "border_style");
        push_style!(shadow, "shadow");
        push_style!(opacity, "opacity");
        push_style!(overflow, "overflow");
        push_style!(font_family, "font_family");
        push_style!(font_weight, "font_weight");
        push_style!(font_style, "font_style");
        push_style!(font_variant_numeric, "font_variant_numeric");
        push_style!(letter_spacing, "letter_spacing");
        push_style!(text_decoration, "text_decoration");
        push_style!(text_align, "text_align");
        push_style!(mask_image, "mask_image");
        push_style!(background_image, "background_image");
        push_style!(line_height, "line_height");
        push_style!(cursor, "cursor");
        if let Some(ref name) = s.cursor {
            if !render_sync::is_known_cursor(name) {
                style_entries.push(format!("\"cursor_unknown\":\"{}\"", json_escape(name)));
            }
        }
        push_style!(display, "display");
        push_style!(position, "position");
        push_style!(white_space, "white_space");
        push_style!(text_overflow, "text_overflow");
        push_style!(flex_shrink, "flex_shrink");
        // 2026-09-29: the styles the window now draws, so the plan says so.
        push_style!(flex_grow, "flex_grow");
        push_style!(flex_basis, "flex_basis");
        push_style!(border_top_width, "border_top_width");
        push_style!(border_right_width, "border_right_width");
        push_style!(border_bottom_width, "border_bottom_width");
        push_style!(border_left_width, "border_left_width");
        push_style!(padding_top, "padding_top");
        push_style!(padding_right, "padding_right");
        push_style!(padding_bottom, "padding_bottom");
        push_style!(padding_left, "padding_left");
        push_style!(margin_top, "margin_top");
        push_style!(margin_right, "margin_right");
        push_style!(margin_bottom, "margin_bottom");
        push_style!(margin_left, "margin_left");
        push_style!(top, "top");
        push_style!(right, "right");
        push_style!(bottom, "bottom");
        push_style!(left, "left");
        let styles_json = format!("{{{}}}", style_entries.join(","));

        let event_names: Vec<String> = plan
            .event_names
            .iter()
            .map(|e| format!("\"{}\"", json_escape(e)))
            .collect();

        // Public attributes, in the plan's own (sorted) order. Each key and
        // value goes through `json_escape`: attribute values carry program
        // text — `data-ct-values` holds inline variable values — and an
        // unescaped newline there would make the whole plan invalid JSON for
        // a strict parser, the defect `json_escape` itself was written for.
        let attributes_json = format!(
            "{{{}}}",
            plan.attributes
                .iter()
                .map(|(k, v)| format!("\"{}\":\"{}\"", json_escape(k), json_escape(v)))
                .collect::<Vec<_>>()
                .join(",")
        );

        let children: Vec<String> = plan.children.iter().map(|c| node_to_string(c)).collect();

        format!(
            "{{\"kind\":\"{}\",\"tag\":\"{}\",\"text\":{},\"has_click_handler\":{},\"has_input_handler\":{},\"event_names\":[{}],\"styles\":{},\"attributes\":{},\"children\":[{}]}}",
            kind,
            json_escape(tag),
            text,
            plan.has_click_handler,
            plan.has_input_handler,
            event_names.join(","),
            styles_json,
            attributes_json,
            children.join(","),
        )
    }
    node_to_string(plan)
}

// ===========================================================================
// Rust-side tests
// ===========================================================================

#[cfg(test)]
mod tests {
    use super::*;
    use serial_test::serial;
    use std::ffi::CString;
    use std::sync::atomic::{AtomicU32, Ordering};

    /// Helper to create a CString and return it.
    fn c(s: &str) -> CString {
        CString::new(s).unwrap()
    }

    // -----------------------------------------------------------------------
    // Element creation
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_create_element_returns_non_null() {
        gpui_reset_tree();
        let tag = c("div");
        let handle = gpui_create_element(tag.as_ptr());
        assert!(!handle.is_null());
        gpui_destroy_element(handle);
    }

    #[test]
    #[serial]
    fn test_create_text_node_returns_non_null() {
        gpui_reset_tree();
        let text = c("hello");
        let handle = gpui_create_text_node(text.as_ptr());
        assert!(!handle.is_null());
        gpui_destroy_element(handle);
    }

    #[test]
    #[serial]
    fn test_tree_node_count() {
        gpui_reset_tree();
        assert_eq!(gpui_tree_node_count(), 0);

        let tag = c("div");
        let n1 = gpui_create_element(tag.as_ptr());
        assert_eq!(gpui_tree_node_count(), 1);

        let n2 = gpui_create_element(tag.as_ptr());
        assert_eq!(gpui_tree_node_count(), 2);

        gpui_destroy_element(n1);
        gpui_destroy_element(n2);
    }

    // -----------------------------------------------------------------------
    // appendChild, insertBefore, removeChild
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_append_and_traverse() {
        gpui_reset_tree();
        let tag_div = c("div");
        let tag_span = c("span");

        let parent = gpui_create_element(tag_div.as_ptr());
        let child1 = gpui_create_element(tag_span.as_ptr());
        let child2 = gpui_create_element(tag_span.as_ptr());

        gpui_append_child(parent, child1);
        gpui_append_child(parent, child2);

        // first_child of parent should be child1
        let fc = gpui_first_child(parent);
        assert!(!fc.is_null());
        assert_eq!(unsafe { (*fc).node_id }, unsafe { (*child1).node_id });
        gpui_destroy_element(fc);

        // next_sibling of child1 should be child2
        let ns = gpui_next_sibling(child1);
        assert!(!ns.is_null());
        assert_eq!(unsafe { (*ns).node_id }, unsafe { (*child2).node_id });
        gpui_destroy_element(ns);

        // parent_node of child1 should be parent
        let pn = gpui_parent_node(child1);
        assert!(!pn.is_null());
        assert_eq!(unsafe { (*pn).node_id }, unsafe { (*parent).node_id });
        gpui_destroy_element(pn);

        gpui_destroy_element(parent);
        gpui_destroy_element(child1);
        gpui_destroy_element(child2);
    }

    #[test]
    #[serial]
    fn test_insert_before() {
        gpui_reset_tree();
        let tag = c("div");

        let parent = gpui_create_element(tag.as_ptr());
        let c1 = gpui_create_element(tag.as_ptr());
        let c2 = gpui_create_element(tag.as_ptr());
        let c3 = gpui_create_element(tag.as_ptr());

        gpui_append_child(parent, c1);
        gpui_append_child(parent, c2);
        gpui_insert_before(parent, c3, c2); // c3 before c2

        // Order should be: c1, c3, c2
        let fc = gpui_first_child(parent);
        assert_eq!(unsafe { (*fc).node_id }, unsafe { (*c1).node_id });

        let ns1 = gpui_next_sibling(c1);
        assert_eq!(unsafe { (*ns1).node_id }, unsafe { (*c3).node_id });

        let ns2 = gpui_next_sibling(c3);
        assert_eq!(unsafe { (*ns2).node_id }, unsafe { (*c2).node_id });

        gpui_destroy_element(fc);
        gpui_destroy_element(ns1);
        gpui_destroy_element(ns2);
        gpui_destroy_element(parent);
        gpui_destroy_element(c1);
        gpui_destroy_element(c2);
        gpui_destroy_element(c3);
    }

    #[test]
    #[serial]
    fn test_insert_before_null_appends() {
        gpui_reset_tree();
        let tag = c("div");

        let parent = gpui_create_element(tag.as_ptr());
        let c1 = gpui_create_element(tag.as_ptr());
        let c2 = gpui_create_element(tag.as_ptr());

        gpui_append_child(parent, c1);
        gpui_insert_before(parent, c2, std::ptr::null_mut());

        assert_eq!(gpui_child_count(parent), 2);
        let nth0 = gpui_nth_child(parent, 0);
        let nth1 = gpui_nth_child(parent, 1);
        assert_eq!(unsafe { (*nth0).node_id }, unsafe { (*c1).node_id });
        assert_eq!(unsafe { (*nth1).node_id }, unsafe { (*c2).node_id });

        gpui_destroy_element(nth0);
        gpui_destroy_element(nth1);
        gpui_destroy_element(parent);
        gpui_destroy_element(c1);
        gpui_destroy_element(c2);
    }

    #[test]
    #[serial]
    fn test_remove_child() {
        gpui_reset_tree();
        let tag = c("div");

        let parent = gpui_create_element(tag.as_ptr());
        let child = gpui_create_element(tag.as_ptr());

        gpui_append_child(parent, child);
        gpui_remove_child(parent, child);

        let fc = gpui_first_child(parent);
        assert!(fc.is_null());

        let pn = gpui_parent_node(child);
        assert!(pn.is_null());

        gpui_destroy_element(parent);
        gpui_destroy_element(child);
    }

    #[test]
    #[serial]
    fn test_reparent_via_append() {
        gpui_reset_tree();
        let tag = c("div");

        let p1 = gpui_create_element(tag.as_ptr());
        let p2 = gpui_create_element(tag.as_ptr());
        let child = gpui_create_element(tag.as_ptr());

        gpui_append_child(p1, child);
        assert_eq!(gpui_child_count(p1), 1);

        // Reparent to p2 (should auto-detach from p1)
        gpui_append_child(p2, child);
        assert_eq!(gpui_child_count(p1), 0);
        assert_eq!(gpui_child_count(p2), 1);

        let pn = gpui_parent_node(child);
        assert_eq!(unsafe { (*pn).node_id }, unsafe { (*p2).node_id });

        gpui_destroy_element(pn);
        gpui_destroy_element(p1);
        gpui_destroy_element(p2);
        gpui_destroy_element(child);
    }

    // -----------------------------------------------------------------------
    // Attributes
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_set_and_remove_attribute() {
        gpui_reset_tree();
        let tag = c("div");
        let name = c("width");
        let value = c("100%");

        let node = gpui_create_element(tag.as_ptr());
        gpui_set_attribute(node, name.as_ptr(), value.as_ptr());

        // Read it back
        let mut buf = vec![0u8; 64];
        let len = gpui_get_attribute(node, name.as_ptr(), buf.as_mut_ptr(), 64);
        assert_eq!(len, 4); // "100%"
        let result = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
        assert_eq!(result.to_str().unwrap(), "100%");

        gpui_remove_attribute(node, name.as_ptr());

        let len = gpui_get_attribute(node, name.as_ptr(), buf.as_mut_ptr(), 64);
        assert_eq!(len, 0);

        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_has_attribute_distinguishes_empty_from_absent() {
        gpui_reset_tree();
        let tag = c("button");
        let name = c("disabled");
        let empty = c("");
        let node = gpui_create_element(tag.as_ptr());

        assert_eq!(gpui_has_attribute(node, name.as_ptr()), 0);
        assert_eq!(
            gpui_get_attribute(node, name.as_ptr(), std::ptr::null_mut(), 0),
            0
        );

        gpui_set_attribute(node, name.as_ptr(), empty.as_ptr());
        // Present with "": get_attribute still answers 0, has_attribute answers 1.
        assert_eq!(gpui_has_attribute(node, name.as_ptr()), 1);
        assert_eq!(
            gpui_get_attribute(node, name.as_ptr(), std::ptr::null_mut(), 0),
            0
        );

        gpui_remove_attribute(node, name.as_ptr());
        assert_eq!(gpui_has_attribute(node, name.as_ptr()), 0);

        gpui_destroy_element(node);
    }

    /// Decode `gpui_snapshot_tree`'s bytes as (id, parent, attributes).
    fn decode_snapshot(bytes: &[u8]) -> Vec<(u64, u32, Vec<(String, String)>)> {
        let mut out = Vec::new();
        let mut i = 0;
        let zstr = |i: &mut usize| {
            let end = bytes[*i..].iter().position(|b| *b == 0).unwrap() + *i;
            let s = String::from_utf8(bytes[*i..end].to_vec()).unwrap();
            *i = end + 1;
            s
        };
        while i < bytes.len() {
            let id = u64::from_le_bytes(bytes[i..i + 8].try_into().unwrap());
            let parent = u32::from_le_bytes(bytes[i + 8..i + 12].try_into().unwrap());
            let count = u32::from_le_bytes(bytes[i + 12..i + 16].try_into().unwrap());
            i += 16;
            let mut attrs = Vec::new();
            for _ in 0..count {
                let name = zstr(&mut i);
                let value = zstr(&mut i);
                attrs.push((name, value));
            }
            out.push((id, parent, attrs));
        }
        out
    }

    #[test]
    #[serial]
    fn test_snapshot_tree_preorder_with_attributes() {
        gpui_reset_tree();
        let (div, span) = (c("div"), c("span"));
        let root = gpui_create_element(div.as_ptr());
        let a = gpui_create_element(span.as_ptr());
        let a1 = gpui_create_element(span.as_ptr());
        let b = gpui_create_element(span.as_ptr());
        let text = c("hi");
        let t = gpui_create_text_node(text.as_ptr());
        gpui_append_child(root, a);
        gpui_append_child(a, a1);
        gpui_append_child(root, b);
        gpui_append_child(b, t);
        let (zn, one, an, two, en, blank) =
            (c("z-name"), c("1"), c("a-name"), c("two"), c("empty"), c(""));
        gpui_set_attribute(a, zn.as_ptr(), one.as_ptr());
        gpui_set_attribute(a, an.as_ptr(), two.as_ptr());
        gpui_set_attribute(b, en.as_ptr(), blank.as_ptr());
        // The shim's own storage (`__text_content`) is not an attribute here.
        let words = c("words");
        gpui_set_text_content(a1, words.as_ptr());

        let needed = gpui_snapshot_tree(root, std::ptr::null_mut(), 0);
        let mut buf = vec![0xffu8; needed as usize];
        assert_eq!(gpui_snapshot_tree(root, buf.as_mut_ptr(), needed), needed);
        let nodes = decode_snapshot(&buf);
        let ids: Vec<u64> = nodes.iter().map(|n| n.0).collect();
        // Pre-order, children in child order: root, a, a1, b, the text node.
        assert_eq!(ids, vec![gpui_node_id(root), gpui_node_id(a), gpui_node_id(a1),
                             gpui_node_id(b), gpui_node_id(t)]);
        let parents: Vec<u32> = nodes.iter().map(|n| n.1).collect();
        assert_eq!(parents, vec![u32::MAX, 0, 1, 0, 3]);
        // Attributes in name order, an empty value kept; none on the rest.
        assert_eq!(nodes[1].2, vec![("a-name".to_string(), "two".to_string()),
                                    ("z-name".to_string(), "1".to_string())]);
        assert_eq!(nodes[3].2, vec![("empty".to_string(), String::new())]);
        assert!(nodes[0].2.is_empty() && nodes[2].2.is_empty() && nodes[4].2.is_empty());

        // A short buffer is filled as far as it goes, and still told the size.
        let mut short = vec![0xffu8; 4];
        assert_eq!(gpui_snapshot_tree(root, short.as_mut_ptr(), 4), needed);
        assert_eq!(&short[..], &buf[..4]);

        // A subtree is snapshotted from its own root.
        let sub_needed = gpui_snapshot_tree(a, std::ptr::null_mut(), 0);
        let mut sub = vec![0u8; sub_needed as usize];
        gpui_snapshot_tree(a, sub.as_mut_ptr(), sub_needed);
        let sub_nodes = decode_snapshot(&sub);
        assert_eq!(sub_nodes.len(), 2);
        assert_eq!(sub_nodes[0].1, u32::MAX);
        assert_eq!(sub_nodes[1].1, 0);

        // An id becomes a handle to the same node; an unknown id, null.
        let h = gpui_element_of_node_id(gpui_node_id(b));
        assert!(!h.is_null());
        assert_eq!(gpui_node_id(h), gpui_node_id(b));
        assert!(gpui_element_of_node_id(u64::MAX).is_null());
        assert_eq!(gpui_snapshot_tree(std::ptr::null_mut(), std::ptr::null_mut(), 0), 0);

        gpui_destroy_tree(root);
    }

    #[test]
    #[serial]
    fn test_attribute_overwrite() {
        gpui_reset_tree();
        let tag = c("div");
        let name = c("class");
        let val1 = c("old");
        let val2 = c("new");

        let node = gpui_create_element(tag.as_ptr());
        gpui_set_attribute(node, name.as_ptr(), val1.as_ptr());
        gpui_set_attribute(node, name.as_ptr(), val2.as_ptr());

        let mut buf = vec![0u8; 64];
        let len = gpui_get_attribute(node, name.as_ptr(), buf.as_mut_ptr(), 64);
        assert_eq!(len, 3);
        let result = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
        assert_eq!(result.to_str().unwrap(), "new");

        gpui_destroy_element(node);
    }

    // -----------------------------------------------------------------------
    // Text content
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_set_text_content() {
        gpui_reset_tree();
        let text1 = c("hello");
        let text2 = c("world");

        let node = gpui_create_text_node(text1.as_ptr());
        gpui_set_text_content(node, text2.as_ptr());

        let mut buf = vec![0u8; 64];
        let len = gpui_get_text_content(node, buf.as_mut_ptr(), 64);
        assert_eq!(len, 5);
        let result = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
        assert_eq!(result.to_str().unwrap(), "world");

        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_get_text_content_recursive() {
        gpui_reset_tree();
        let tag = c("div");
        let parent = gpui_create_element(tag.as_ptr());
        let t1 = c("hello ");
        let t2 = c("world");
        let child1 = gpui_create_text_node(t1.as_ptr());
        let child2 = gpui_create_text_node(t2.as_ptr());
        gpui_append_child(parent, child1);
        gpui_append_child(parent, child2);

        let mut buf = vec![0u8; 64];
        let len = gpui_get_text_content(parent, buf.as_mut_ptr(), 64);
        assert_eq!(len, 11);
        let result = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
        assert_eq!(result.to_str().unwrap(), "hello world");

        gpui_destroy_element(parent);
        gpui_destroy_element(child1);
        gpui_destroy_element(child2);
    }

    #[test]
    #[serial]
    fn test_get_text_content_query_size() {
        gpui_reset_tree();
        let text = c("hello world");
        let node = gpui_create_text_node(text.as_ptr());

        // Query size without buffer
        let needed = gpui_get_text_content(node, std::ptr::null_mut(), 0);
        assert_eq!(needed, 11);

        gpui_destroy_element(node);
    }

    // -----------------------------------------------------------------------
    // Styles
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_set_style() {
        gpui_reset_tree();
        let tag = c("div");
        let prop = c("background");
        let value = c("rgb(255, 0, 0)");

        let node = gpui_create_element(tag.as_ptr());
        gpui_set_style(node, prop.as_ptr(), value.as_ptr());

        {
            let tree = lock_tree();
            let nid = NodeId(unsafe { (*node).node_id });
            let n = tree.get(nid).unwrap();
            assert_eq!(
                n.styles.get("background").map(|s| s.as_str()),
                Some("rgb(255, 0, 0)")
            );
        }

        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_style_overwrite() {
        gpui_reset_tree();
        let tag = c("div");
        let prop = c("width");
        let val1 = c("100px");
        let val2 = c("200px");

        let node = gpui_create_element(tag.as_ptr());
        gpui_set_style(node, prop.as_ptr(), val1.as_ptr());
        gpui_set_style(node, prop.as_ptr(), val2.as_ptr());

        {
            let tree = lock_tree();
            let nid = NodeId(unsafe { (*node).node_id });
            let n = tree.get(nid).unwrap();
            assert_eq!(n.styles.get("width").map(|s| s.as_str()), Some("200px"));
        }

        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_get_style_reads_the_stored_value() {
        gpui_reset_tree();
        let tag = c("div");
        let prop = c("color");
        let val1 = c("#112233");
        let val2 = c("rgb(1, 2, 3)");
        let missing = c("background");

        let node = gpui_create_element(tag.as_ptr());
        gpui_set_style(node, prop.as_ptr(), val1.as_ptr());

        let mut buf = vec![0u8; 64];
        let len = gpui_get_style(node, prop.as_ptr(), buf.as_mut_ptr(), 64);
        assert_eq!(len, 7);
        let result = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
        assert_eq!(result.to_str().unwrap(), "#112233");

        gpui_set_style(node, prop.as_ptr(), val2.as_ptr());
        let len = gpui_get_style(node, prop.as_ptr(), buf.as_mut_ptr(), 64);
        assert_eq!(len, 12);
        let result = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
        assert_eq!(result.to_str().unwrap(), "rgb(1, 2, 3)");

        // A name that was never set is the same answer as a missing attribute.
        assert_eq!(gpui_get_style(node, missing.as_ptr(), buf.as_mut_ptr(), 64), 0);
        assert_eq!(
            gpui_get_style(std::ptr::null_mut(), prop.as_ptr(), std::ptr::null_mut(), 0),
            0
        );

        gpui_destroy_element(node);
    }

    // -----------------------------------------------------------------------
    // Events
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_add_event_listener_and_dispatch() {
        gpui_reset_tree();
        let tag = c("div");
        let event = c("click");

        static CALL_COUNT: AtomicU32 = AtomicU32::new(0);

        extern "C" fn test_handler(_p: *const crate::input::GpuiEventPayload) {
            CALL_COUNT.fetch_add(1, Ordering::SeqCst);
        }

        CALL_COUNT.store(0, Ordering::SeqCst);

        let node = gpui_create_element(tag.as_ptr());
        gpui_add_event_listener(node, event.as_ptr(), test_handler);

        assert_eq!(CALL_COUNT.load(Ordering::SeqCst), 0);

        gpui_dispatch_event(node, event.as_ptr());
        assert_eq!(CALL_COUNT.load(Ordering::SeqCst), 1);

        gpui_dispatch_event(node, event.as_ptr());
        assert_eq!(CALL_COUNT.load(Ordering::SeqCst), 2);

        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_dispatch_nonexistent_event() {
        gpui_reset_tree();
        let tag = c("div");
        let click = c("click");
        let hover = c("hover");

        static CALL_COUNT: AtomicU32 = AtomicU32::new(0);

        extern "C" fn handler(_p: *const crate::input::GpuiEventPayload) {
            CALL_COUNT.fetch_add(1, Ordering::SeqCst);
        }

        CALL_COUNT.store(0, Ordering::SeqCst);

        let node = gpui_create_element(tag.as_ptr());
        gpui_add_event_listener(node, click.as_ptr(), handler);

        // Dispatch a different event
        gpui_dispatch_event(node, hover.as_ptr());
        assert_eq!(CALL_COUNT.load(Ordering::SeqCst), 0);

        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_multiple_event_listeners() {
        gpui_reset_tree();
        let tag = c("div");
        let event = c("click");

        static COUNT_A: AtomicU32 = AtomicU32::new(0);
        static COUNT_B: AtomicU32 = AtomicU32::new(0);

        extern "C" fn handler_a(_p: *const crate::input::GpuiEventPayload) {
            COUNT_A.fetch_add(1, Ordering::SeqCst);
        }
        extern "C" fn handler_b(_p: *const crate::input::GpuiEventPayload) {
            COUNT_B.fetch_add(1, Ordering::SeqCst);
        }

        COUNT_A.store(0, Ordering::SeqCst);
        COUNT_B.store(0, Ordering::SeqCst);

        let node = gpui_create_element(tag.as_ptr());
        gpui_add_event_listener(node, event.as_ptr(), handler_a);
        gpui_add_event_listener(node, event.as_ptr(), handler_b);

        gpui_dispatch_event(node, event.as_ptr());
        assert_eq!(COUNT_A.load(Ordering::SeqCst), 1);
        assert_eq!(COUNT_B.load(Ordering::SeqCst), 1);

        gpui_destroy_element(node);
    }

    // -----------------------------------------------------------------------
    // Tree inspection
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_child_count() {
        gpui_reset_tree();
        let tag = c("div");
        let parent = gpui_create_element(tag.as_ptr());
        assert_eq!(gpui_child_count(parent), 0);

        let c1 = gpui_create_element(tag.as_ptr());
        let c2 = gpui_create_element(tag.as_ptr());
        gpui_append_child(parent, c1);
        assert_eq!(gpui_child_count(parent), 1);
        gpui_append_child(parent, c2);
        assert_eq!(gpui_child_count(parent), 2);

        gpui_remove_child(parent, c1);
        assert_eq!(gpui_child_count(parent), 1);

        gpui_destroy_element(parent);
        gpui_destroy_element(c1);
        gpui_destroy_element(c2);
    }

    #[test]
    #[serial]
    fn test_nth_child() {
        gpui_reset_tree();
        let tag = c("div");
        let parent = gpui_create_element(tag.as_ptr());
        let c1 = gpui_create_element(tag.as_ptr());
        let c2 = gpui_create_element(tag.as_ptr());
        gpui_append_child(parent, c1);
        gpui_append_child(parent, c2);

        let nth0 = gpui_nth_child(parent, 0);
        assert!(!nth0.is_null());
        assert_eq!(unsafe { (*nth0).node_id }, unsafe { (*c1).node_id });

        let nth1 = gpui_nth_child(parent, 1);
        assert!(!nth1.is_null());
        assert_eq!(unsafe { (*nth1).node_id }, unsafe { (*c2).node_id });

        let nth2 = gpui_nth_child(parent, 2);
        assert!(nth2.is_null());

        gpui_destroy_element(nth0);
        gpui_destroy_element(nth1);
        gpui_destroy_element(parent);
        gpui_destroy_element(c1);
        gpui_destroy_element(c2);
    }

    #[test]
    #[serial]
    fn test_get_tag() {
        gpui_reset_tree();
        let tag = c("button");
        let node = gpui_create_element(tag.as_ptr());

        let mut buf = vec![0u8; 64];
        let len = gpui_get_tag(node, buf.as_mut_ptr(), 64);
        assert_eq!(len, 6); // "button"
        let result = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
        assert_eq!(result.to_str().unwrap(), "button");

        gpui_destroy_element(node);
    }

    /// Every string-returning export shares `write_str_out`, so they agree on
    /// the three cases a caller meets: the sizing call (null buffer) answers
    /// the length and writes nothing, a buffer one byte short of the
    /// terminator gets the string cut and NUL-terminated and still learns the
    /// full length, and a buffer that fits gets the whole string. Asserted on
    /// the exports, not on the helper alone, so an export that goes back to a
    /// copy of its own with a different rule is caught here.
    #[test]
    #[serial]
    fn test_string_out_exports_share_one_protocol() {
        gpui_reset_tree();
        let tag = c("button");
        let name = c("title");
        let value = c("button");
        let node = gpui_create_element(tag.as_ptr());
        gpui_set_attribute(node, name.as_ptr(), value.as_ptr());
        let text = c("button");
        let text_node = gpui_create_text_node(text.as_ptr());
        gpui_append_child(node, text_node);
        let clip = c("button");
        crate::clipboard::gpui_write_clipboard(clip.as_ptr());
        let style_prop = c("color");
        let style_val = c("button");
        gpui_set_style(node, style_prop.as_ptr(), style_val.as_ptr());

        let exports: Vec<(&str, Box<dyn Fn(*mut u8, u64) -> u64>)> = vec![
            ("gpui_get_tag", Box::new(move |b, n| gpui_get_tag(node, b, n))),
            ("gpui_get_attribute", Box::new({
                let name = c("title");
                move |b, n| gpui_get_attribute(node, name.as_ptr(), b, n)
            })),
            ("gpui_get_style", Box::new({
                let prop = c("color");
                move |b, n| gpui_get_style(node, prop.as_ptr(), b, n)
            })),
            ("gpui_get_text_content", Box::new(move |b, n| gpui_get_text_content(node, b, n))),
            ("gpui_clipboard_text", Box::new(|b, n| crate::clipboard::gpui_clipboard_text(b, n))),
        ];
        for (what, call) in &exports {
            assert_eq!(call(std::ptr::null_mut(), 0), 6, "{what}: the sizing call");
            let mut short = vec![0xAAu8; 6];
            assert_eq!(call(short.as_mut_ptr(), 6), 6, "{what}: a short buffer learns the length");
            assert_eq!(&short[..], b"butto\0", "{what}: cut and NUL-terminated");
            let mut fits = vec![0xAAu8; 7];
            assert_eq!(call(fits.as_mut_ptr(), 7), 6, "{what}: a buffer that fits");
            assert_eq!(&fits[..], b"button\0", "{what}: the whole string");
        }
        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_get_tag_text_node_returns_zero() {
        gpui_reset_tree();
        let text = c("hello");
        let node = gpui_create_text_node(text.as_ptr());

        let len = gpui_get_tag(node, std::ptr::null_mut(), 0);
        assert_eq!(len, 0);

        gpui_destroy_element(node);
    }

    #[test]
    #[serial]
    fn test_get_element_kind() {
        gpui_reset_tree();

        let div = gpui_create_element(c("div").as_ptr());
        assert_eq!(gpui_get_element_kind(div), 1); // Div

        let span = gpui_create_element(c("span").as_ptr());
        assert_eq!(gpui_get_element_kind(span), 2); // TextContainer

        let img = gpui_create_element(c("img").as_ptr());
        assert_eq!(gpui_get_element_kind(img), 3); // Img

        let svg = gpui_create_element(c("svg").as_ptr());
        assert_eq!(gpui_get_element_kind(svg), 4); // Svg

        let text = gpui_create_text_node(c("hello").as_ptr());
        assert_eq!(gpui_get_element_kind(text), 5); // TextNode

        assert_eq!(gpui_get_element_kind(std::ptr::null_mut()), 0); // Not found

        gpui_destroy_element(div);
        gpui_destroy_element(span);
        gpui_destroy_element(img);
        gpui_destroy_element(svg);
        gpui_destroy_element(text);
    }

    // -----------------------------------------------------------------------
    // Null safety
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_null_safety() {
        let tag = c("div");
        let name = c("width");
        let value = c("100");

        gpui_append_child(std::ptr::null_mut(), std::ptr::null_mut());
        gpui_insert_before(
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        );
        gpui_remove_child(std::ptr::null_mut(), std::ptr::null_mut());
        gpui_set_attribute(std::ptr::null_mut(), name.as_ptr(), value.as_ptr());
        gpui_remove_attribute(std::ptr::null_mut(), name.as_ptr());
        gpui_set_text_content(std::ptr::null_mut(), tag.as_ptr());
        gpui_set_style(std::ptr::null_mut(), name.as_ptr(), value.as_ptr());

        extern "C" fn noop(_p: *const crate::input::GpuiEventPayload) {}
        gpui_add_event_listener(std::ptr::null_mut(), name.as_ptr(), noop);

        let fc = gpui_first_child(std::ptr::null_mut());
        assert!(fc.is_null());
        let ns = gpui_next_sibling(std::ptr::null_mut());
        assert!(ns.is_null());
        let pn = gpui_parent_node(std::ptr::null_mut());
        assert!(pn.is_null());

        assert_eq!(gpui_child_count(std::ptr::null_mut()), 0);
        assert_eq!(
            gpui_get_text_content(std::ptr::null_mut(), std::ptr::null_mut(), 0),
            0
        );
        assert_eq!(
            gpui_get_attribute(std::ptr::null_mut(), name.as_ptr(), std::ptr::null_mut(), 0),
            0
        );
        assert_eq!(gpui_has_attribute(std::ptr::null_mut(), name.as_ptr()), 0);
        assert_eq!(
            gpui_get_style(std::ptr::null_mut(), name.as_ptr(), std::ptr::null_mut(), 0),
            0
        );
        assert_eq!(
            gpui_get_tag(std::ptr::null_mut(), std::ptr::null_mut(), 0),
            0
        );
        assert_eq!(gpui_get_element_kind(std::ptr::null_mut()), 0);
        let nth = gpui_nth_child(std::ptr::null_mut(), 0);
        assert!(nth.is_null());

        gpui_destroy_element(std::ptr::null_mut());
        gpui_destroy_tree(std::ptr::null_mut());

        gpui_dispatch_event(std::ptr::null_mut(), name.as_ptr());
    }

    // -----------------------------------------------------------------------
    // Destroy tree
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_destroy_tree() {
        gpui_reset_tree();
        let tag = c("div");

        let root = gpui_create_element(tag.as_ptr());
        let c1 = gpui_create_element(tag.as_ptr());
        let c2 = gpui_create_element(tag.as_ptr());
        let gc = gpui_create_element(tag.as_ptr());

        gpui_append_child(root, c1);
        gpui_append_child(root, c2);
        gpui_append_child(c1, gc);

        assert_eq!(gpui_tree_node_count(), 4);

        // destroy_tree on root should remove all 4 nodes
        gpui_destroy_tree(root);
        assert_eq!(gpui_tree_node_count(), 0);

        // The handles c1, c2, gc are now dangling but we should NOT double-free root
        // (it was already freed by destroy_tree). We can still free the others
        // since destroy_element only frees the Box, not the tree node.
        gpui_destroy_element(c1);
        gpui_destroy_element(c2);
        gpui_destroy_element(gc);
    }

    // -----------------------------------------------------------------------
    // Window management
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_create_window() {
        gpui_reset_windows();
        let title = c("My Window");
        let id = gpui_create_window(title.as_ptr(), 800.0, 600.0);
        assert!(id > 0);
        assert_eq!(gpui_window_state(id), 1); // Created
        assert_eq!(gpui_window_width(id), 800.0);
        assert_eq!(gpui_window_height(id), 600.0);
        gpui_destroy_window(id);
    }

    #[test]
    #[serial]
    fn test_show_and_close_window() {
        gpui_reset_windows();
        let title = c("Test Window");
        let id = gpui_create_window(title.as_ptr(), 640.0, 480.0);
        assert_eq!(gpui_show_window(id), 1);
        assert_eq!(gpui_window_state(id), 2); // Visible
                                              // Cannot show again
        assert_eq!(gpui_show_window(id), 0);
        // Close
        assert_eq!(gpui_close_window(id), 1);
        assert_eq!(gpui_window_state(id), 4); // Closed
        gpui_destroy_window(id);
    }

    #[test]
    #[serial]
    fn test_window_lifecycle_callbacks() {
        gpui_reset_windows();
        let title = c("Callback Test");
        let id = gpui_create_window(title.as_ptr(), 800.0, 600.0);

        static RESIZE_CALLED: AtomicU32 = AtomicU32::new(0);
        static FOCUS_CALLED: AtomicU32 = AtomicU32::new(0);

        extern "C" fn on_resize(_w: f64, _h: f64) {
            RESIZE_CALLED.fetch_add(1, Ordering::SeqCst);
        }
        extern "C" fn on_focus(_f: u8) {
            FOCUS_CALLED.fetch_add(1, Ordering::SeqCst);
        }
        extern "C" fn deny_close() -> u8 {
            0
        }

        RESIZE_CALLED.store(0, Ordering::SeqCst);
        FOCUS_CALLED.store(0, Ordering::SeqCst);

        gpui_on_resize(id, on_resize);
        gpui_on_focus(id, on_focus);
        gpui_on_close(id, deny_close);

        gpui_show_window(id);

        // Trigger events
        gpui_notify_resize(id, 1024.0, 768.0);
        assert_eq!(RESIZE_CALLED.load(Ordering::SeqCst), 1);
        assert_eq!(gpui_window_width(id), 1024.0);
        assert_eq!(gpui_window_height(id), 768.0);

        gpui_notify_focus(id, 1);
        assert_eq!(FOCUS_CALLED.load(Ordering::SeqCst), 1);

        // Close should be denied
        assert_eq!(gpui_close_window(id), 0);
        assert_eq!(gpui_window_state(id), 2); // Still Visible

        gpui_destroy_window(id);
    }

    #[test]
    #[serial]
    fn test_repaint_on_tree_mutation() {
        gpui_reset_tree();
        gpui_reset_windows();
        // Clear any pending repaint
        gpui_take_repaint_request();

        let tag = c("div");
        let parent = gpui_create_element(tag.as_ptr());
        let child = gpui_create_element(tag.as_ptr());
        gpui_take_repaint_request(); // clear

        gpui_append_child(parent, child);
        assert_eq!(gpui_take_repaint_request(), 1);

        let name = c("width");
        let value = c("100");
        gpui_set_attribute(parent, name.as_ptr(), value.as_ptr());
        assert_eq!(gpui_take_repaint_request(), 1);

        let prop = c("background");
        let val = c("red");
        gpui_set_style(parent, prop.as_ptr(), val.as_ptr());
        assert_eq!(gpui_take_repaint_request(), 1);

        let text = c("hello");
        gpui_set_text_content(parent, text.as_ptr());
        assert_eq!(gpui_take_repaint_request(), 1);

        gpui_remove_child(parent, child);
        assert_eq!(gpui_take_repaint_request(), 1);

        // No more pending
        assert_eq!(gpui_take_repaint_request(), 0);

        gpui_destroy_element(parent);
        gpui_destroy_element(child);
    }

    #[test]
    #[serial]
    fn test_window_not_found() {
        gpui_reset_windows();
        assert_eq!(gpui_window_state(999), 0);
        assert_eq!(gpui_window_width(999), 0.0);
        assert_eq!(gpui_window_height(999), 0.0);
        assert_eq!(gpui_show_window(999), 0);
        assert_eq!(gpui_close_window(999), 0);
        // These should not crash
        gpui_destroy_window(999);
        gpui_on_resize(999, {
            extern "C" fn noop(_: f64, _: f64) {}
            noop
        });
        gpui_on_focus(999, {
            extern "C" fn noop(_: u8) {}
            noop
        });
        gpui_on_close(999, {
            extern "C" fn noop() -> u8 {
                1
            }
            noop
        });
        gpui_notify_resize(999, 100.0, 100.0);
        gpui_notify_focus(999, 1);
    }

    #[test]
    #[serial]
    fn test_window_activation_through_the_c_abi() {
        // The exported path end to end: the dispatcher and the opt-in as a
        // host registers them, the bridging entry point standing in for the
        // per-frame sample, and the activation read back through the query.
        static CALLS: AtomicU32 = AtomicU32::new(0);
        static LAST: AtomicU32 = AtomicU32::new(0);
        extern "C" fn on_activated(id: u32) {
            CALLS.fetch_add(1, Ordering::SeqCst);
            LAST.store(id, Ordering::SeqCst);
        }
        gpui_reset_windows();
        CALLS.store(0, Ordering::SeqCst);
        gpui_set_window_activated_dispatcher(on_activated);
        let title = c("activated");
        let id = gpui_create_window(title.as_ptr(), 100.0, 100.0);
        assert_eq!(gpui_on_window_activated_id(id), 1);
        assert_eq!(gpui_on_window_activated_id(999), 0);
        let layout = c(":close");
        // Inactive -> active: delivered, once.
        gpui_notify_window_state(id, 0, 0, 15, 0, 0, layout.as_ptr());
        assert_eq!(CALLS.load(Ordering::SeqCst), 0);
        gpui_notify_window_state(id, 0, 0, 15, 0, 1, layout.as_ptr());
        assert_eq!(CALLS.load(Ordering::SeqCst), 1);
        assert_eq!(LAST.load(Ordering::SeqCst), id);
        assert_eq!(gpui_window_is_active(id), 1);
        // Active -> active (a maximize) and active -> inactive: not edges.
        gpui_notify_window_state(id, 0, 0, 15, 1, 1, layout.as_ptr());
        gpui_notify_window_state(id, 0, 0, 15, 1, 0, std::ptr::null());
        assert_eq!(CALLS.load(Ordering::SeqCst), 1);
        // Back again: the second activation.
        gpui_notify_window_state(id, 0, 0, 15, 1, 1, std::ptr::null());
        assert_eq!(CALLS.load(Ordering::SeqCst), 2);
        // Away while HIDDEN: the observer reports the deactivation and no
        // frame samples it, so the next sample reads active after active.
        // That is still a return, delivered once and by the sample.
        assert_eq!(gpui_notify_window_activation(id, 0), 1);
        assert_eq!(CALLS.load(Ordering::SeqCst), 2);
        assert_eq!(gpui_notify_window_activation(id, 1), 1);
        assert_eq!(CALLS.load(Ordering::SeqCst), 2);
        gpui_notify_window_state(id, 0, 0, 15, 1, 1, std::ptr::null());
        assert_eq!(CALLS.load(Ordering::SeqCst), 3);
        gpui_notify_window_state(id, 0, 0, 15, 1, 1, std::ptr::null());
        assert_eq!(CALLS.load(Ordering::SeqCst), 3);
        assert_eq!(gpui_notify_window_activation(999, 0), 0);
        gpui_reset_windows();
    }

    #[test]
    #[serial]
    #[cfg(not(feature = "gpui-backend"))]
    fn test_launch_callback() {
        gpui_reset_tree();

        static BUILDER_CALLED: AtomicU32 = AtomicU32::new(0);

        extern "C" fn test_builder(root: *mut GpuiElement) {
            assert!(!root.is_null());
            BUILDER_CALLED.fetch_add(1, Ordering::SeqCst);

            // Build a small tree inside the callback
            let tag = CString::new("span").unwrap();
            let child = gpui_create_element(tag.as_ptr());
            gpui_append_child(root, child);
            gpui_destroy_element(child);
        }

        BUILDER_CALLED.store(0, Ordering::SeqCst);

        let title = c("Test Window");
        gpui_launch(title.as_ptr(), 800.0, 600.0, test_builder);

        assert_eq!(BUILDER_CALLED.load(Ordering::SeqCst), 1);
        // Root + span child = 2 nodes
        assert_eq!(gpui_tree_node_count(), 2);
    }

    /// `gpui_has_window_backend` answers for the feature this very test
    /// binary was compiled with, in both directions: the default lane
    /// (`cargo test`) checks the 0 a featureless build must report, and
    /// `cargo test --features gpui-backend` checks the 1. The expected value
    /// is spelled per `cfg` rather than computed with `cfg!`, so the test
    /// does not restate the implementation it is checking.
    #[test]
    fn test_has_window_backend_matches_the_build() {
        #[cfg(feature = "gpui-backend")]
        assert_eq!(gpui_has_window_backend(), 1);
        #[cfg(not(feature = "gpui-backend"))]
        assert_eq!(gpui_has_window_backend(), 0);
    }

    // -----------------------------------------------------------------------
    // Tag-to-GPUI-kind mapping (via FFI)
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_element_kind_mapping_via_ffi() {
        gpui_reset_tree();

        // Container tags -> Div (1)
        for tag_name in &[
            "div", "section", "article", "nav", "header", "footer", "button", "ul", "li",
        ] {
            let tag = c(tag_name);
            let node = gpui_create_element(tag.as_ptr());
            assert_eq!(
                gpui_get_element_kind(node),
                1,
                "Expected Div for tag '{}'",
                tag_name
            );
            gpui_destroy_element(node);
        }

        // Text tags -> TextContainer (2)
        for tag_name in &["span", "p", "h1", "h2", "h3", "label", "strong", "em"] {
            let tag = c(tag_name);
            let node = gpui_create_element(tag.as_ptr());
            assert_eq!(
                gpui_get_element_kind(node),
                2,
                "Expected TextContainer for tag '{}'",
                tag_name
            );
            gpui_destroy_element(node);
        }

        // Img -> 3
        let img = gpui_create_element(c("img").as_ptr());
        assert_eq!(gpui_get_element_kind(img), 3);
        gpui_destroy_element(img);

        // Svg -> 4
        let svg = gpui_create_element(c("svg").as_ptr());
        assert_eq!(gpui_get_element_kind(svg), 4);
        gpui_destroy_element(svg);
    }

    // -----------------------------------------------------------------------
    // Repaint flag
    // -----------------------------------------------------------------------

    #[test]
    #[serial]
    fn test_repaint_request_explicit() {
        gpui_reset_windows();
        gpui_take_repaint_request(); // clear

        assert_eq!(gpui_take_repaint_request(), 0);
        gpui_request_repaint();
        assert_eq!(gpui_take_repaint_request(), 1);
        assert_eq!(gpui_take_repaint_request(), 0); // cleared
    }
}
