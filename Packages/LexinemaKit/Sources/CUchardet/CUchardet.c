// CUchardet — uchardet C API module (header-only from Swift's perspective).
//
// The detector is implemented by the vendored universal Uchardet.xcframework
// (linked via @rpath through Package.swift's linker settings). This empty
// translation unit exists so the target is a regular compiled C target: it
// gives SwiftPM / xcodebuild an object file to link (Xcode's package
// integration requires one for every library target), and it anchors the
// module's public header (uchardet.h) in the build graph.
//
// Future phases may add small C shims here (e.g. a streaming convenience
// wrapper) — the module surface is already re-exported by module.modulemap.

#include <stddef.h>

#include "uchardet.h"

/// Compile-time presence anchor (uchardet_t is declared by uchardet.h; the
/// sizeof expression only compiles when the header is present and valid).
int lexinema_cuchardet_module_anchor(void) {
    return (int)sizeof(uchardet_t);
}
