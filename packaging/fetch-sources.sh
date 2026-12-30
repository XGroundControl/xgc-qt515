#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only OR GPL-3.0-only WITH Qt-GPL-exception-1.0
# Fetch unmodified upstream Qt 5.15.19 qtbase + qtsvg archives and fail closed on SHA-256 mismatch.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKSUMS_FILE="${SCRIPT_DIR}/checksums.sha256"
OUT_DIR="${1:-}"
QT_VERSION="5.15.19"

if [[ -z "${OUT_DIR}" ]]; then
  echo "Usage: $(basename "$0") <output-tarballs-dir>" >&2
  exit 2
fi

mkdir -p "${OUT_DIR}"

# Canonical upstream + live-verified official Qt MirrorBrain fallbacks
DEFAULT_BASES=(
  "https://download.qt.io/archive/qt/5.15/${QT_VERSION}/submodules"
  "https://mirrors.ocf.berkeley.edu/qt/archive/qt/5.15/${QT_VERSION}/submodules"
  "https://qt.mirror.constant.com/archive/qt/5.15/${QT_VERSION}/submodules"
  "https://ftp.fau.de/qtproject/archive/qt/5.15/${QT_VERSION}/submodules"
)
if [[ -n "${QT515_MIRROR_URLS:-}" ]]; then
  # shellcheck disable=SC2206
  BASES=(${QT515_MIRROR_URLS})
else
  BASES=("${DEFAULT_BASES[@]}")
fi

fetch_one() {
  local expected_sha="$1"
  local filename="$2"
  local dest="${OUT_DIR}/${filename}"

  if [[ -f "${dest}" ]]; then
    if printf "%s  %s\n" "${expected_sha}" "${dest}" | sha256sum --strict --check - >/dev/null 2>&1; then
      echo "[fetch-sources] Cached and verified: ${filename}"
      return 0
    fi
    echo "[fetch-sources] Removing corrupt cached archive: ${dest}" >&2
    rm -f "${dest}"
  fi

  local base url tmp
  tmp="${dest}.part.$$"
  trap 'rm -f "${tmp:-}"' RETURN

  for base in "${BASES[@]}"; do
    url="${base%/}/${filename}"
    echo "[fetch-sources] Downloading ${url}"
    if curl -fsSL --retry 3 --retry-delay 3 --connect-timeout 20 -o "${tmp}" "${url}"; then
      if printf "%s  %s\n" "${expected_sha}" "${tmp}" | sha256sum --strict --check - >/dev/null 2>&1; then
        mv -f "${tmp}" "${dest}"
        echo "[fetch-sources] Verified SHA-256 OK: ${filename}"
        return 0
      fi
      echo "[fetch-sources] WARNING: SHA-256 mismatch from ${url}, trying next mirror" >&2
      rm -f "${tmp}"
    fi
  done

  echo "ERROR: Failed to fetch SHA-256 verified ${filename} from all configured mirrors" >&2
  return 1
}

while read -r sha fname; do
  [[ -z "${sha}" || "${sha}" == \#* ]] && continue
  fetch_one "${sha}" "${fname}"
done < "${CHECKSUMS_FILE}"

(cd "${OUT_DIR}" && sha256sum --strict --check "${CHECKSUMS_FILE}")
echo "[fetch-sources] All upstream Qt ${QT_VERSION} archives verified."
