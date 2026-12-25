// CLibMPV — libmpv C API module (header-only from Swift's perspective).
//
// The mpv C API is implemented by the vendored universal Mpv.xcframework
// (linked via @rpath through Package.swift's linker settings). This empty
// translation unit exists so the target is a regular compiled C target: it
// gives SwiftPM / xcodebuild an object file to link (Xcode's package
// integration requires one for every library target), and it anchors the
// module's public headers (mpv/client.h, mpv/render.h, mpv/render_gl.h,
// mpv/stream_cb.h) in the build graph without reimplementing anything.
//
// Future phases may add small C shims here (e.g. an mpv_render_context
// OpenGL glue layer) — the module surface is already re-exported by
// module.modulemap.

#include <stddef.h>

#include "mpv/client.h"

/// Compile-time presence anchor so the module is never "empty" to the
/// compiler's eyes. `mpv_handle` is an opaque struct declared by mpv/client.h;
/// taking a pointer to it only compiles when the header is present and valid.
const void *lexinema_clibmpv_module_anchor(void) {
    mpv_handle *handle = NULL;
    return (const void *)handle;
}
