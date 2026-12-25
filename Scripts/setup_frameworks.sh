#!/bin/bash
#
# setup_frameworks.sh — Lexinema standalone dependency setup
#
# Idempotently ensures everything LexinemaKit and the Xcode app need is in place:
#
#   1. All 18 universal (arm64 + x86_64) XCFrameworks (libmpv + FFmpeg 6.0 +
#      uchardet + transitive deps) -> Vendor/Frameworks/
#      (vendored binaries, gitignored; restored on demand).
#      Resolution order when any XCFramework is missing:
#        a) $LEXINEMA_FRAMEWORKS_SRC (if set and exists)
#        b) local ~/.pub-cache copy of media_kit_libs_macos_video-1.1.4 (if present)
#        c) download media-kit/libmpv-darwin-build v0.6.0 tarball with SHA-256 check
#   2. Verifies every XCFramework binary contains both x86_64 and arm64 via
#      `lipo -info` and creates relative sibling symlinks inside the Avformat,
#      Mpv, and Uchardet slice directories for `swift test`.
#   3. Verifies the committed libmpv C headers (client.h / render.h / render_gl.h /
#      stream_cb.h) and module.modulemap in CLibMPV (copies from
#      $LEXINEMA_MPV_HEADERS_SRC only if explicitly set).
#   4. Verifies the FFmpeg 6.0 public header closure pinned for
#      CLexinemaFrameGrabber matches VENDOR_FFMPEG_HEADERS.sha256.
#
# Usage:
#   ./Scripts/setup_frameworks.sh
#
# Environment overrides:
#   LEXINEMA_FRAMEWORKS_SRC   Source directory containing the *.xcframework bundles.
#   LEXINEMA_MPV_HEADERS_SRC  Optional directory to refresh client.h/render.h/...
#
# The script is safe to run repeatedly and exits non-zero on any failure.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

PUB_CACHE_FRAMEWORKS="${HOME}/.pub-cache/hosted/pub.dev/media_kit_libs_macos_video-1.1.4/macos/Frameworks"
FRAMEWORKS_DEST="${ROOT_DIR}/Vendor/Frameworks"
CACHE_DIR="${ROOT_DIR}/Vendor/.cache"
TARBALL_URL="https://github.com/media-kit/libmpv-darwin-build/releases/download/v0.6.0/libmpv-xcframeworks_v0.6.0_macos-universal-video-default.tar.gz"
TARBALL_PATH="${CACHE_DIR}/libmpv-xcframeworks-v0.6.0-macos-universal.tar.gz"
TARBALL_SHA256="84d2ad98e046e82c6dc34d8547d76c2afeaee89c0f53032773be8985c95536d6"

MPV_HEADERS_DEST="${ROOT_DIR}/Packages/LexinemaKit/Sources/CLibMPV/include/mpv"
FFMPEG_INCLUDE_DIR="${ROOT_DIR}/Packages/LexinemaKit/Sources/CLexinemaFrameGrabber/vendor_ffmpeg6_include"

# 18 Universal XCFrameworks (libmpv + FFmpeg 6.0 + uchardet + transitive deps).
FRAMEWORKS=(
  Ass Avcodec Avfilter Avformat Avutil Dav1d Freetype Fribidi Harfbuzz
  Mbedcrypto Mbedtls Mbedx509 Mpv Png16 Swresample Swscale Uchardet Xml2
)

# libmpv C headers committed inside the CLibMPV target.
MPV_HEADERS=(client.h render.h render_gl.h stream_cb.h)

say()  { printf '[setup_frameworks] %s\n' "$*"; }
fail() { printf '[setup_frameworks] ERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- preflight

if ! command -v lipo >/dev/null 2>&1; then
  fail "lipo not found (install Xcode Command Line Tools)"
fi
if ! command -v shasum >/dev/null 2>&1; then
  fail "shasum not found"
fi

is_framework_present() {
  local name="$1"
  local dest="${FRAMEWORKS_DEST}/${name}.xcframework"
  [[ -f "${dest}/Info.plist" && -f "${dest}/macos-arm64_x86_64/${name}.framework/${name}" ]]
}

copy_missing_from_dir() {
  local src_dir="$1"
  for name in "${FRAMEWORKS[@]}"; do
    if is_framework_present "${name}"; then
      say "ok         ${name}.xcframework (already present)"
      continue
    fi
    local src="${src_dir}/${name}.xcframework"
    local dest="${FRAMEWORKS_DEST}/${name}.xcframework"
    [[ -d "${src}" ]] || fail "missing source xcframework: ${src}"
    rm -rf "${dest}"
    ditto "${src}" "${dest}"
    say "copied     ${name}.xcframework"
  done
}

download_and_extract_frameworks() {
  if ! command -v curl >/dev/null 2>&1; then
    fail "curl not found (required to download XCFrameworks)"
  fi
  mkdir -p "${CACHE_DIR}" "${FRAMEWORKS_DEST}"

  if [[ -f "${TARBALL_PATH}" ]]; then
    local existing_sha
    existing_sha="$(shasum -a 256 "${TARBALL_PATH}" | awk '{print $1}')"
    if [[ "${existing_sha}" != "${TARBALL_SHA256}" ]]; then
      say "cached tarball sha256 mismatch; re-downloading"
      rm -f "${TARBALL_PATH}"
    fi
  fi

  if [[ ! -f "${TARBALL_PATH}" ]]; then
    say "downloading ${TARBALL_URL}"
    curl -fSL --retry 3 -o "${TARBALL_PATH}" "${TARBALL_URL}" \
      || fail "failed to download XCFramework archive from ${TARBALL_URL}"
  fi

  local actual_sha
  actual_sha="$(shasum -a 256 "${TARBALL_PATH}" | awk '{print $1}')"
  [[ "${actual_sha}" == "${TARBALL_SHA256}" ]] \
    || fail "sha256 mismatch for ${TARBALL_PATH}: expected ${TARBALL_SHA256}, got ${actual_sha}"

  say "verified   archive sha256 ok; extracting to ${FRAMEWORKS_DEST}"
  tar -xzf "${TARBALL_PATH}" --strip-components 1 -C "${FRAMEWORKS_DEST}"
}

verify_framework() {
  local name="$1"
  local dest="${FRAMEWORKS_DEST}/${name}.xcframework"
  local binary="${dest}/macos-arm64_x86_64/${name}.framework/${name}"

  [[ -f "${binary}" ]] || fail "${name}: binary missing at ${binary}"

  local info archs
  info="$(lipo -info "${binary}" 2>&1)" || fail "${name}: lipo -info failed: ${info}"
  archs="${info#*are: }"
  archs="${archs#*: }"
  case " ${archs} " in
    *" arm64 "*)
      case " ${archs} " in
        *" x86_64 "*) ;;
        *) fail "${name}: missing x86_64 in '${info}'" ;;
      esac
      ;;
    *) fail "${name}: missing arm64 in '${info}'" ;;
  esac
  say "universal  ${name}: ${archs}"
}

# ------------------------------------------------- 1. ensure XCFrameworks

mkdir -p "${FRAMEWORKS_DEST}"
say "dest:   ${FRAMEWORKS_DEST}"

missing_count=0
for name in "${FRAMEWORKS[@]}"; do
  if ! is_framework_present "${name}"; then
    missing_count=$((missing_count + 1))
  fi
done

if [[ "${missing_count}" -eq 0 ]]; then
  say "all 18 XCFrameworks already present; skipping copy/download"
else
  if [[ -n "${LEXINEMA_FRAMEWORKS_SRC:-}" ]]; then
    [[ -d "${LEXINEMA_FRAMEWORKS_SRC}" ]] \
      || fail "LEXINEMA_FRAMEWORKS_SRC not found: ${LEXINEMA_FRAMEWORKS_SRC}"
    say "source: ${LEXINEMA_FRAMEWORKS_SRC}"
    copy_missing_from_dir "${LEXINEMA_FRAMEWORKS_SRC}"
  elif [[ -d "${PUB_CACHE_FRAMEWORKS}" ]]; then
    say "source: ${PUB_CACHE_FRAMEWORKS}"
    copy_missing_from_dir "${PUB_CACHE_FRAMEWORKS}"
  else
    download_and_extract_frameworks
  fi
fi

for name in "${FRAMEWORKS[@]}"; do
  verify_framework "${name}"
done

# Flat framework layout for `swift test` / `swift run`.
#
# SwiftPM cannot declare an XCFramework binary target for an external
# dependency, so the package links each xcframework's `macos-arm64_x86_64`
# slice directly with `-F` and (when LEXINEMA_VENDOR_RPATH=1) adds the slice
# directory as an `-rpath`. Nested dependencies of a framework (e.g.
# `Avformat` -> `@rpath/Swresample.framework`) are resolved by dyld from that
# slice directory. These relative symlinks keep all 18 frameworks resolvable
# inside Vendor/Frameworks/ without touching the Xcode app bundle.
for host in Avformat Mpv Uchardet; do
  slice_dir="${FRAMEWORKS_DEST}/${host}.xcframework/macos-arm64_x86_64"
  [[ -d "${slice_dir}" ]] || fail "${host}: slice dir missing: ${slice_dir}"
  for name in "${FRAMEWORKS[@]}"; do
    [[ "${name}" == "${host}" ]] && continue
    link="${slice_dir}/${name}.framework"
    target="../../${name}.xcframework/macos-arm64_x86_64/${name}.framework"
    if [[ -L "${link}" && "$(readlink "${link}")" == "${target}" ]]; then
      continue
    fi
    ln -sfn "${target}" "${link}"
    say "linked     ${host} slice -> ${name}.framework"
  done
done

# ------------------------------------------------- 2. verify/sync libmpv headers

mkdir -p "${MPV_HEADERS_DEST}"
if [[ -n "${LEXINEMA_MPV_HEADERS_SRC:-}" ]]; then
  [[ -d "${LEXINEMA_MPV_HEADERS_SRC}" ]] \
    || fail "LEXINEMA_MPV_HEADERS_SRC not found: ${LEXINEMA_MPV_HEADERS_SRC}"
  for header in "${MPV_HEADERS[@]}"; do
    src="${LEXINEMA_MPV_HEADERS_SRC}/${header}"
    dest="${MPV_HEADERS_DEST}/${header}"
    [[ -f "${src}" ]] || fail "missing mpv header in override source: ${src}"
    if [[ -f "${dest}" ]] && cmp -s "${src}" "${dest}"; then
      say "ok         mpv/${header}"
    else
      ditto "${src}" "${dest}"
      say "copied     mpv/${header}"
    fi
  done
else
  for header in "${MPV_HEADERS[@]}"; do
    dest="${MPV_HEADERS_DEST}/${header}"
    [[ -f "${dest}" ]] || fail "missing committed mpv header: ${dest} (set LEXINEMA_MPV_HEADERS_SRC to restore)"
    say "ok         mpv/${header}"
  done
fi

[[ -f "${MPV_HEADERS_DEST}/../module.modulemap" ]] || fail "CLibMPV module.modulemap missing"
say "ok         CLibMPV module.modulemap"

# ------------------------------------------------- 3. verify FFmpeg 6.0 headers

[[ -d "${FFMPEG_INCLUDE_DIR}" ]] || fail "FFmpeg include dir missing: ${FFMPEG_INCLUDE_DIR}"

for header in \
  libavformat/avformat.h libavcodec/avcodec.h libswscale/swscale.h \
  libavutil/avutil.h libavutil/avconfig.h libavutil/imgutils.h; do
  [[ -f "${FFMPEG_INCLUDE_DIR}/${header}" ]] || fail "FFmpeg header missing: ${header}"
done

manifest="${FFMPEG_INCLUDE_DIR}/VENDOR_FFMPEG_HEADERS.sha256"
if [[ -f "${manifest}" ]]; then
  ( cd "${FFMPEG_INCLUDE_DIR}" && shasum -a 256 -c VENDOR_FFMPEG_HEADERS.sha256 >/dev/null ) \
    || fail "FFmpeg 6.0 vendored headers do not match VENDOR_FFMPEG_HEADERS.sha256"
  say "verified   FFmpeg 6.0 header closure ($(wc -l < "${manifest}" | tr -d ' ') files, sha256 ok)"
else
  fail "missing ${manifest}"
fi

say "Done. 18 universal XCFrameworks + mpv headers + FFmpeg 6.0 headers are in place."
