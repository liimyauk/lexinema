// Umbrella header for the CLibMPV SwiftPM target.
//
// Includes the complete libmpv C API surface the package vendors:
//   * mpv/client.h     — mpv client API
//   * mpv/render.h     — render API (mpv_render_context, OpenGL via render_gl)
//   * mpv/render_gl.h  — OpenGL backend structs / helpers
//   * mpv/stream_cb.h  — custom stream callback structs
//
// render_gl.h pulls in OpenGL headers through its own includes; it is part of
// the tree because Phase 3 binds `mpv_render_context_create(MPV_RENDER_API_TYPE_OPENGL)`
// and the CAOpenGLLayer video layer needs the opengl init params struct.
#ifndef LEXINEMA_CLIBMPV_UMBRELLA_H
#define LEXINEMA_CLIBMPV_UMBRELLA_H

#include "mpv/client.h"
#include "mpv/render.h"
#include "mpv/render_gl.h"
#include "mpv/stream_cb.h"

#endif /* LEXINEMA_CLIBMPV_UMBRELLA_H */
