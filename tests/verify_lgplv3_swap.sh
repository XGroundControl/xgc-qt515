#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Automated proof of LGPLv3 Section 4(d)(1) relocatable shared-library replacement:
# Copies <qt-lib-dir> into an ephemeral temp directory, runs <bin> under LD_LIBRARY_PATH=<tmp>,
# and passes ONLY when BOTH:
#   (a) LD_DEBUG=libs proves <soname> loaded from <tmp> rather than <qt-lib-dir>, AND
#   (b) the swapped process exits cleanly with rc == 0 (non-zero & timeout 124 FAIL CLOSED).

set -euo pipefail

BIN_PATH=""
QT_LIB_DIR=""
TARGET_SONAME="libQt5Core.so.5"
BIN_ARGS="--version"
TIMEOUT_SEC="15"
SELF_TEST=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin) BIN_PATH="$2"; shift 2 ;;
    --qt-lib-dir) QT_LIB_DIR="$2"; shift 2 ;;
    --soname) TARGET_SONAME="$2"; shift 2 ;;
    --bin-args) BIN_ARGS="$2"; shift 2 ;;
    --timeout) TIMEOUT_SEC="$2"; shift 2 ;;
    --self-test) SELF_TEST=true; shift ;;
    -h|--help)
      echo "Usage: $(basename "$0") (--self-test | --bin PATH --qt-lib-dir DIR [--soname SONAME] [--bin-args ARGS] [--timeout SEC])"
      exit 0
      ;;
    *) echo "ERROR: Unknown argument: $1" >&2; exit 2 ;;
  esac
done

run_swap_check() {
  local bin="$1" libdir="$2" soname="$3" args="$4" tsec="$5"
  [[ -x "${bin}" && -d "${libdir}" ]] || { echo "[FAIL] Invalid --bin or --qt-lib-dir" >&2; return 1; }
  if command -v readelf >/dev/null 2>&1 && readelf -d "${bin}" 2>/dev/null | grep -q '(RPATH)'; then
    echo "[FAIL] ${bin} uses DT_RPATH instead of DT_RUNPATH — blocks LGPLv3 LD_LIBRARY_PATH override!" >&2
    return 1
  fi
  local work
  work="$(mktemp -d "${TMPDIR:-/tmp}/xgc-lgpl-swap.XXXXXX")"
  trap 'rm -rf "${work:-}"' RETURN
  cp -a "${libdir}" "${work}/override-lib"
  local dbg="${work}/ld-debug.log"

  local rc=0
  # shellcheck disable=SC2086
  timeout "${tsec}" env \
    LD_LIBRARY_PATH="${work}/override-lib" \
    LD_DEBUG=libs \
    QT_QPA_PLATFORM=offscreen \
    "${bin}" ${args} >/dev/null 2>"${dbg}" || rc=$?

  if [[ "${rc}" -ne 0 ]]; then
    if [[ "${rc}" -eq 124 ]]; then
      echo "[FAIL] Swapped binary timed out (rc=124 after ${tsec}s): ${bin}" >&2
    else
      echo "[FAIL] Swapped binary exited non-zero (rc=${rc}): ${bin}" >&2
    fi
    return 1
  fi

  if grep -Fq "calling init: ${work}/override-lib/${soname}" "${dbg}" \
     && ! grep -Fq "calling init: ${libdir}/${soname}" "${dbg}"; then
    printf '[PASS] LGPLv3 s.4(d)(1) swap verified (rc=0): %s resolved from LD_LIBRARY_PATH (%s)\n' "${soname}" "${work}/override-lib"
    return 0
  fi
  echo "[FAIL] ${soname} did NOT resolve from relocated LD_LIBRARY_PATH ${work}/override-lib" >&2
  grep -F "${soname}" "${dbg}" >&2 || true
  return 1
}

if [[ "${SELF_TEST}" == "true" ]]; then
  command -v gcc >/dev/null 2>&1 || { echo "[FAIL] gcc required for --self-test" >&2; exit 1; }
  ST_WORK="$(mktemp -d "${TMPDIR:-/tmp}/xgc-lgpl-selftest.XXXXXX")"
  trap 'rm -rf "${ST_WORK:-}"' EXIT
  mkdir -p "${ST_WORK}/orig-lib" "${ST_WORK}/bin"

  cat > "${ST_WORK}/lib.c" <<'C'
int qt5_mock_ver(void) { return 51519; }
C
  cat > "${ST_WORK}/main_ok.c" <<'C'
#include <stdio.h>
extern int qt5_mock_ver(void);
int main(void) { printf("ver=%d\n", qt5_mock_ver()); return 0; }
C
  cat > "${ST_WORK}/main_exit42.c" <<'C'
#include <stdio.h>
extern int qt5_mock_ver(void);
int main(void) { printf("ver=%d\n", qt5_mock_ver()); return 42; }
C
  cat > "${ST_WORK}/main_timeout.c" <<'C'
#include <unistd.h>
extern int qt5_mock_ver(void);
int main(void) { volatile int v = qt5_mock_ver(); (void)v; sleep(5); return 0; }
C

  gcc -shared -fPIC -Wl,-soname,libQt5Core.so.5 -Wl,--enable-new-dtags,-rpath,'$ORIGIN' \
    -o "${ST_WORK}/orig-lib/libQt5Core.so.5.15.19" "${ST_WORK}/lib.c"
  ln -s libQt5Core.so.5.15.19 "${ST_WORK}/orig-lib/libQt5Core.so.5"
  ln -s libQt5Core.so.5 "${ST_WORK}/orig-lib/libQt5Core.so"

  # T1: Positive DT_RUNPATH binary exiting 0 -> PASS
  gcc -Wl,--enable-new-dtags,-rpath,"${ST_WORK}/orig-lib" \
    "${ST_WORK}/main_ok.c" -L"${ST_WORK}/orig-lib" -Wl,--no-as-needed -lQt5Core -o "${ST_WORK}/bin/good_runpath"
  run_swap_check "${ST_WORK}/bin/good_runpath" "${ST_WORK}/orig-lib" "libQt5Core.so.5" "" "15"

  # T2: Negative DT_RPATH binary (--disable-new-dtags) -> MUST fail closed
  gcc -Wl,--disable-new-dtags,-rpath,"${ST_WORK}/orig-lib" \
    "${ST_WORK}/main_ok.c" -L"${ST_WORK}/orig-lib" -Wl,--no-as-needed -lQt5Core -o "${ST_WORK}/bin/bad_rpath"
  if run_swap_check "${ST_WORK}/bin/bad_rpath" "${ST_WORK}/orig-lib" "libQt5Core.so.5" "" "15" >/dev/null 2>&1; then
    echo "[FAIL] Negative DT_RPATH test unexpectedly passed!" >&2
    exit 1
  fi
  echo "[PASS] T2 Negative DT_RPATH binary correctly failed closed"

  # T3: Negative swapped binary exiting 42 -> MUST fail closed even though LD_LIBRARY_PATH loaded!
  gcc -Wl,--enable-new-dtags,-rpath,"${ST_WORK}/orig-lib" \
    "${ST_WORK}/main_exit42.c" -L"${ST_WORK}/orig-lib" -Wl,--no-as-needed -lQt5Core -o "${ST_WORK}/bin/bad_exit42"
  if run_swap_check "${ST_WORK}/bin/bad_exit42" "${ST_WORK}/orig-lib" "libQt5Core.so.5" "" "15" >/dev/null 2>&1; then
    echo "[FAIL] Negative exit-42 swapped binary unexpectedly passed!" >&2
    exit 1
  fi
  echo "[PASS] T3 Negative exit-42 swapped binary correctly failed closed"

  # T4: Negative swapped binary timing out (rc=124) -> MUST fail closed!
  gcc -Wl,--enable-new-dtags,-rpath,"${ST_WORK}/orig-lib" \
    "${ST_WORK}/main_timeout.c" -L"${ST_WORK}/orig-lib" -Wl,--no-as-needed -lQt5Core -o "${ST_WORK}/bin/bad_timeout"
  if run_swap_check "${ST_WORK}/bin/bad_timeout" "${ST_WORK}/orig-lib" "libQt5Core.so.5" "" "1" >/dev/null 2>&1; then
    echo "[FAIL] Negative timeout-124 swapped binary unexpectedly passed!" >&2
    exit 1
  fi
  echo "[PASS] T4 Negative timeout-124 swapped binary correctly failed closed"

  echo "[SUMMARY] verify_lgplv3_swap.sh --self-test: 4/4 PASSED"
  exit 0
fi

[[ -n "${BIN_PATH}" && -n "${QT_LIB_DIR}" ]] || { echo "ERROR: --bin and --qt-lib-dir required" >&2; exit 2; }
run_swap_check "${BIN_PATH}" "${QT_LIB_DIR}" "${TARGET_SONAME}" "${BIN_ARGS}" "${TIMEOUT_SEC}"
