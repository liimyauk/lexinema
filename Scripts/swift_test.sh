#!/bin/bash
#
# swift_test.sh — run the LexinemaKit package tests with the vendored
# XCFrameworks resolvable through @rpath.
#
# SwiftPM has no binary-target support for external XCFrameworks, so the
# package links each framework slice with a build-time `-F` path. The slice's
# `-rpath` entry is only injected when LEXINEMA_VENDOR_RPATH=1 (see
# Package.swift), which keeps `xcodebuild` app binaries free of hard-coded
# build-machine paths. This script sets that variable for `swift test`.
#
# Usage:
#   Scripts/swift_test.sh [swift test arguments...]
#
# Equivalent manual invocation:
#   LEXINEMA_VENDOR_RPATH=1 swift test
#
# Requires Scripts/setup_frameworks.sh to have populated Vendor/Frameworks.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PACKAGE_DIR="${ROOT_DIR}/Packages/LexinemaKit"

if [[ ! -d "${ROOT_DIR}/Vendor/Frameworks/Mpv.xcframework" ]]; then
  echo "[swift_test] Vendor/Frameworks is missing — running Scripts/setup_frameworks.sh" >&2
  "${SCRIPT_DIR}/setup_frameworks.sh"
fi

cd "${PACKAGE_DIR}"
export LEXINEMA_VENDOR_RPATH=1
exec swift test "$@"
