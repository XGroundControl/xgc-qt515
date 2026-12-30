#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Stage 2a: Clean non-dev runtime cold-install verification in pinned xgc2-build-{focal,noble}-base.
# Includes a strict realpath-based ldd parser (zero python3 dependency inside minimal base container)
# testable offline via --self-test-ldd-parser.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

BASE_IMAGE=""
DISTRO="${DISTRO:-}"
ARCH="${ARCH:-amd64}"
VERSION="${VERSION:-}"
DEB_DIR=""
SMOKE_BIN=""
SELF_TEST_LDD=0
RUN_IN_CONTAINER=0
DRY_RUN_VALIDATE=0
EXPECTED_QT_LIB_PREFIX="/opt/xgc/toolchains/qt/5.15.19/lib/"

# Strict ldd output parser for one ELF binary (pure bash + realpath -m, works in minimal base image):
#   - Fails closed on any "not found" line
#   - For every line referencing libQt5*.so*: extracts ONLY the resolved path after "=>",
#     canonicalizes via realpath -m, and PASSES ONLY if it starts strictly with "${EXPECTED_QT_LIB_PREFIX}"
verify_ldd_output() {
  local elf_label="$1"
  local ldd_text="$2"
  local expected_prefix="${3:-${EXPECTED_QT_LIB_PREFIX}}"
  local line rhs resolved

  if [[ -z "${ldd_text}" ]]; then
    echo "[FAIL] Empty ldd output for ${elf_label}" >&2
    return 1
  fi

  while IFS= read -r line; do
    [[ -z "${line}" ]] && continue
    if grep -Fq "not found" <<<"${line}"; then
      echo "[FAIL] Unresolved shared library in ldd(${elf_label}): ${line}" >&2
      return 1
    fi
    if grep -Eq '(^|[[:space:]/])libQt5[^[:space:]]*\.so' <<<"${line}"; then
      if ! grep -Fq "=>" <<<"${line}"; then
        echo "[FAIL] Missing resolved '=>' path for Qt5 library in ldd(${elf_label}): ${line}" >&2
        return 1
      fi
      rhs="${line#*=>}"
      # Extract first whitespace-delimited token after "=>" (strip trailing address "(0x...)")
      rhs="$(awk '{print $1}' <<<"${rhs}")"
      if [[ -z "${rhs}" || "${rhs}" != /* ]]; then
        echo "[FAIL] Non-absolute resolved Qt5 path in ldd(${elf_label}): ${line}" >&2
        return 1
      fi
      resolved="$(realpath -m "${rhs}")"
      if [[ "${resolved}" != "${expected_prefix}"* ]]; then
        echo "[FAIL] System/non-canonical libQt5 leakage in ldd(${elf_label}): resolved=${resolved} (expected prefix ${expected_prefix})" >&2
        return 1
      fi
    fi
  done <<<"${ldd_text}"
  return 0
}

verify_ldd_tree() {
  local qt_prefix="$1"
  local expected_lib_prefix="${qt_prefix%/}/lib/"
  local checked=0 elf ldd_out
  while IFS= read -r elf; do
    [[ -L "${elf}" ]] && continue
    checked=$((checked + 1))
    ldd_out="$(ldd "${elf}")"
    verify_ldd_output "${elf}" "${ldd_out}" "${expected_lib_prefix}"
  done < <(find "${qt_prefix}/lib" "${qt_prefix}/plugins" -type f \( -name "*.so" -o -name "*.so.*" \) 2>/dev/null | sort)

  if (( checked <= 0 )); then
    echo "[FAIL] Zero ELF files checked under ${qt_prefix}/{lib,plugins}" >&2
    return 1
  fi
  echo "[PASS] Exhaustive ldd passed across ${checked} runtime libs + plugins (0 not found, 100% libQt5 under ${expected_lib_prefix})"
  return 0
}

run_self_test_ldd() {
  local ok_out bad_usr bad_lib bad_nf empty_dir

  ok_out=$'\tlinux-vdso.so.1 (0x00007fff00000000)\n\tlibQt5Core.so.5 => /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Core.so.5 (0x00007f0000000000)\n\tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f0000001000)'
  verify_ldd_output "T1_valid_opt_qt515" "${ok_out}" "${EXPECTED_QT_LIB_PREFIX}"
  echo "[PASS] ldd-parser T1: canonical /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Core.so.5 PASSED"

  bad_usr=$'\tlibQt5Core.so.5 => /usr/lib/x86_64-linux-gnu/libQt5Core.so.5 (0x00007f0000000000)'
  if verify_ldd_output "T2_bad_usr_qt5" "${bad_usr}" "${EXPECTED_QT_LIB_PREFIX}" >/dev/null 2>&1; then
    echo "[FAIL] ldd-parser T2 did NOT reject /usr/lib/.../libQt5Core.so.5!" >&2; return 1
  fi
  echo "[PASS] ldd-parser T2: /usr/lib/x86_64-linux-gnu/libQt5Core.so.5 correctly failed closed"

  bad_lib=$'\tlibQt5Core.so.5 => /lib/x86_64-linux-gnu/libQt5Core.so.5 (0x00007f0000000000)'
  if verify_ldd_output "T3_bad_lib_qt5" "${bad_lib}" "${EXPECTED_QT_LIB_PREFIX}" >/dev/null 2>&1; then
    echo "[FAIL] ldd-parser T3 did NOT reject /lib/.../libQt5Core.so.5!" >&2; return 1
  fi
  echo "[PASS] ldd-parser T3: /lib/x86_64-linux-gnu/libQt5Core.so.5 correctly failed closed"

  bad_nf=$'\tlibQt5Core.so.5 => not found'
  if verify_ldd_output "T4_not_found" "${bad_nf}" "${EXPECTED_QT_LIB_PREFIX}" >/dev/null 2>&1; then
    echo "[FAIL] ldd-parser T4 did NOT reject 'not found'!" >&2; return 1
  fi
  echo "[PASS] ldd-parser T4: 'not found' correctly failed closed"

  empty_dir="$(mktemp -d "${TMPDIR:-/tmp}/xgc-ldd-empty.XXXXXX")"
  trap 'rm -rf "${empty_dir:-}"' RETURN
  mkdir -p "${empty_dir}/lib" "${empty_dir}/plugins"
  if verify_ldd_tree "${empty_dir}" >/dev/null 2>&1; then
    echo "[FAIL] ldd-parser T5 did NOT reject 0 ELFs checked!" >&2; return 1
  fi
  echo "[PASS] ldd-parser T5: 0 ELFs checked correctly failed closed"
  echo "[SUMMARY] verify-clean-runtime-in-docker.sh --self-test-ldd-parser: 5/5 PASSED"
  return 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base-image) BASE_IMAGE="$2"; shift 2 ;;
    --distro) DISTRO="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --deb-dir) DEB_DIR="$2"; shift 2 ;;
    --smoke-bin) SMOKE_BIN="$2"; shift 2 ;;
    --self-test-ldd-parser) SELF_TEST_LDD=1; shift ;;
    --run-in-container) RUN_IN_CONTAINER=1; shift ;;
    --dry-run-validate) DRY_RUN_VALIDATE=1; shift ;;
    *) echo "ERROR: Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ "${RUN_IN_CONTAINER}" -eq 1 ]]; then
  # Internal entry point executed inside the clean non-dev runtime container
  fail() { echo "[FAIL] $*" >&2; exit 1; }
  pass() { echo "[PASS] $*"; }

  [[ -n "${DISTRO}" && -n "${ARCH}" && -n "${VERSION}" ]] \
    || fail "Container context missing required parameters (DISTRO='${DISTRO}', ARCH='${ARCH}', VERSION='${VERSION}')"
  case "${DISTRO}" in
    focal) expected_ssl="1.1." ;;
    noble) expected_ssl="3." ;;
    *) fail "Unsupported DISTRO in container context: '${DISTRO}' (expected focal or noble)" ;;
  esac
  rt_deb="/debs/xgc-qt515-runtime_${VERSION}_${ARCH}.deb"

  if [[ "${DRY_RUN_VALIDATE}" -eq 1 ]]; then
    printf 'CONTAINER_CTX_OK DISTRO=%s ARCH=%s VERSION=%s EXPECTED_SSL=%s RT_DEB=%s\n' \
      "${DISTRO}" "${ARCH}" "${VERSION}" "${expected_ssl}" "${rt_deb}"
    exit 0
  fi

  pre_dev="$(dpkg-query -W -f='${Package}\n' | grep -E -- '-dev$' || true)"
  [[ -z "${pre_dev}" ]] || fail "Clean runtime base image unexpectedly contains -dev packages: ${pre_dev}"
  pre_qt="$(dpkg-query -W -f='${Package}\n' | grep -E '^(libqt5|qtbase5|qt5-)' || true)"
  [[ -z "${pre_qt}" ]] || fail "Clean runtime base image unexpectedly contains system Qt5: ${pre_qt}"
  pass "Clean non-dev base container verified (0 -dev pkgs, 0 system Qt5)"

  [[ -f "${rt_deb}" ]] || fail "Missing runtime deb: ${rt_deb}"
  apt-get update
  apt-get install -y --no-install-recommends "${rt_deb}"

  post_dev="$(dpkg-query -W -f='${Package}\n' | grep -E -- '-dev$' || true)"
  [[ -z "${post_dev}" ]] || fail "xgc-qt515-runtime pulled -dev packages: ${post_dev}"
  post_qt="$(dpkg-query -W -f='${Package}\n' | grep -E '^(libqt5|qtbase5|qt5-|qtsvg5|qtchooser)' || true)"
  [[ -z "${post_qt}" ]] || fail "xgc-qt515-runtime pulled system Qt5 packages: ${post_qt}"
  pass "Cold-install verified clean: 0 -dev packages, 0 system Qt5 packages"

  QT_PREFIX="/opt/xgc/toolchains/qt/5.15.19"
  verify_ldd_tree "${QT_PREFIX}"

  if ! QT_QPA_PLATFORM=offscreen QT_DEBUG_PLUGINS=1 \
    /smoke-bin/qt515_tls_smoke --gui --expected-ssl-prefix "${expected_ssl}" --dump-maps /tmp/runtime.maps \
    > /tmp/smoke.stdout 2> /tmp/debug-plugins.log; then
    echo "[FAIL] qt515_tls_smoke exited non-zero inside clean runtime container:" >&2
    cat /tmp/smoke.stdout >&2 || true
    tail -n 100 /tmp/debug-plugins.log >&2 || true
    exit 1
  fi
  cat /tmp/smoke.stdout

  bash /repo/tests/verify_single_qt_maps.sh \
    --mode maps \
    --maps-file /tmp/runtime.maps \
    --expected-qt-prefix "${QT_PREFIX}"

  bash /repo/tests/verify_single_qt_maps.sh \
    --mode plugins \
    --log /tmp/debug-plugins.log \
    --expected-qt-prefix "${QT_PREFIX}"

  bash /repo/tests/verify_lgplv3_swap.sh \
    --bin /smoke-bin/qt515_tls_smoke \
    --qt-lib-dir "${QT_PREFIX}/lib" \
    --bin-args "--version"

  echo "[SUMMARY] Stage 2a clean non-dev runtime verification PASSED (${DISTRO}/${ARCH}, version=${VERSION})"
  exit 0
fi

if [[ "${SELF_TEST_LDD}" -eq 1 ]]; then
  run_self_test_ldd
  exit 0
fi

[[ -n "${BASE_IMAGE}" && -n "${DISTRO}" && -n "${VERSION}" && -n "${DEB_DIR}" && -n "${SMOKE_BIN}" ]] || {
  echo "Usage: $(basename "$0") (--self-test-ldd-parser | --base-image IMG --distro focal|noble --version VER --deb-dir DIR --smoke-bin BIN [--arch amd64])" >&2
  exit 2
}
[[ -x "${SMOKE_BIN}" ]] || { echo "ERROR: Missing executable smoke binary: ${SMOKE_BIN}" >&2; exit 1; }

docker run --rm --platform "linux/${ARCH}" \
  -e DEBIAN_FRONTEND=noninteractive \
  -e DISTRO="${DISTRO}" \
  -e ARCH="${ARCH}" \
  -e VERSION="${VERSION}" \
  -v "${REPO_ROOT}:/repo:ro" \
  -v "${DEB_DIR}:/debs:ro" \
  -v "${SMOKE_BIN}:/smoke-bin/qt515_tls_smoke:ro" \
  "${BASE_IMAGE}" \
  bash /repo/packaging/verify-clean-runtime-in-docker.sh --distro "${DISTRO}" --arch "${ARCH}" --version "${VERSION}" --run-in-container
