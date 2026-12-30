#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Stage 2b: Independent external SDK consumer verification in fresh unlayered xgc2-build-{focal,noble}-dev.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

DEV_IMAGE=""
DISTRO=""
ARCH="amd64"
VERSION=""
DEB_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dev-image) DEV_IMAGE="$2"; shift 2 ;;
    --distro) DISTRO="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --deb-dir) DEB_DIR="$2"; shift 2 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; exit 2 ;;
  esac
done

[[ -n "${DEV_IMAGE}" && -n "${DISTRO}" && -n "${VERSION}" && -n "${DEB_DIR}" ]] || {
  echo "Usage: $(basename "$0") --dev-image IMG --distro focal|noble --version VER --deb-dir DIR [--arch amd64]" >&2
  exit 2
}

docker run --rm --platform "linux/${ARCH}" \
  -e DEBIAN_FRONTEND=noninteractive \
  -e DISTRO="${DISTRO}" \
  -e ARCH="${ARCH}" \
  -e VERSION="${VERSION}" \
  -v "${REPO_ROOT}:/repo:ro" \
  -v "${DEB_DIR}:/debs:ro" \
  "${DEV_IMAGE}" \
  bash -euo pipefail -c '
    QT_PREFIX="/opt/xgc/toolchains/qt/5.15.19"
    rt_deb="/debs/xgc-qt515-runtime_${VERSION}_${ARCH}.deb"
    dev_deb="/debs/xgc-qt515-dev_${VERSION}_${ARCH}.deb"
    [[ -f "${rt_deb}" && -f "${dev_deb}" ]] || { echo "[FAIL] Missing runtime or dev deb in /debs" >&2; exit 1; }

    apt-get update
    apt-get install -y --no-install-recommends "${rt_deb}" "${dev_deb}"

    PKG_CONFIG_PATH="${QT_PREFIX}/lib/pkgconfig" \
      pkg-config --cflags --libs Qt5Core Qt5Gui Qt5Widgets Qt5Xml Qt5Svg Qt5Network Qt5Sql Qt5Test >/dev/null
    echo "[PASS] pkg-config resolution verified for Qt5Core/Gui/Widgets/Xml/Svg/Network/Sql/Test"

    cp -a /repo/tests/external_sdk_consumer /tmp/ext-src
    cmake -S /tmp/ext-src -B /tmp/ext-build -DCMAKE_BUILD_TYPE=Release
    cmake --build /tmp/ext-build --parallel "$(nproc)"

    expected_ssl="1.1."
    if [[ "${DISTRO}" == "noble" ]]; then expected_ssl="3."; fi
    if ! QT_QPA_PLATFORM=offscreen QT_DEBUG_PLUGINS=1 \
      /tmp/ext-build/external_sdk_probe --expected-ssl-prefix "${expected_ssl}" --dump-maps /tmp/ext.maps \
      > /tmp/ext.stdout 2> /tmp/ext-plugins.log; then
      echo "[FAIL] external_sdk_probe exited non-zero:" >&2
      cat /tmp/ext.stdout >&2 || true
      tail -n 100 /tmp/ext-plugins.log >&2 || true
      exit 1
    fi
    cat /tmp/ext.stdout

    bash /repo/tests/verify_single_qt_maps.sh \
      --mode maps \
      --maps-file /tmp/ext.maps \
      --expected-qt-prefix "${QT_PREFIX}"

    bash /repo/tests/verify_single_qt_maps.sh \
      --mode plugins \
      --log /tmp/ext-plugins.log \
      --expected-qt-prefix "${QT_PREFIX}"

    bash /repo/tests/run_guard_tests.sh \
      --guard "${QT_PREFIX}/lib/cmake/XgcQt515/XgcQt515Guard.cmake" \
      --out-json /tmp/guard.json

    echo "[SUMMARY] Stage 2b independent external SDK consumer verification PASSED (${DISTRO}/${ARCH}, version=${VERSION})"
  '
