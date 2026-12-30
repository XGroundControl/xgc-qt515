#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Repository compliance check for xgc-qt515 (zero network, zero apt-get).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
cd "${REPO_ROOT}"

fail() { echo "[FAIL] $*" >&2; exit 1; }

if [[ -f .xgc2/product.yml && -f .xgc2/release.yml ]]; then
  fail "Both .xgc2/product.yml and .xgc2/release.yml exist simultaneously (breaks collect-products.py)"
fi
if [[ -f .xgc2/product.yml ]]; then
  META_FILE=".xgc2/product.yml"
elif [[ -f .xgc2/release.yml ]]; then
  META_FILE=".xgc2/release.yml"
else
  fail "Missing .xgc2/release.yml (private) or .xgc2/product.yml (public)"
fi

for f in \
  .xgc2/scripts/xgc2_artifact_manifest.py \
  LICENSE \
  NOTICE \
  THIRD_PARTY_NOTICES.md \
  licenses/COPYING.LGPL3 \
  licenses/COPYING.GPL3 \
  licenses/Qt-GPL-exception-1.0.txt \
  licenses/LicenseRef-XGC-NonCommercial-1.0.txt \
  cmake/XgcQt515Guard.cmake \
  contracts/index.json \
  ci/Dockerfile \
  ci/apt-host-focal.txt \
  ci/apt-host-noble.txt \
  packaging/checksums.sha256 \
  packaging/fetch-sources.sh \
  packaging/build-qt515.sh \
  packaging/package-debs.sh \
  packaging/build-debs-in-docker.sh \
  packaging/collect-qt-third-party-notices.py \
  packaging/verify-qt515-debs.sh \
  packaging/verify-clean-runtime-in-docker.sh \
  packaging/verify-external-sdk-in-docker.sh \
  packaging/debian/xgc-qt515-runtime.control.in \
  packaging/debian/xgc-qt515-dev.control.in \
  packaging/debian/copyright.in \
  tests/CMakeLists.txt \
  tests/tls_smoke.cpp \
  tests/run_guard_tests.sh \
  tests/verify_lgplv3_swap.sh \
  tests/verify_single_qt_maps.sh \
  tests/external_sdk_consumer/CMakeLists.txt \
  tests/external_sdk_consumer/main.cpp \
  tests/external_sdk_consumer/probe_widget.hpp \
  tests/external_sdk_consumer/probe_panel.ui \
  tests/external_sdk_consumer/probe_assets.qrc \
  tests/external_sdk_consumer/badge.svg; do
  [[ -f "${f}" ]] || fail "Missing required file: ${f}"
done

grep -q "LicenseRef-XGC-NonCommercial-1.0" LICENSE || fail "LICENSE missing LicenseRef-XGC-NonCommercial-1.0"
grep -q "Qt-GPL-exception-1.0" LICENSE || fail "LICENSE missing Qt-GPL-exception-1.0 boundary"
grep -q "XGC Noncommercial Research and Education License 1.0" licenses/LicenseRef-XGC-NonCommercial-1.0.txt || fail "Invalid LicenseRef text"
grep -q "The Qt Company GPL Exception 1.0" licenses/Qt-GPL-exception-1.0.txt || fail "Invalid Qt-GPL-exception-1.0 text"

if grep -rn "SPDX-License-Identifier:[[:space:]]*BSD-3-Clause" . --exclude-dir=.git >/dev/null 2>&1; then
  fail "Unauthorized BSD-3-Clause SPDX header found in repository"
fi
if grep -rnE "written request.*apt@xgroundcontrol\.com|via apt@xgroundcontrol\.com" \
  LICENSE NOTICE THIRD_PARTY_NOTICES.md README.md packaging/debian/copyright.in >/dev/null 2>&1; then
  fail "Forbidden email-only written offer found in legal notices"
fi
if grep -rnF "/pool/main/x/xgc-qt515/" LICENSE NOTICE THIRD_PARTY_NOTICES.md README.md packaging/debian/copyright.in packaging/package-debs.sh >/dev/null 2>&1; then
  fail "Forbidden legacy un-suited APT pool URL found"
fi

while IFS= read -r shf; do
  bash -n "${shf}" || fail "bash -n failed: ${shf}"
done < <(find . -maxdepth 4 -type f -name '*.sh' ! -path './.git/*' | sort)

python3 -m py_compile .xgc2/scripts/xgc2_artifact_manifest.py packaging/collect-qt-third-party-notices.py

python3 - "${META_FILE}" <<'CHECK_PY'
import json, sys
from pathlib import Path
import yaml

prod = yaml.safe_load(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert prod["schema"] == "xgc2.product.v1"
assert prod["id"] == "xgc-qt515"
assert prod["kind"] == "toolchain-apt"
assert prod["apt"]["distribution"] == "focal,noble"
assert prod["apt"]["packages"] == ["xgc-qt515-runtime", "xgc-qt515-dev"]
assert prod["apt"]["package_architectures"] == {
    "xgc-qt515-runtime": ["amd64"],
    "xgc-qt515-dev": ["amd64"],
}
assert "/usr/share/xgc-qt515/corresponding-source" in prod["ownership"]["paths"]

idx = json.loads(Path("contracts/index.json").read_text(encoding="utf-8"))
assert idx["schema"] == "xgc.interfaces.v1"
assert idx["owner"] == "xgc-qt515"
assert idx["consumes"] == []
ids = [p["id"] for p in idx["provides"]]
assert "toolchain.qt515-runtime" in ids and "toolchain.qt515-cmake-guard" in ids
CHECK_PY

VERSION="$(awk '/^version:/ {print $2; exit}' "${META_FILE}")"
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$ ]] || fail "Invalid unquoted version in ${META_FILE}: ${VERSION}"

printf '[PASS] xgc-qt515 package compliance check passed (meta=%s, version=%s)\n' "${META_FILE}" "${VERSION}"
