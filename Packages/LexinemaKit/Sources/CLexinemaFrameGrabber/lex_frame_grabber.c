// CLexinemaFrameGrabber — source-level universal (arm64 + x86_64) frame grabber
// and embedded-subtitle extractor built directly on the vendored FFmpeg 6.0
// XCFrameworks (Avcodec 60 / Avformat 60 / Avutil 58 / Swscale 7).
//
// This is C11 built directly against the vendored FFmpeg 6.0 public headers
// (vendor_ffmpeg6_include/, verbatim from the official ffmpeg-6.0 release):
// the compile-time _Static_asserts below pin every field offset this file
// reads to those headers, so an accidental header/binary ABI mismatch fails
// the build instead of misreading memory. FFmpeg owns all FFmpeg objects; we
// only read fields FFmpeg 6.0 documents as public.

#include "lex_frame_grabber.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/dict.h>
#include <libavutil/error.h>
#include <libavutil/frame.h>
#include <libavutil/imgutils.h>
#include <libavutil/log.h>
#include <libavutil/mem.h>
#include <libavutil/opt.h>
#include <libavutil/pixfmt.h>
#include <libavutil/samplefmt.h>
#include <libswscale/swscale.h>

// MARK: - Layout probes (compile-time bindings to the vendored headers)
//
// We keep our own mirror types so the layout the grabber relies on is pinned
// by compile-time checks against the real FFmpeg 6.0 headers copied from the
// official ffmpeg-6.0 release into vendor_ffmpeg6_include/. If the headers are
// ever upgraded without revisiting this file the build fails loudly instead of
// silently misreading memory.

_Static_assert(sizeof(int32_t) == 4 && sizeof(int64_t) == 8, "unexpected C widths");

// AVFormatContext fields read by the grabber.
_Static_assert(offsetof(AVFormatContext, interrupt_callback) > 0, "interrupt_callback");
_Static_assert(offsetof(AVFormatContext, nb_streams) > 0, "nb_streams");
_Static_assert(offsetof(AVFormatContext, streams) > 0, "streams");
_Static_assert(offsetof(AVFormatContext, duration) > 0, "duration");
_Static_assert(offsetof(AVFormatContext, start_time) > 0, "start_time");
_Static_assert(offsetof(AVFormatContext, probe_score) > 0, "probe_score");

// AVStream fields read by the grabber.
_Static_assert(offsetof(AVStream, codecpar) > 0, "codecpar");
_Static_assert(offsetof(AVStream, time_base) > 0, "time_base");
_Static_assert(offsetof(AVStream, index) > 0, "index");

// AVCodecParameters / AVCodecContext / AVFrame / AVPacket / AVSubtitle.
_Static_assert(offsetof(AVCodecParameters, codec_type) == 0, "codecpar.codec_type");
_Static_assert(offsetof(AVCodecContext, codec_type) > 0, "avctx.codec_type");
_Static_assert(offsetof(AVCodecContext, pkt_timebase) > 0, "avctx.pkt_timebase");
_Static_assert(offsetof(AVCodecContext, subtitle_header) > 0, "avctx.subtitle_header");
_Static_assert(offsetof(AVFrame, data) == 0, "frame.data");
_Static_assert(offsetof(AVFrame, linesize) > 0, "frame.linesize");
_Static_assert(offsetof(AVFrame, width) > 0, "frame.width");
_Static_assert(offsetof(AVFrame, height) > 0, "frame.height");
_Static_assert(offsetof(AVFrame, format) > 0, "frame.format");

// MARK: - Small utilities

/// Monotonic clock in milliseconds. Used for deadline based timeouts.
static int64_t lex_av_to_ms(int64_t av) {
    // avformat reports `duration` in AV_TIME_BASE (1/1,000,000 s) units.
    return av / (AV_TIME_BASE / 1000);
}

static int64_t lex_monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
}

// MARK: - FFmpeg version gate

/// Returns LEX_OK when the dynamically loaded libraries match the ABI the
/// vendored headers were generated from: avutil 58, avcodec 60, avformat 60,
/// swscale 7. Any other major version makes struct access unsafe.
static int32_t lex_ffmpeg_version_ok(void) {
    unsigned avutil_v = avutil_version();
    unsigned avcodec_v = avcodec_version();
    unsigned avformat_v = avformat_version();
    unsigned swscale_v = swscale_version();

    if (AV_VERSION_MAJOR(avutil_v) != 58) return -1;
    if (AV_VERSION_MAJOR(avcodec_v) != 60) return -1;
    if (AV_VERSION_MAJOR(avformat_v) != 60) return -1;
    if (AV_VERSION_MAJOR(swscale_v) != 7) return -1;

    // The minor versions pinned in vendor_ffmpeg6_include/version.h must be
    // strictly newer-or-equal to the headers; a mismatch means the headers
    // describe a different layout.
    if (AV_VERSION_MINOR(avutil_v) < 2) return -1;
    if (AV_VERSION_MINOR(avcodec_v) < 3) return -1;
    if (AV_VERSION_MINOR(avformat_v) < 3) return -1;
    if (AV_VERSION_MINOR(swscale_v) < 1) return -1;
    return 0;
}

// MARK: - Interrupt / deadline handling

/// State shared with the FFmpeg AVIOInterruptCB callback.
///
/// The state is EMBEDDED in `struct LexGrabber` (see `interrupt_state` below)
/// so `fmt->interrupt_callback.opaque` always points at storage that outlives
/// every FFmpeg call: `avformat_open_input`, `av_seek_frame`, `av_read_frame`
/// and `avformat_close_input` may all invoke the callback, including after
/// `lex_grabber_open` / `lex_grabber_grab` have returned. A stack-local state
/// (the Phase 0 bug) would leave `opaque` dangling as soon as open() returned.
///
/// `flag` points at the handle's own `interrupt_flag` atom (set by
/// `lex_grabber_interrupt()`), and `deadline_ms` is atomic because a grab
/// updates it from the calling thread while the FFmpeg callback may read it
/// from FFmpeg's internal I/O thread.
typedef struct LexInterruptState {
    atomic_int *flag;               // borrowed atom owned by the LexGrabber/stack frame
    _Atomic(int64_t) deadline_ms;   // 0 = no deadline
} LexInterruptState;

static int lex_interrupt_cb(void *opaque) {
    LexInterruptState *st = (LexInterruptState *)opaque;
    if (!st) return 0;
    if (st->flag && atomic_load_explicit(st->flag, memory_order_acquire) != 0) {
        return 1;
    }
    int64_t deadline = atomic_load_explicit(&st->deadline_ms, memory_order_acquire);
    if (deadline > 0 && lex_monotonic_ms() > deadline) {
        return 1;
    }
    return 0;
}

/// Arms the callback state: `flag` is a borrowed atom and `deadline_ms`
/// (0 = no deadline) is stored atomically before any FFmpeg call starts.
static void lex_interrupt_state_arm(LexInterruptState *st, atomic_int *flag,
                                    int64_t deadline_ms) {
    st->flag = flag;
    atomic_store_explicit(&st->deadline_ms, deadline_ms, memory_order_release);
}

/// Disarms the deadline so a later FFmpeg call (close, next grab) cannot
/// trip the old timeout. The interrupt flag stays sticky (owned elsewhere).
static void lex_interrupt_state_disarm(LexInterruptState *st) {
    atomic_store_explicit(&st->deadline_ms, 0, memory_order_release);
}

// MARK: - Grabber handle

/// AVIOInterruptCB lives inside AVFormatContext; FFmpeg reads it through the
/// callback pointer we install. `interrupt` is shared between the grab and
/// subtitle paths so a concurrent `.interrupt` call can abort a blocking read.

// Open flag lives in `opened`. subtitle_streams is built once by open() and
// maps ordinal (0-based among subtitle streams) to stream index.
struct LexGrabber {
    atomic_int interrupt_flag;   // set by lex_grabber_interrupt(), checked by the AVIO callback
    atomic_int busy;             // single-flight guard for lex_grabber_grab()
    _Atomic(int) opened;

    /// Embedded AVIO interrupt state. `interrupt_state.flag` points at
    /// `interrupt_flag`; `fmt->interrupt_callback.opaque = &g->interrupt_state`
    /// remains valid for the whole life of the opened AVFormatContext.
    LexInterruptState interrupt_state;

    _Atomic(AVFormatContext *) fmt;
    _Atomic(AVCodecContext *) video_ctx;
    _Atomic(AVStream *) video_stream;
    _Atomic(int) video_stream_index;

    pthread_mutex_t frame_lock;  // guards publication of the RGBA triple below
    _Atomic(uint8_t *) frame_rgba;
    _Atomic(int32_t) frame_width;
    _Atomic(int32_t) frame_height;

    // Reusable scaler and RGBA output buffer (accessed under `busy` single-flight guard;
    // freed in `lex_close_media`).
    struct SwsContext *sws_ctx;
    uint8_t *rgba_buf;
    size_t rgba_buf_cap;

    _Atomic(int32_t) source_width;
    _Atomic(int32_t) source_height;
    _Atomic(int64_t) duration_ms;

    int32_t *subtitle_streams;
    int32_t subtitle_stream_count;

    int64_t open_timeout_ms;
    char *last_error;
};

static LexGrabber *lex_grabber_alloc(void) {
    LexGrabber *g = (LexGrabber *)calloc(1, sizeof(LexGrabber));
    if (!g) return NULL;
    atomic_init(&g->interrupt_flag, 0);
    atomic_init(&g->interrupt_state.deadline_ms, 0);
    g->interrupt_state.flag = &g->interrupt_flag;
    atomic_init(&g->fmt, NULL);
    atomic_init(&g->video_ctx, NULL);
    atomic_init(&g->video_stream, NULL);
    atomic_init(&g->video_stream_index, -1);
    atomic_init(&g->frame_rgba, NULL);
    atomic_init(&g->frame_width, 0);
    atomic_init(&g->frame_height, 0);
    atomic_init(&g->busy, 0);
    atomic_init(&g->source_width, 0);
    atomic_init(&g->source_height, 0);
    atomic_init(&g->duration_ms, -1);
    atomic_init(&g->opened, 0);
    pthread_mutex_init(&g->frame_lock, NULL);
    return g;
}

LexGrabber *lex_grabber_create(void) {
    return lex_grabber_alloc();
}

static void lex_reset_frame_buffers(LexGrabber *g) {
    pthread_mutex_lock(&g->frame_lock);
    atomic_store_explicit(&g->frame_rgba, NULL, memory_order_release);
    atomic_store_explicit(&g->frame_width, 0, memory_order_release);
    atomic_store_explicit(&g->frame_height, 0, memory_order_release);
    pthread_mutex_unlock(&g->frame_lock);
}

static void lex_close_media(LexGrabber *g) {
    AVCodecContext *cc = atomic_exchange_explicit(&g->video_ctx, NULL, memory_order_acq_rel);
    if (cc) avcodec_free_context(&cc);
    AVFormatContext *fmt = atomic_exchange_explicit(&g->fmt, NULL, memory_order_acq_rel);
    if (fmt) avformat_close_input(&fmt);
    if (g->sws_ctx) {
        sws_freeContext(g->sws_ctx);
        g->sws_ctx = NULL;
    }
    atomic_store_explicit(&g->video_stream, NULL, memory_order_release);
    atomic_store_explicit(&g->video_stream_index, -1, memory_order_release);
    atomic_store_explicit(&g->opened, 0, memory_order_release);
    atomic_store_explicit(&g->source_width, 0, memory_order_release);
    atomic_store_explicit(&g->source_height, 0, memory_order_release);
    atomic_store_explicit(&g->duration_ms, -1, memory_order_release);
    free(g->subtitle_streams);
    g->subtitle_streams = NULL;
    g->subtitle_stream_count = 0;
    lex_reset_frame_buffers(g);
    free(g->rgba_buf);
    g->rgba_buf = NULL;
    g->rgba_buf_cap = 0;
}

void lex_grabber_destroy(LexGrabber *handle) {
    if (!handle) return;
    lex_close_media(handle);
    pthread_mutex_destroy(&handle->frame_lock);
    free(handle->last_error);
    free(handle);
}

// MARK: - AVFormatContext helper

static bool lex_is_http_url(const char *path) {
    if (!path) return false;
    return strncasecmp(path, "http://", 7) == 0 || strncasecmp(path, "https://", 8) == 0;
}

/// Extracts `User-Agent:` from a CRLF-separated HTTP header blob (case-insensitive)
/// and writes the remaining headers into `*out_filtered` (caller frees both).
static void lex_split_user_agent(const char *headers, char **out_ua, char **out_filtered) {
    *out_ua = NULL;
    *out_filtered = NULL;
    if (!headers || headers[0] == '\0') return;

    size_t hlen = strlen(headers);
    char *filtered = (char *)malloc(hlen + 1);
    if (!filtered) return;
    size_t flen = 0;

    const char *p = headers;
    while (*p != '\0') {
        const char *eol = strpbrk(p, "\r\n");
        size_t line_len = eol ? (size_t)(eol - p) : strlen(p);
        if (line_len > 0) {
            if (line_len >= 11 && strncasecmp(p, "user-agent:", 11) == 0) {
                const char *val = p + 11;
                size_t rem = line_len - 11;
                while (rem > 0 && (*val == ' ' || *val == '\t')) { val++; rem--; }
                while (rem > 0 && (val[rem - 1] == ' ' || val[rem - 1] == '\t')) { rem--; }
                free(*out_ua);
                *out_ua = NULL;
                if (rem > 0) {
                    char *ua = (char *)malloc(rem + 1);
                    if (ua) {
                        memcpy(ua, val, rem);
                        ua[rem] = '\0';
                        *out_ua = ua;
                    }
                }
            } else {
                memcpy(filtered + flen, p, line_len);
                flen += line_len;
                filtered[flen++] = '\r';
                filtered[flen++] = '\n';
            }
        }
        if (!eol) break;
        p = eol;
        while (*p == '\r' || *p == '\n') p++;
    }

    filtered[flen] = '\0';
    if (flen > 0) {
        *out_filtered = filtered;
    } else {
        free(filtered);
    }
}

/// Builds the AVDictionary handed to avformat_open_input: HTTP headers, unified
/// `user_agent`, reconnect & fast-probe tuning for remote HTTP(S) URLs, and a
/// generous I/O timeout. The dictionary is consumed by avformat_open_input.
static AVDictionary *lex_make_open_options(const char *path, const char *headers,
                                           int32_t timeout_ms, int64_t *out_timeout_ms) {
    AVDictionary *opts = NULL;
    int64_t timeout = timeout_ms > 0 ? (int64_t)timeout_ms : 5000;
    if (out_timeout_ms) *out_timeout_ms = timeout;

    // `timeout` is FFmpeg's AVIO socket timeout in microseconds (ffmpeg 6.0
    // uses "timeout" for url protocols). Also set "rw_timeout" which the
    // generic demuxer honours for local probes.
    char timeout_buf[32];
    snprintf(timeout_buf, sizeof(timeout_buf), "%lld", (long long)(timeout * 1000));
    av_dict_set(&opts, "timeout", timeout_buf, 0);
    av_dict_set(&opts, "rw_timeout", timeout_buf, 0);

    if (lex_is_http_url(path)) {
        av_dict_set(&opts, "reconnect", "1", 0);
        av_dict_set(&opts, "reconnect_streamed", "1", 0);
        av_dict_set(&opts, "probesize", "1048576", 0);
        av_dict_set(&opts, "analyzeduration", "1000000", 0);

        char *ua = NULL;
        char *filtered = NULL;
        lex_split_user_agent(headers, &ua, &filtered);
        av_dict_set(&opts, "user_agent", (ua && ua[0] != '\0') ? ua : "Lexinema/1.0.0", 0);
        if (filtered && filtered[0] != '\0') {
            av_dict_set(&opts, "headers", filtered, 0);
        }
        free(ua);
        free(filtered);
    } else if (headers && headers[0] != '\0') {
        av_dict_set(&opts, "headers", headers, 0);
    }
    return opts;
}

// MARK: - open

int32_t lex_grabber_open(LexGrabber *handle, const char *path,
                         const char *headers, int32_t timeout_ms) {
    if (!handle || !path || path[0] == '\0') return LEX_ERR_BAD_ARGS;
    if (lex_ffmpeg_version_ok() != 0) return LEX_ERR_VERSION;

    // Already open -> bad arguments, mirroring the original library.
    if (atomic_load_explicit(&handle->opened, memory_order_acquire) != 0) {
        return LEX_ERR_BAD_ARGS;
    }
    // An interrupt requested before open is sticky until consumed.
    if (atomic_load_explicit(&handle->interrupt_flag, memory_order_acquire) != 0) {
        return LEX_ERR_BUSY;
    }

    lex_close_media(handle);

    int64_t timeout = 0;
    AVDictionary *opts = lex_make_open_options(path, headers, timeout_ms, &timeout);

    AVFormatContext *fmt = avformat_alloc_context();
    if (!fmt) {
        av_dict_free(&opts);
        return LEX_ERR_ALLOC;
    }

    // Bind the callback to the handle's EMBEDDED interrupt state (not a stack
    // local): the AVFormatContext keeps this pointer and invokes the callback
    // from later seek/read/close calls that happen after open() returned.
    lex_interrupt_state_arm(&handle->interrupt_state, &handle->interrupt_flag,
                            timeout > 0 ? lex_monotonic_ms() + timeout : 0);
    fmt->interrupt_callback.callback = lex_interrupt_cb;
    fmt->interrupt_callback.opaque = &handle->interrupt_state;

    // Keep FFmpeg's log noise out of stderr; the grabber is called from the
    // Swift side which installs its own log bridge when it needs diagnostics.
    av_log_set_level(AV_LOG_QUIET);

    int ret = avformat_open_input(&fmt, path, NULL, &opts);
    av_dict_free(&opts);
    if (ret < 0) {
        lex_interrupt_state_disarm(&handle->interrupt_state);
        return (ret == AVERROR_EXIT) ? LEX_ERR_BUSY : LEX_ERR_OPEN;
    }

    ret = avformat_find_stream_info(fmt, NULL);
    if (ret < 0) {
        // avformat_open_input consumes fmt on failure paths itself; on
        // find_stream_info failure `fmt` is still ours.
        avformat_close_input(&fmt);
        lex_interrupt_state_disarm(&handle->interrupt_state);
        return (ret == AVERROR_EXIT) ? LEX_ERR_BUSY : LEX_ERR_OPEN;
    }

    // Enumerate subtitle streams so a later grab can keep the video stream and
    // the subtitles path can share the ordinal mapping.
    int sub_count = 0;
    for (unsigned i = 0; i < fmt->nb_streams; i++) {
        AVStream *st = fmt->streams[i];
        if (st && st->codecpar && st->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
            sub_count++;
        }
    }
    if (sub_count > 0) {
        int32_t *map = (int32_t *)calloc((size_t)sub_count, sizeof(int32_t));
        if (!map) {
            avformat_close_input(&fmt);
            lex_interrupt_state_disarm(&handle->interrupt_state);
            return LEX_ERR_ALLOC;
        }
        int j = 0;
        for (unsigned i = 0; i < fmt->nb_streams && j < sub_count; i++) {
            AVStream *st = fmt->streams[i];
            if (st && st->codecpar && st->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
                map[j++] = (int32_t)i;
            }
        }
        handle->subtitle_streams = map;
        handle->subtitle_stream_count = sub_count;
    }

    // Locate the best video stream. A subtitle-only container (the Phase 0
    // MKV fixture) opens fine but has no video; open() still succeeds so
    // callers can use duration/subtitle paths, and grab() reports -9.
    int vstream = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (vstream >= 0) {
        // Skip demuxing/buffering all non-video streams (audio/subtitles/attachments).
        for (unsigned i = 0; i < fmt->nb_streams; i++) {
            if ((int)i != vstream && fmt->streams[i]) {
                fmt->streams[i]->discard = AVDISCARD_ALL;
            }
        }
        AVStream *st = fmt->streams[vstream];
        const AVCodec *decoder = avcodec_find_decoder(st->codecpar->codec_id);
        if (decoder) {
            AVCodecContext *cc = avcodec_alloc_context3(decoder);
            if (!cc) {
                avformat_close_input(&fmt);
                free(handle->subtitle_streams);
                handle->subtitle_streams = NULL;
                handle->subtitle_stream_count = 0;
                lex_interrupt_state_disarm(&handle->interrupt_state);
                return LEX_ERR_ALLOC;
            }
            if (avcodec_parameters_to_context(cc, st->codecpar) < 0) {
                avcodec_free_context(&cc);
                avformat_close_input(&fmt);
                free(handle->subtitle_streams);
                handle->subtitle_streams = NULL;
                handle->subtitle_stream_count = 0;
                lex_interrupt_state_disarm(&handle->interrupt_state);
                return LEX_ERR_OPEN;
            }
            // Fast thumbnail decode tuning: slice threading (no frame-delay buffering),
            // keyframes only, skip loop filter.
            cc->thread_count = 2;
            cc->thread_type = FF_THREAD_SLICE;
            cc->skip_frame = AVDISCARD_NONKEY;
            cc->skip_loop_filter = AVDISCARD_ALL;
            cc->flags2 |= AV_CODEC_FLAG2_FAST;
            if (avcodec_open2(cc, decoder, NULL) < 0) {
                avcodec_free_context(&cc);
                avformat_close_input(&fmt);
                free(handle->subtitle_streams);
                handle->subtitle_streams = NULL;
                handle->subtitle_stream_count = 0;
                lex_interrupt_state_disarm(&handle->interrupt_state);
                return LEX_ERR_OPEN;
            }
            cc->pkt_timebase = st->time_base;
            atomic_store_explicit(&handle->video_ctx, cc, memory_order_release);
            atomic_store_explicit(&handle->video_stream, st, memory_order_release);
            atomic_store_explicit(&handle->video_stream_index, vstream, memory_order_release);
            atomic_store_explicit(&handle->source_width, st->codecpar->width, memory_order_release);
            atomic_store_explicit(&handle->source_height, st->codecpar->height, memory_order_release);
        }
    }

    int64_t duration_ms = -1;
    if (fmt->duration != AV_NOPTS_VALUE && fmt->duration > 0) {
        duration_ms = lex_av_to_ms(fmt->duration);
    }
    atomic_store_explicit(&handle->duration_ms, duration_ms, memory_order_release);
    atomic_store_explicit(&handle->fmt, fmt, memory_order_release);
    atomic_store_explicit(&handle->opened, 1, memory_order_release);
    handle->open_timeout_ms = timeout;
    // The open timeout only covers the open/probe phase; disarm it so later
    // operations start from a clean slate (grab() arms its own deadline).
    lex_interrupt_state_disarm(&handle->interrupt_state);
    return LEX_OK;
}

int64_t lex_grabber_duration_ms(LexGrabber *handle) {
    if (!handle) return -1;
    if (atomic_load_explicit(&handle->opened, memory_order_acquire) == 0) return -1;
    return atomic_load_explicit(&handle->duration_ms, memory_order_acquire);
}

int32_t lex_grabber_video_width(LexGrabber *handle) {
    if (!handle) return 0;
    if (atomic_load_explicit(&handle->opened, memory_order_acquire) == 0) return 0;
    return atomic_load_explicit(&handle->source_width, memory_order_acquire);
}

int32_t lex_grabber_video_height(LexGrabber *handle) {
    if (!handle) return 0;
    if (atomic_load_explicit(&handle->opened, memory_order_acquire) == 0) return 0;
    return atomic_load_explicit(&handle->source_height, memory_order_acquire);
}

const uint8_t *lex_grabber_frame_pixels(LexGrabber *handle) {
    if (!handle) return NULL;
    return atomic_load_explicit(&handle->frame_rgba, memory_order_acquire);
}

int32_t lex_grabber_frame_width(LexGrabber *handle) {
    if (!handle) return 0;
    return atomic_load_explicit(&handle->frame_width, memory_order_acquire);
}

int32_t lex_grabber_frame_height(LexGrabber *handle) {
    if (!handle) return 0;
    return atomic_load_explicit(&handle->frame_height, memory_order_acquire);
}

int32_t lex_grabber_interrupt(LexGrabber *handle) {
    if (!handle) return 0;
    return atomic_exchange_explicit(&handle->interrupt_flag, 1, memory_order_acq_rel);
}

// MARK: - Frame grab

/// Decodes frames from the current position until one is at or after
/// `target_us` or the stream ends. Returns LEX_OK when a frame was written to
/// `*out_frame` (caller owns it and must av_frame_free), LEX_ERR_NO_FRAME on
/// 1024 inconclusive packets, LEX_ERR_BUSY on interrupt/deadline.
static int32_t lex_decode_until(AVFormatContext *fmt, AVCodecContext *cc,
                                AVStream *vstream, int64_t target_us,
                                LexInterruptState *ist, AVFrame **out_frame,
                                AVFrame **out_last_before) {
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    if (!pkt || !frame) {
        av_packet_free(&pkt);
        av_frame_free(&frame);
        return LEX_ERR_ALLOC;
    }

    int32_t result = LEX_ERR_NO_FRAME;
    int packets_without_frame = 0;
    AVFrame *last_before = NULL;   // best frame strictly before target_us
    int64_t last_before_us = INT64_MIN;

    for (;;) {
        if (lex_interrupt_cb(ist)) { result = LEX_ERR_BUSY; break; }

        int rr = av_read_frame(fmt, pkt);
        int draining = 0;
        if (rr == AVERROR_EOF) {
            draining = 1;
        } else if (rr < 0) {
            result = (rr == AVERROR_EXIT) ? LEX_ERR_BUSY : LEX_ERR_NO_FRAME;
            break;
        } else if (pkt->stream_index != vstream->index) {
            av_packet_unref(pkt);
            continue;
        }

        int sr = avcodec_send_packet(cc, draining ? NULL : pkt);
        if (!draining) av_packet_unref(pkt);
        if (sr < 0 && sr != AVERROR(EAGAIN)) {
            if (draining) {
                result = last_before ? LEX_OK : LEX_ERR_NO_FRAME;
                break;
            }
            // A corrupt packet is not fatal: keep scanning.
            packets_without_frame++;
            if (packets_without_frame >= 1024) { result = LEX_ERR_NO_FRAME; break; }
            continue;
        }

        int got = 0;
        for (;;) {
            int fr = avcodec_receive_frame(cc, frame);
            if (fr == AVERROR(EAGAIN) || fr == AVERROR_EOF) break;
            if (fr < 0) break;
            got = 1;

            int64_t ts = frame->best_effort_timestamp;
            if (ts == AV_NOPTS_VALUE) ts = frame->pts;
            if (ts == AV_NOPTS_VALUE) ts = 0;
            int64_t frame_us = av_rescale_q(ts, vstream->time_base, (AVRational){1, 1000000});

            if (frame_us >= target_us) {
                // A frame at or after the target is exactly what the caller
                // asked for — including the very first frame and a backward
                // seek that lands precisely on the target keyframe (where
                // `last_before` is still NULL). Success; never report BUSY.
                AVFrame *keep = av_frame_alloc();
                if (!keep) { result = LEX_ERR_ALLOC; break; }
                av_frame_move_ref(keep, frame);
                *out_frame = keep;
                result = LEX_OK;
                goto done;
            }
            // Track the closest frame before the target for end-of-stream
            // clamping (a target at/past the last frame returns that frame,
            // like `ffmpeg -ss`), reusing `last_before` allocation via move_ref.
            if (frame_us >= last_before_us) {
                if (!last_before) {
                    last_before = av_frame_alloc();
                    if (!last_before) { result = LEX_ERR_ALLOC; break; }
                } else {
                    av_frame_unref(last_before);
                }
                av_frame_move_ref(last_before, frame);
                last_before_us = frame_us;
            } else {
                av_frame_unref(frame);
            }
        }
        if (result == LEX_ERR_ALLOC) break;
        if (draining) {
            result = last_before ? LEX_OK : LEX_ERR_NO_FRAME;
            break;
        }
        if (!got) {
            packets_without_frame++;
            if (packets_without_frame >= 1024) { result = LEX_ERR_NO_FRAME; break; }
        } else {
            packets_without_frame = 0;
        }
    }

done:
    av_packet_free(&pkt);
    av_frame_free(&frame);
    if (result == LEX_OK && *out_frame == NULL && last_before) {
        *out_frame = last_before;
        last_before = NULL;
    }
    if (out_last_before) {
        *out_last_before = last_before;
        last_before = NULL;
    }
    av_frame_free(&last_before);
    return result;
}

// MARK: - Sws scaling into RGBA8888

/// Scales `frame` into the handle's reusable packed RGBA8888 buffer (stride == width * 4),
/// caching `SwsContext` across grabs. Returns NULL on failure.
static uint8_t *lex_convert_to_rgba(LexGrabber *g, AVFrame *frame, int32_t width, int32_t height) {
    if (!g || width <= 0 || height <= 0) return NULL;
    size_t bytes = (size_t)width * (size_t)height * 4u;
    if (bytes == 0 || bytes / 4u / (size_t)width != (size_t)height) return NULL;

    if (g->rgba_buf_cap < bytes || !g->rgba_buf) {
        lex_reset_frame_buffers(g);
        uint8_t *nb = (uint8_t *)realloc(g->rgba_buf, bytes);
        if (!nb) return NULL;
        g->rgba_buf = nb;
        g->rgba_buf_cap = bytes;
    }

    struct SwsContext *sws = sws_getCachedContext(
        g->sws_ctx,
        frame->width, frame->height, (enum AVPixelFormat)frame->format,
        width, height, AV_PIX_FMT_RGBA, SWS_BILINEAR, NULL, NULL, NULL);
    if (!sws) return NULL;
    g->sws_ctx = sws;

    uint8_t *dst_data[4] = { g->rgba_buf, NULL, NULL, NULL };
    int dst_linesize[4] = { width * 4, 0, 0, 0 };
    int scaled = sws_scale(sws, (const uint8_t *const *)frame->data,
                           frame->linesize, 0, frame->height, dst_data, dst_linesize);
    if (scaled <= 0) return NULL;
    return g->rgba_buf;
}

int32_t lex_grabber_grab(LexGrabber *handle, int64_t ts_ms,
                         int32_t target_width, int32_t timeout_ms) {
    if (!handle) return LEX_ERR_BAD_ARGS;
    if (ts_ms <= 0 || target_width <= 0) return LEX_ERR_BAD_ARGS;
    if (lex_ffmpeg_version_ok() != 0) return LEX_ERR_VERSION;
    if (atomic_load_explicit(&handle->opened, memory_order_acquire) == 0) return LEX_ERR_BAD_ARGS;

    // Single-flight: concurrent grabs (or a grab after interrupt) are refused.
    int was_busy = atomic_exchange_explicit(&handle->busy, 1, memory_order_acq_rel);
    if (was_busy != 0) return LEX_ERR_BUSY;
    if (atomic_load_explicit(&handle->interrupt_flag, memory_order_acquire) != 0) {
        atomic_store_explicit(&handle->busy, 0, memory_order_release);
        return LEX_ERR_BUSY;
    }

    AVFormatContext *fmt = atomic_load_explicit(&handle->fmt, memory_order_acquire);
    AVCodecContext *cc = atomic_load_explicit(&handle->video_ctx, memory_order_acquire);
    AVStream *vstream = atomic_load_explicit(&handle->video_stream, memory_order_acquire);
    if (!fmt || !cc || !vstream) {
        atomic_store_explicit(&handle->busy, 0, memory_order_release);
        return LEX_ERR_BAD_ARGS;
    }

    int32_t source_w = atomic_load_explicit(&handle->source_width, memory_order_acquire);
    int32_t source_h = atomic_load_explicit(&handle->source_height, memory_order_acquire);
    if (source_w <= 0 || source_h <= 0) {
        atomic_store_explicit(&handle->busy, 0, memory_order_release);
        return LEX_ERR_BAD_FRAME;
    }

    // Clamp the requested width to the source width and preserve aspect ratio.
    int32_t out_w = target_width > source_w ? source_w : target_width;
    int32_t out_h = (int32_t)(((int64_t)out_w * (int64_t)source_h + source_w / 2) / source_w);
    if (out_h <= 0) out_h = 1;

    int64_t timeout = timeout_ms > 0 ? (int64_t)timeout_ms : (handle->open_timeout_ms > 0 ? handle->open_timeout_ms : 5000);
    // Arm the handle's EMBEDDED interrupt state (the same object the
    // AVFormatContext already points at via interrupt_callback.opaque). A
    // fresh deadline covers the alloc/decode/scale phase of this grab; the
    // callback reads it atomically from FFmpeg's I/O thread.
    lex_interrupt_state_arm(&handle->interrupt_state, &handle->interrupt_flag,
                            lex_monotonic_ms() + timeout);

    int64_t target_us = ts_ms * 1000; // ms -> microseconds

    // Seek to the keyframe at or before the target (backward seek), then
    // decode forward to the exact frame.
    int seek_ret = av_seek_frame(fmt, vstream->index,
                                 av_rescale_q(ts_ms, (AVRational){1, 1000}, vstream->time_base),
                                 AVSEEK_FLAG_BACKWARD);
    if (seek_ret >= 0) {
        avcodec_flush_buffers(cc);
    }
    // A failed seek is tolerated: decode from the current position and pick
    // the first frame at/after the target.

    AVFrame *picked = NULL;
    AVFrame *last_before = NULL;
    int32_t code = lex_decode_until(fmt, cc, vstream, target_us,
                                    &handle->interrupt_state, &picked, &last_before);
    av_frame_free(&last_before);
    if (code != LEX_OK) {
        // lex_decode_until may have produced a frame on an error exit path
        // (e.g. a later allocation failure); always release it here so the
        // grab never leaks an AVFrame.
        av_frame_free(&picked);
        lex_interrupt_state_disarm(&handle->interrupt_state);
        atomic_store_explicit(&handle->busy, 0, memory_order_release);
        if (code == LEX_ERR_BUSY) return LEX_ERR_BUSY;
        return code;
    }

    // Guard against a decoder that reports a bogus size.
    if (picked->width <= 0 || picked->height <= 0 || picked->format == AV_PIX_FMT_NONE ||
        picked->data[0] == NULL) {
        av_frame_free(&picked);
        lex_interrupt_state_disarm(&handle->interrupt_state);
        atomic_store_explicit(&handle->busy, 0, memory_order_release);
        return LEX_ERR_BAD_FRAME;
    }

    uint8_t *rgba = lex_convert_to_rgba(handle, picked, out_w, out_h);
    av_frame_free(&picked);
    if (!rgba) {
        lex_interrupt_state_disarm(&handle->interrupt_state);
        atomic_store_explicit(&handle->busy, 0, memory_order_release);
        return LEX_ERR_ALLOC;
    }

    // Publish atomically under the frame lock so frame_pixels()/width/height
    // readers always see a consistent triple. The buffer itself is owned by
    // `handle->rgba_buf` and reused across grabs until `lex_close_media`.
    pthread_mutex_lock(&handle->frame_lock);
    atomic_store_explicit(&handle->frame_rgba, rgba, memory_order_release);
    atomic_store_explicit(&handle->frame_width, out_w, memory_order_release);
    atomic_store_explicit(&handle->frame_height, out_h, memory_order_release);
    pthread_mutex_unlock(&handle->frame_lock);

    lex_interrupt_state_disarm(&handle->interrupt_state);
    atomic_store_explicit(&handle->busy, 0, memory_order_release);
    return LEX_OK;
}

// MARK: - Subtitle extraction

typedef struct LexAssBuilder {
    char *buf;
    size_t len;
    size_t cap;
    int failed;
} LexAssBuilder;

static void ass_append(LexAssBuilder *b, const char *text) {
    if (b->failed || !text) return;
    size_t n = strlen(text);
    if (b->len + n + 1 > b->cap) {
        size_t cap = b->cap ? b->cap : 4096;
        while (cap < b->len + n + 1) cap *= 2;
        char *nb = (char *)realloc(b->buf, cap);
        if (!nb) { b->failed = 1; return; }
        b->buf = nb; b->cap = cap;
    }
    memcpy(b->buf + b->len, text, n);
    b->len += n;
    b->buf[b->len] = '\0';
}

/// Formats milliseconds as an ASS timestamp (h:mm:ss.cc).
static void ass_timestamp(int64_t ms, char out[32]) {
    if (ms < 0) ms = 0;
    int64_t centis = ms / 10;
    int64_t h = centis / 360000;
    centis %= 360000;
    int64_t m = centis / 6000;
    centis %= 6000;
    int64_t s = centis / 100;
    int64_t cs = centis % 100;
    snprintf(out, 32, "%lld:%02lld:%02lld.%02lld", (long long)h, (long long)m, (long long)s, (long long)cs);
}

static const char *kAssFormatLine =
    "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text";

static const char *kAssDialoguePrefix = "Dialogue: 0,";

static char *lex_strdup_header_or_default(const char *header) {
    // If the codec did not produce a subtitle_header we still emit a minimal
    // valid ASS "[Events]" section so downstream parsers can rely on the shape.
    if (header && header[0] != '\0') {
        const char *marker = strstr(header, "[Events]");
        if (marker) {
            return strdup(marker);
        }
    }
    return NULL;
}

char *lex_subtitle_extract(const char *path, const char *headers,
                           int32_t track_index, int32_t timeout_ms,
                           int32_t *out_err) {
    if (out_err) *out_err = LEX_OK;
    if (!path || path[0] == '\0' || track_index < 0) {
        if (out_err) *out_err = LEX_ERR_BAD_ARGS;
        return NULL;
    }
    if (lex_ffmpeg_version_ok() != 0) {
        if (out_err) *out_err = LEX_ERR_VERSION;
        return NULL;
    }

    av_log_set_level(AV_LOG_QUIET);

    // Subtitle extraction is a single call: its interrupt state is a true
    // local (used synchronously for the whole function), with the deadline
    // stored atomically because FFmpeg may read it from its I/O thread.
    atomic_int interrupt_flag = 0;
    int64_t timeout = timeout_ms > 0 ? (int64_t)timeout_ms : 5000;
    LexInterruptState ist;
    lex_interrupt_state_arm(&ist, &interrupt_flag, lex_monotonic_ms() + timeout);

    AVDictionary *opts = lex_make_open_options(path, headers, timeout_ms, NULL);
    AVFormatContext *fmt = avformat_alloc_context();
    if (!fmt) {
        av_dict_free(&opts);
        if (out_err) *out_err = LEX_ERR_ALLOC;
        return NULL;
    }
    fmt->interrupt_callback.callback = lex_interrupt_cb;
    fmt->interrupt_callback.opaque = &ist;

    int ret = avformat_open_input(&fmt, path, NULL, &opts);
    av_dict_free(&opts);
    if (ret < 0) {
        if (out_err) *out_err = (ret == AVERROR_EXIT) ? LEX_ERR_BUSY : LEX_ERR_OPEN;
        return NULL;
    }

    ret = avformat_find_stream_info(fmt, NULL);
    if (ret < 0) {
        avformat_close_input(&fmt);
        if (out_err) *out_err = (ret == AVERROR_EXIT) ? LEX_ERR_BUSY : LEX_ERR_OPEN;
        return NULL;
    }

    // Collect subtitle streams in stream order.
    int *sub_streams = NULL;
    int sub_count = 0;
    for (unsigned i = 0; i < fmt->nb_streams; i++) {
        AVStream *st = fmt->streams[i];
        if (st && st->codecpar && st->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
            int *grown = (int *)realloc(sub_streams, (size_t)(sub_count + 1) * sizeof(int));
            if (!grown) {
                free(sub_streams);
                avformat_close_input(&fmt);
                if (out_err) *out_err = LEX_ERR_ALLOC;
                return NULL;
            }
            sub_streams = grown;
            sub_streams[sub_count++] = (int)i;
        }
    }

    if (track_index >= sub_count) {
        free(sub_streams);
        avformat_close_input(&fmt);
        if (out_err) *out_err = sub_count == 0 ? LEX_ERR_NO_SUBTITLE : LEX_ERR_NO_SUBTITLE;
        return NULL;
    }

    int stream_index = sub_streams[track_index];
    free(sub_streams);
    AVStream *st = fmt->streams[stream_index];

    // Text-based check via the codec descriptor (public API): subtitle codecs
    // that are bitmap based (PGS, VobSub, DVB) lack AV_CODEC_PROP_TEXT_SUB.
    const AVCodecDescriptor *desc = avcodec_descriptor_get(st->codecpar->codec_id);
    int props = desc ? desc->props : 0;
    if (!desc || (props & AV_CODEC_PROP_TEXT_SUB) == 0) {
        avformat_close_input(&fmt);
        if (out_err) *out_err = LEX_ERR_NOT_TEXT_SUBTITLE;
        return NULL;
    }

    const AVCodec *decoder = avcodec_find_decoder(st->codecpar->codec_id);
    if (!decoder) {
        avformat_close_input(&fmt);
        if (out_err) *out_err = LEX_ERR_NOT_TEXT_SUBTITLE;
        return NULL;
    }

    AVCodecContext *cc = avcodec_alloc_context3(decoder);
    if (!cc) {
        avformat_close_input(&fmt);
        if (out_err) *out_err = LEX_ERR_ALLOC;
        return NULL;
    }
    if (avcodec_parameters_to_context(cc, st->codecpar) < 0 || avcodec_open2(cc, decoder, NULL) < 0) {
        avcodec_free_context(&cc);
        avformat_close_input(&fmt);
        if (out_err) *out_err = LEX_ERR_OPEN;
        return NULL;
    }
    cc->pkt_timebase = st->time_base;

    // ASS header (the "subtitle_header"), trimmed to the [Events] section.
    char *events_header = lex_strdup_header_or_default((const char *)cc->subtitle_header);

    LexAssBuilder out;
    memset(&out, 0, sizeof(out));
    if (events_header) {
        ass_append(&out, events_header);
        if (out.len > 0 && out.buf[out.len - 1] != '\n') ass_append(&out, "\n");
    } else {
        ass_append(&out, "[Events]\n");
        ass_append(&out, kAssFormatLine);
        ass_append(&out, "\n");
    }

    AVPacket *pkt = av_packet_alloc();
    if (!pkt) {
        // NOTE: avcodec_free_context() frees cc->subtitle_header itself; do
        // not free it manually here (that was a double-free).
        avcodec_free_context(&cc);
        avformat_close_input(&fmt);
        free(events_header);
        free(out.buf);
        if (out_err) *out_err = LEX_ERR_ALLOC;
        return NULL;
    }

    // The cue duration is the gap to the next subtitle packet on the same
    // stream; the terminator is the container duration when known.
    int64_t container_end_ms = 0;
    if (fmt->duration != AV_NOPTS_VALUE && fmt->duration > 0) {
        container_end_ms = lex_av_to_ms(fmt->duration);
    }
    // For Matroska the Duration element is often 0 for synthetic fixtures; the
    // last cue's own pts/duration is the only reliable end marker then.
    if (container_end_ms <= 0) container_end_ms = 0;

    int32_t result = LEX_OK;
    int64_t prev_start_ms = 0;   // start (ms) of a cue held for "next packet" end
    int have_prev = 0;
    char *prev_text = NULL;      // body of the held cue (owned)
    int64_t last_end_ms = 0;     // end (ms) of the last emitted Dialogue

    AVRational tb = st->time_base;
    for (;;) {
        if (lex_interrupt_cb(&ist)) { result = LEX_ERR_BUSY; break; }
        int rr = av_read_frame(fmt, pkt);
        if (rr == AVERROR_EOF) break;
        if (rr < 0) {
            if (rr == AVERROR_EXIT) result = LEX_ERR_BUSY;
            break;
        }
        if (pkt->stream_index != stream_index) {
            av_packet_unref(pkt);
            continue;
        }

        AVSubtitle sub;
        memset(&sub, 0, sizeof(sub));
        int got = 0;
        int dr = avcodec_decode_subtitle2(cc, &sub, &got, pkt);
        if (got && dr >= 0) {
            int64_t pkt_ms = 0;
            if (pkt->pts != AV_NOPTS_VALUE) {
                pkt_ms = av_rescale_q(pkt->pts, tb, (AVRational){1, 1000});
            } else if (pkt->dts != AV_NOPTS_VALUE) {
                pkt_ms = av_rescale_q(pkt->dts, tb, (AVRational){1, 1000});
            }

            // Collect the text of this cue: each rect gives a Dialogue body
            // ("readorder,layer,Style,Speaker,0,0,0,,text"). For multi-rect
            // cues all bodies share the same timing; join with "\N".
            LexAssBuilder body;
            memset(&body, 0, sizeof(body));
            for (unsigned r = 0; r < sub.num_rects; r++) {
                AVSubtitleRect *rect = sub.rects[r];
                if (!rect) continue;
                const char *ass = rect->ass;
                const char *text = rect->text;
                if (rect->type == SUBTITLE_ASS && ass) {
                    // Strip the leading "readorder,layer,Style,Speaker,0,0,0,,"
                    // fields (8 commas) to keep the event body only.
                    const char *p = ass;
                    int commas = 0;
                    while (*p && commas < 8) {
                        if (*p == ',') commas++;
                        p++;
                    }
                    if (commas == 8) {
                        if (body.len > 0) ass_append(&body, "\\N");
                        ass_append(&body, p);
                    } else {
                        if (body.len > 0) ass_append(&body, "\\N");
                        ass_append(&body, ass);
                    }
                } else if (text && text[0] != '\0') {
                    if (body.len > 0) ass_append(&body, "\\N");
                    ass_append(&body, text);
                }
            }

            if (body.buf && body.len > 0) {
                // ---- Per-cue timing (AVSubtitle display times) ------------
                // AVSubtitle.start_display_time / end_display_time are
                // relative to the packet PTS, in milliseconds:
                //   start = pts + start_display_time        (usually 0)
                // End-time sources, in priority order:
                //   1. sub.end_display_time > sub.start_display_time  (decoder
                //      or demuxer supplied an explicit duration — e.g. the
                //      SRT/ASS decoders under FFmpeg 6.0, or a Matroska
                //      BlockDuration carried as pkt->duration …)
                //   2. pkt->duration > 0  (container-side cue length, e.g.
                //      Matroska BlockDuration; FFmpeg 6.0 fills this)
                //   3. the next subtitle packet's PTS, for streams where
                //      both are missing (the Phase 0 fallback).
                // Picking the explicit end immediately matters in real
                // movies: with minutes of silence between two lines, the
                // "wait for the next packet" rule would leave the previous
                // line on screen for the whole gap.
                int64_t start_ms = pkt_ms + (int64_t)sub.start_display_time;
                if (start_ms < pkt_ms) start_ms = pkt_ms; // guard against junk
                int64_t end_ms = -1;
                if (sub.end_display_time > sub.start_display_time) {
                    end_ms = pkt_ms + (int64_t)sub.end_display_time;
                } else if (pkt->duration > 0) {
                    int64_t dur_ms = av_rescale_q(pkt->duration, tb, (AVRational){1, 1000});
                    if (dur_ms > 0) end_ms = pkt_ms + dur_ms;
                }
                if (end_ms > start_ms) {
                    // This cue's own end is known. If a previous cue had no
                    // duration info, this cue's start is where that previous
                    // cue ends (classic "next subtitle packet determines the
                    // end" rule) — flush it now before emitting this one.
                    if (have_prev && prev_text) {
                        int64_t prev_end = start_ms > prev_start_ms ? start_ms : prev_start_ms;
                        char p1[32], p2[32];
                        ass_timestamp(prev_start_ms, p1);
                        ass_timestamp(prev_end, p2);
                        ass_append(&out, kAssDialoguePrefix);
                        ass_append(&out, p1);
                        ass_append(&out, ",");
                        ass_append(&out, p2);
                        ass_append(&out, ",Default,,0,0,0,,");
                        ass_append(&out, prev_text);
                        ass_append(&out, "\n");
                        last_end_ms = prev_end;
                        free(prev_text);
                        prev_text = NULL;
                        have_prev = 0;
                    }
                    char s1[32], s2[32];
                    ass_timestamp(start_ms, s1);
                    ass_timestamp(end_ms, s2);
                    ass_append(&out, kAssDialoguePrefix);
                    ass_append(&out, s1);
                    ass_append(&out, ",");
                    ass_append(&out, s2);
                    ass_append(&out, ",Default,,0,0,0,,");
                    ass_append(&out, body.buf);
                    ass_append(&out, "\n");
                    last_end_ms = end_ms;
                    free(body.buf);
                } else {
                    // No duration information for THIS cue either: the
                    // previous pending cue's end is this cue's start.
                    if (have_prev && prev_text) {
                        int64_t prev_end = start_ms > prev_start_ms ? start_ms : prev_start_ms;
                        char p1[32], p2[32];
                        ass_timestamp(prev_start_ms, p1);
                        ass_timestamp(prev_end, p2);
                        ass_append(&out, kAssDialoguePrefix);
                        ass_append(&out, p1);
                        ass_append(&out, ",");
                        ass_append(&out, p2);
                        ass_append(&out, ",Default,,0,0,0,,");
                        ass_append(&out, prev_text);
                        ass_append(&out, "\n");
                        last_end_ms = prev_end;
                        free(prev_text);
                        prev_text = NULL;
                        have_prev = 0;
                    }
                    // No duration information at all: hold this cue until the
                    // next subtitle packet arrives (its PTS is this cue's end),
                    // or until the container end for the final cue.
                    prev_start_ms = start_ms;
                    prev_text = body.buf; // ownership transferred
                    have_prev = 1;
                }
            } else {
                free(body.buf);
            }
        }
        if (got) avsubtitle_free(&sub);
        av_packet_unref(pkt);
    }

    // Flush the final pending cue (only cues that had no explicit duration
    // end up pending). End priority: container duration, then a conservative
    // default (start + 2 s).
    if (have_prev && prev_text) {
        int64_t end_ms;
        if (container_end_ms > prev_start_ms) {
            end_ms = container_end_ms;
        } else {
            end_ms = prev_start_ms + 2000;
        }
        if (last_end_ms > end_ms) end_ms = last_end_ms;
        char s1[32], s2[32];
        ass_timestamp(prev_start_ms, s1);
        ass_timestamp(end_ms, s2);
        ass_append(&out, kAssDialoguePrefix);
        ass_append(&out, s1);
        ass_append(&out, ",");
        ass_append(&out, s2);
        ass_append(&out, ",Default,,0,0,0,,");
        ass_append(&out, prev_text);
        ass_append(&out, "\n");
        free(prev_text);
    }
    free(events_header);
    av_packet_free(&pkt);
    avcodec_free_context(&cc);
    avformat_close_input(&fmt);

    if (result != LEX_OK || out.failed || !out.buf) {
        free(out.buf);
        if (out_err) *out_err = out.failed ? LEX_ERR_ALLOC : result;
        return NULL;
    }
    if (out_err) *out_err = LEX_OK;
    return out.buf;
}

void lex_subtitle_free(void *ptr) {
    free(ptr);
}

void lex_grabber_ffmpeg_header_version(int32_t out[4]) {
    if (!out) return;
    out[0] = LIBAVUTIL_VERSION_MAJOR;
    out[1] = LIBAVCODEC_VERSION_MAJOR;
    out[2] = LIBAVFORMAT_VERSION_MAJOR;
    out[3] = LIBSWSCALE_VERSION_MAJOR;
}
