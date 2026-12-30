#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only OR GPL-3.0-only WITH Qt-GPL-exception-1.0
# Build Qt 5.15.19 (qtbase + qtsvg ONLY, LGPL-3.0-only, zero qtwayland, zero ROS)
# into unified prefix /opt/xgc/toolchains/qt/5.15.19 (or staged INSTALL_ROOT).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QT_VERSION="5.15.19"
QT_PREFIX="${QT_PREFIX:-/opt/xgc/toolchains/qt/${QT_VERSION}}"
WORK_DIR="${WORK_DIR:-/tmp/xgc-qt515-build}"
TARBALLS_DIR="${TARBALLS_DIR:-${WORK_DIR}/tarballs}"
INSTALL_ROOT="${INSTALL_ROOT:-}"
JOBS="${QT_BUILD_JOBS:-$(nproc)}"
HARFBUZZ_MODE="${QT_HARFBUZZ_MODE:-system}"

verify_config_summary() {
  local summary="$1"
  [[ -f "${summary}" ]] || { echo "ERROR: Missing config.summary: ${summary}" >&2; return 1; }

  local -a required_patterns=(
    'Building shared libraries \.+ yes'
    'Using new DTAGS \.+ yes'
    'Qt directly linked to OpenSSL \.+ yes'
    'xkbcommon \.+ yes'
    'XCB Xlib \.+ yes'
    '^[[:space:]]*XCB:[[:space:]]*$'
    'Using system-provided xcb-xinput \.+ no'
    'XCB GLX \.+ yes'
    'Using system[- ]provided SQLite \.+ yes'
    'GTK\+ \.+ no'
    'CUPS \.+ no'
  )
  if [[ "${HARFBUZZ_MODE}" == "system" ]]; then
    required_patterns+=('Using system HarfBuzz \.+ yes')
  fi

  local pat
  for pat in "${required_patterns[@]}"; do
    if ! grep -Eq "${pat}" "${summary}"; then
      echo "ERROR: Expected real config.summary assertion failed (${pat}) in ${summary}" >&2
      return 1
    fi
  done
  echo "[build-qt515] config.summary verification PASSED (${summary})"
}

if [[ "${1:-}" == "--check-summary-only" ]]; then
  [[ -n "${2:-}" ]] || { echo "Usage: $(basename "$0") --check-summary-only <config.summary>" >&2; exit 2; }
  verify_config_summary "$2"
  exit 0
fi

mkdir -p "${WORK_DIR}/src" "${WORK_DIR}/build-qtbase" "${WORK_DIR}/build-qtsvg" "${TARBALLS_DIR}"

# 1. Fetch & verify official SHA-256 checksums (fail closed)
"${SCRIPT_DIR}/fetch-sources.sh" "${TARBALLS_DIR}"

QTBASE_TAR="${TARBALLS_DIR}/qtbase-everywhere-opensource-src-${QT_VERSION}.tar.xz"
QTSVG_TAR="${TARBALLS_DIR}/qtsvg-everywhere-opensource-src-${QT_VERSION}.tar.xz"
QTBASE_SRC="${WORK_DIR}/src/qtbase-everywhere-src-${QT_VERSION}"
QTSVG_SRC="${WORK_DIR}/src/qtsvg-everywhere-src-${QT_VERSION}"

if [[ ! -d "${QTBASE_SRC}" ]]; then
  echo "[build-qt515] Extracting qtbase ${QT_VERSION}"
  tar -xf "${QTBASE_TAR}" -C "${WORK_DIR}/src"
fi
if [[ ! -d "${QTSVG_SRC}" ]]; then
  echo "[build-qt515] Extracting qtsvg ${QT_VERSION}"
  tar -xf "${QTSVG_TAR}" -C "${WORK_DIR}/src"
fi

HARFBUZZ_FLAG="-system-harfbuzz"
if [[ "${HARFBUZZ_MODE}" == "qt" ]]; then
  HARFBUZZ_FLAG="-qt-harfbuzz"
fi

echo "[build-qt515] Configuring qtbase ${QT_VERSION} -> ${QT_PREFIX} (jobs=${JOBS}, harfbuzz=${HARFBUZZ_FLAG})"
(
  cd "${WORK_DIR}/build-qtbase"
  "${QTBASE_SRC}/configure" \
    -prefix "${QT_PREFIX}" \
    -opensource -confirm-license \
    -release \
    -shared \
    -opengl desktop \
    -xcb \
    -xcb-xlib \
    -bundled-xcb-xinput \
    -xkbcommon \
    -fontconfig \
    -system-freetype \
    "${HARFBUZZ_FLAG}" \
    -system-zlib \
    -system-libpng \
    -system-libjpeg \
    -system-pcre \
    -system-sqlite \
    -dbus-linked \
    -icu \
    -ssl \
    -openssl-linked \
    -no-sql-db2 \
    -no-sql-ibase \
    -no-sql-mysql \
    -no-sql-oci \
    -no-sql-odbc \
    -no-sql-psql \
    -no-sql-sqlite2 \
    -no-sql-tds \
    -no-feature-gssapi \
    -no-eglfs \
    -no-cups \
    -no-gtk \
    -nomake examples \
    -nomake tests \
    -no-pch

  verify_config_summary config.summary

  echo "[build-qt515] Building qtbase"
  make -j"${JOBS}"
  echo "[build-qt515] Installing qtbase"
  make install
  if [[ -n "${INSTALL_ROOT}" ]]; then
    make INSTALL_ROOT="${INSTALL_ROOT}" install
  fi
)

echo "[build-qt515] Building qtsvg ${QT_VERSION}"
(
  cd "${WORK_DIR}/build-qtsvg"
  "${QT_PREFIX}/bin/qmake" "${QTSVG_SRC}"
  make -j"${JOBS}"
  make install
  if [[ -n "${INSTALL_ROOT}" ]]; then
    make INSTALL_ROOT="${INSTALL_ROOT}" install
  fi
)

TARGET_PREFIX="${INSTALL_ROOT:+${INSTALL_ROOT}}${QT_PREFIX}"
cp -a "${WORK_DIR}/build-qtbase/config.summary" "${WORK_DIR}/config.summary"

INSTALLED_VER="$("${QT_PREFIX}/bin/qmake" -query QT_VERSION)"
if [[ "${INSTALLED_VER}" != "${QT_VERSION}" ]]; then
  echo "ERROR: Expected qmake QT_VERSION=${QT_VERSION}, got ${INSTALLED_VER}" >&2
  exit 1
fi

# Verify core XCB + XCB GLX plugins were actually built and have zero unresolved ldd entries
for plug in \
  "${TARGET_PREFIX}/plugins/platforms/libqxcb.so" \
  "${TARGET_PREFIX}/plugins/platforms/libqoffscreen.so" \
  "${TARGET_PREFIX}/plugins/xcbglintegrations/libqxcb-glx-integration.so" \
  "${TARGET_PREFIX}/plugins/imageformats/libqsvg.so"; do
  [[ -f "${plug}" ]] || { echo "ERROR: Required Qt plugin missing after build: ${plug}" >&2; exit 1; }
  if LD_LIBRARY_PATH="${TARGET_PREFIX}/lib" ldd "${plug}" | grep -q "not found"; then
    LD_LIBRARY_PATH="${TARGET_PREFIX}/lib" ldd "${plug}" >&2
    echo "ERROR: Unresolved shared library in built plugin: ${plug}" >&2
    exit 1
  fi
done

FORBIDDEN="$(find "${TARGET_PREFIX}/lib" "${TARGET_PREFIX}/plugins" \
  -iregex '.*\(Qt5Charts\|Qt5DataVisualization\|Qt5NetworkAuth\|Qt5VirtualKeyboard\|Qt5WebGL\|Qt5Quick3D\|Qt5Wayland\|libqwayland\).*' 2>/dev/null || true)"
if [[ -n "${FORBIDDEN}" ]]; then
  echo "ERROR: Forbidden GPLv3-only or Wayland artifacts found under ${TARGET_PREFIX}:" >&2
  printf '%s\n' "${FORBIDDEN}" >&2
  exit 1
fi

find "${TARGET_PREFIX}/lib" -maxdepth 1 -type f -name '*.prl' -exec \
  sed -i -E '/^QMAKE_PRL_BUILD_DIR[[:space:]]*=/d' {} +

LEAKS="$(grep -rnE '/tmp/|/workspace/|/work/|/github/workspace/|/home/' \
  "${TARGET_PREFIX}/lib/cmake" \
  "${TARGET_PREFIX}/lib/pkgconfig" \
  "${TARGET_PREFIX}/lib"/*.prl 2>/dev/null || true)"
if [[ -n "${LEAKS}" ]]; then
  echo "ERROR: Build-host path leaks remain under ${TARGET_PREFIX}:" >&2
  printf '%s\n' "${LEAKS}" | head -n 30 >&2
  exit 1
fi

echo "[build-qt515] Successfully built and verified Qt ${INSTALLED_VER} at ${TARGET_PREFIX}"
