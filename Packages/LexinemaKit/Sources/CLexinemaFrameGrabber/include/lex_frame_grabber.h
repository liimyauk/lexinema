// CLexinemaFrameGrabber — source-level universal (arm64 + x86_64, macOS 14+)
// replacement for the closed-source x86_64-only `lexinema_frame_grabber.framework`.
//
// Public ABI contract (mirrors lib/playback/frame_grabber_bindings.dart):
//
//   LexGrabber *lex_grabber_create(void);
//   int32_t lex_grabber_open(LexGrabber *, const char *path,
//                            const char *headers, int32_t timeout_ms);
//   int64_t lex_grabber_duration_ms(LexGrabber *);
//   int32_t lex_grabber_video_width(LexGrabber *);
//   int32_t lex_grabber_video_height(LexGrabber *);
//   int32_t lex_grabber_grab(LexGrabber *, int64_t ts_ms,
//                            int32_t target_width, int32_t timeout_ms);
//   const uint8_t *lex_grabber_frame_pixels(LexGrabber *);
//   int32_t lex_grabber_frame_width(LexGrabber *);
//   int32_t lex_grabber_frame_height(LexGrabber *);
//   int32_t lex_grabber_interrupt(LexGrabber *);
//   void lex_grabber_destroy(LexGrabber *);
//   char *lex_subtitle_extract(const char *path, const char *headers,
//                              int32_t track_index, int32_t timeout_ms,
//                              int32_t *out_err);
//   void lex_subtitle_free(void *ptr);
//
// Error codes (FrameGrabberErrors in Dart):
//    0 success
//   -1 FFmpeg version gate failed (avutil 58 / avcodec 60 / avformat 60 / swscale 7)
//   -2 failed to open media
//   -3 no subtitle track
//   -4 subtitle track is not text-based
//   -6 allocation failed
//   -7 invalid frame
//   -8 busy or interrupted
//   -9 bad arguments
//  -10 no frame (1024 consecutive packets without a decoded frame)

#ifndef LEXINEMA_FRAME_GRABBER_H
#define LEXINEMA_FRAME_GRABBER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LexGrabber LexGrabber;

/// Error code values, kept in one place so Swift can mirror them.
enum LexGrabberError {
    LEX_OK = 0,
    LEX_ERR_VERSION = -1,
    LEX_ERR_OPEN = -2,
    LEX_ERR_NO_SUBTITLE = -3,
    LEX_ERR_NOT_TEXT_SUBTITLE = -4,
    LEX_ERR_ALLOC = -6,
    LEX_ERR_BAD_FRAME = -7,
    LEX_ERR_BUSY = -8,
    LEX_ERR_BAD_ARGS = -9,
    LEX_ERR_NO_FRAME = -10,
};

LexGrabber *lex_grabber_create(void);

/// Opens `path` (local path or URL). `headers` is an HTTP header blob in
/// FFmpeg's `headers` option format ("Key: Value\r\n..."), NULL/empty for
/// local files. A timeout <= 0 means the default (5000 ms).
int32_t lex_grabber_open(LexGrabber *handle, const char *path,
                         const char *headers, int32_t timeout_ms);

/// Duration in milliseconds, or -1 when not open / unknown.
int64_t lex_grabber_duration_ms(LexGrabber *handle);

/// Source video dimensions, or 0 when not open / no video stream.
int32_t lex_grabber_video_width(LexGrabber *handle);
int32_t lex_grabber_video_height(LexGrabber *handle);

/// Grabs the frame closest to `ts_ms`. The output is RGBA8888 packed, with
/// `target_width` clamped to the source width and the aspect ratio preserved.
int32_t lex_grabber_grab(LexGrabber *handle, int64_t ts_ms,
                         int32_t target_width, int32_t timeout_ms);

/// Latest grabbed frame: RGBA8888, stride = frame_width * 4. NULL before the
/// first successful grab.
const uint8_t *lex_grabber_frame_pixels(LexGrabber *handle);
int32_t lex_grabber_frame_width(LexGrabber *handle);
int32_t lex_grabber_frame_height(LexGrabber *handle);

/// Atomically sets the interrupt flag and returns its previous value.
int32_t lex_grabber_interrupt(LexGrabber *handle);

void lex_grabber_destroy(LexGrabber *handle);

/// Extracts text subtitles from `path`. `track_index` counts subtitle streams
/// (AVMEDIA_TYPE_SUBTITLE) in stream order starting at 0; non text subtitle
/// codecs (AV_CODEC_PROP_TEXT_SUB missing) return -4, an out-of-range index
/// returns -3. On success returns an ASS document beginning with
/// "[Events]\nFormat: ..." followed by "Dialogue:" lines, allocated with
/// malloc; release with lex_subtitle_free. On failure returns NULL and stores
/// the negative error code in *out_err (when out_err != NULL).
char *lex_subtitle_extract(const char *path, const char *headers,
                           int32_t track_index, int32_t timeout_ms,
                           int32_t *out_err);

/// Frees a string returned by lex_subtitle_extract. NULL is a no-op.
void lex_subtitle_free(void *ptr);

/// The FFmpeg library major versions the vendored headers (and therefore this
/// module's compiled-in struct layouts) were generated for:
///   out[0] = libavutil major (58)
///   out[1] = libavcodec major (60)
///   out[2] = libavformat major (60)
///   out[3] = libswscale major (7)
/// Mirrors the runtime gate enforced by lex_grabber_open / lex_subtitle_extract
/// (which reject mismatches with -1). `out` must hold 4 int32_t values.
void lex_grabber_ffmpeg_header_version(int32_t out[4]);

#ifdef __cplusplus
}
#endif

#endif /* LEXINEMA_FRAME_GRABBER_H */
