# Vendored FFmpeg 6.0 public headers

These headers are verbatim copies of the public headers shipped in the official
FFmpeg **6.0** release tarball (`https://ffmpeg.org/releases/ffmpeg-6.0.tar.xz`,
SHA-256 `57be87c22d9b49c112b6d24bc67d42508660e6b718b3db89c44e47e289137082`, tag
`n6.0`) for the four libraries the grabber links against:

| library    | runtime version (XCFramework) | headers                     |
|------------|-------------------------------|-----------------------------|
| libavutil  | 58.2.100                      | `libavutil/*.h`             |
| libavcodec | 60.3.100                      | `libavcodec/*.h`            |
| libavformat| 60.3.100                      | `libavformat/*.h`           |
| libswscale | 7.1.100                       | `libswscale/*.h`            |

Only the include-closure of the public API used by `lex_frame_grabber.c` is
copied: `avformat.h`, `avcodec.h`, `swscale.h`, `imgutils.h`, `opt.h`, `log.h`,
`dict.h` and their transitive includes. No internal (private) FFmpeg header is
present and no struct layout is hand-written: `lex_frame_grabber.c` binds every
field access to these headers through compile-time `_Static_assert` layout
checks, so a header/binary ABI mismatch fails the build instead of reading the
wrong offsets.

`libavutil/avconfig.h` is generated the same way `ffmpeg configure` does it
(`AV_HAVE_BIGENDIAN 0`, `AV_HAVE_FAST_UNALIGNED 1`), which matches macOS on
both arm64 and x86_64.

`Scripts/setup_frameworks.sh` verifies the closure is still present (it never
overwrites these files, they are committed to the repository and hash-pinned in
`VENDOR_FFMPEG_HEADERS.sha256`).
