#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only OR GPL-3.0-only WITH Qt-GPL-exception-1.0
# Stage 1: Build and verify xgc-qt515-runtime & xgc-qt515-dev inside a pinned Focal/Noble Docker builder.
# Fetches & SHA-256 verifies Qt 5.15.19 tarballs on host, layers locked Qt dev headers via
# ci/Dockerfile, then compiles, packages (real dpkg-shlibdeps + embedded verified CCS),
# verifies strictly, and emits prebuilt runtime smoke binary strictly OFFLINE (--network none).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

IMAGE=""
DISTRO=""
ARCH="amd64"
VERSION=""
BASE_VERSION=""
OUTPUT_DIR=""
WORK_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --image) IMAGE="$2"; shift 2 ;;
    --distro) DISTRO="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --base-version) BASE_VERSION="$2"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    --work-dir) WORK_DIR="$2"; shift 2 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; exit 2 ;;
  esac
done

[[ -n "${IMAGE}" && -n "${DISTRO}" && -n "${VERSION}" && -n "${OUTPUT_DIR}" ]] || {
  echo "Usage: $(basename "$0") --image IMG --distro focal|noble --version VER --output-dir DIR [--arch amd64] [--base-version VER] [--work-dir DIR]" >&2
  exit 2
}
[[ -n "${BASE_VERSION}" ]] || BASE_VERSION="${VERSION%%~*}"
[[ -n "${WORK_DIR}" ]] || WORK_DIR="${RUNNER_TEMP:-/tmp}/xgc-qt515-${DISTRO}-${ARCH}"

mkdir -p "${OUTPUT_DIR}" "${WORK_DIR}/tarballs" "${WORK_DIR}/smoke-bin"

"${SCRIPT_DIR}/fetch-sources.sh" "${WORK_DIR}/tarballs"

BUILDER_TAG="xgc-qt515-builder:${DISTRO}-${ARCH}"
docker build \
  --platform "linux/${ARCH}" \
  --build-arg "BASE_IMAGE=${IMAGE}" \
  --build-arg "DISTRO=${DISTRO}" \
  -f "${REPO_ROOT}/ci/Dockerfile" \
  -t "${BUILDER_TAG}" \
  "${REPO_ROOT}"

docker run --rm --network none --platform "linux/${ARCH}" \
  -e DISTRO="${DISTRO}" \
  -e ARCH="${ARCH}" \
  -e VERSION="${VERSION}" \
  -e BASE_VERSION="${BASE_VERSION}" \
  -e QT_BUILD_JOBS="${QT_BUILD_JOBS:-$(nproc)}" \
  -e HOST_UID="$(id -u)" \
  -e HOST_GID="$(id -g)" \
  -v "${REPO_ROOT}:/repo:ro" \
  -v "${OUTPUT_DIR}:/out" \
  -v "${WORK_DIR}:/work" \
  "${BUILDER_TAG}" \
  bash -euo pipefail -c '
    trap "chown -R ${HOST_UID}:${HOST_GID} /out /work/smoke-bin" EXIT

    WORK_DIR=/work/build TARBALLS_DIR=/work/tarballs QT_PREFIX=/opt/xgc/toolchains/qt/5.15.19 \
      /repo/packaging/build-qt515.sh
    rm -rf /work/build/build-qtbase /work/build/build-qtsvg

    /repo/packaging/package-debs.sh \
      --staged-qt /opt/xgc/toolchains/qt/5.15.19 \
      --config-summary /work/build/config.summary \
      --tarballs-dir /work/tarballs \
      --qt-src-dir /work/build/src \
      --output-dir /out \
      --distro "${DISTRO}" \
      --arch "${ARCH}" \
      --version "${VERSION}" \
      --base-version "${BASE_VERSION}"

    rm -rf /work/build/src

    if [[ -x /repo/packaging/verify-qt515-debs.sh ]]; then
      /repo/packaging/verify-qt515-debs.sh /out "${ARCH}"
    fi

    if [[ -f /repo/cmake/XgcQt515Guard.cmake && -f /repo/tests/CMakeLists.txt ]]; then
      install -d /opt/xgc/toolchains/qt/5.15.19/lib/cmake/XgcQt515
      cp -a /repo/cmake/XgcQt515Guard.cmake /opt/xgc/toolchains/qt/5.15.19/lib/cmake/XgcQt515/XgcQt515Guard.cmake
      cmake -S /repo/tests -B /work/smoke-build -DCMAKE_BUILD_TYPE=Release
      cmake --build /work/smoke-build --parallel "${QT_BUILD_JOBS}"
      cp -a /work/smoke-build/qt515_tls_smoke /work/smoke-bin/qt515_tls_smoke
      rm -rf /work/smoke-build
    fi
    rm -rf /work/build
  '
