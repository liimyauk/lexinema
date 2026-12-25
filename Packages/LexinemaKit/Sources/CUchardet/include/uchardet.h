/*
 * uchardet.h — character encoding detection API (uchardet 0.0.x ABI).
 *
 * The Uchardet.xcframework shipped by media_kit_libs_macos_video 1.1.4 was
 * built from uchardet without its headers. This is a hand-written declaration
 * matching the exported C symbols (uchardet_new / uchardet_handle_data /
 * uchardet_data_end / uchardet_get_charset / uchardet_delete / uchardet_reset)
 * and the upstream uchardet.h prototypes. The handle typedef is an opaque
 * pointer (like uchardet's own C++ `uchardet_t` usage), so Swift imports it as
 * an optional pointer and callers can hold it without dereferencing.
 */
#ifndef UCHARDET_H_
#define UCHARDET_H_

#ifdef __cplusplus
extern "C" {
#endif

/** Opaque detector handle (pointer to the internal struct; never dereferenced). */
typedef struct uchardet_handle_s *uchardet_t;

/** Allocates a new detector. Returns NULL on failure. Release with uchardet_delete. */
uchardet_t uchardet_new(void);

/** Frees a detector. NULL is a no-op. */
void uchardet_delete(uchardet_t handle);

/**
 * Feeds `len` bytes of data to the detector.
 * @return 0 on success, non-zero on error.
 */
int uchardet_handle_data(uchardet_t handle, const char *data, unsigned int len);

/** Signals the end of input so the detector can finish its analysis. */
void uchardet_data_end(uchardet_t handle);

/** Resets the detector for reuse on another buffer. */
void uchardet_reset(uchardet_t handle);

/**
 * Returns the detected character set name (an IANA name such as "UTF-8",
 * "GB18030", "windows-1252") or "" when no encoding was detected.
 * The pointer is owned by the detector and valid until the next
 * uchardet_reset/uchardet_delete.
 */
const char *uchardet_get_charset(uchardet_t handle);

#ifdef __cplusplus
}
#endif

#endif /* UCHARDET_H_ */
