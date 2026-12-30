#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# verify-single-qt-maps.sh — Single-Qt Process Isolation, Plugin Purity & LGPLv3 Verification Tool
#
# Ready for Astra's heavy-container verification window (Focal 20.04 & Noble 24.04)
# AND supports fast zero-container synthetic verification via `--self-test`.
#
# Modes:
#   --mode static        Audit ELF DT_RUNPATH (reject DT_RPATH), ldd closure, zero Qt_5_PRIVATE_API
#                        (across app + librviz.so + librviz_default_plugin.so + plugins), qt.conf,
#                        zero GPLv3-only / qtwayland artifacts, and zero /tmp/ leaks in -dev metadata.
#   --mode maps          Verify single-Qt-prefix & plugin-prefix invariant from live /proc/<pid>/maps
#                        (optionally following children) OR a captured maps snapshot file.
#   --mode plugins       Verify QT_DEBUG_PLUGINS=1 log loaded plugins strictly from one Qt prefix
#                        and contains zero incompatible-Qt-mix errors.
#   --mode lgpl-replace  Prove LGPLv3 s.4(d)(1) relocatable library override via LD_LIBRARY_PATH
#                        using a temporary copy of Qt 5.15 shared libraries.
#   --mode scenario      Orchestrate Astra Review s.4 scenarios (system-rviz, xgc1-standalone,
#                        xgc1-with-rviz) on focal or noble (supports --dry-run).
#   --self-test          Run deterministic lightweight unit tests on synthetic fixtures (no Docker/Qt/ROS).

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
DEFAULT_QT_PREFIX="/opt/xgc/toolchains/qt/5.15.19"
SYSTEM_QT_CANONICAL="/usr/lib/x86_64-linux-gnu"

log_info() { printf '[INFO] %s\n' "$*"; }
log_pass() { printf '[PASS] %s\n' "$*"; }
log_fail() { printf '[FAIL] %s\n' "$*" >&2; }

usage() {
  cat <<EOF
Usage:
  ${SCRIPT_NAME} --self-test
  ${SCRIPT_NAME} --mode static --qt-prefix DIR [--bin-dir DIR] [--ros-lib-dir DIR] [--rviz-lib-dir DIR] [--dev-prefix DIR]
  ${SCRIPT_NAME} --mode maps (--pid PID | --maps-file FILE) --expected-qt-prefix PREFIX [--follow-children] [--child-expect COMM=PREFIX]... [--forbid-gui] [--allow-no-qt]
  ${SCRIPT_NAME} --mode plugins --log FILE --expected-qt-prefix PREFIX [--allow-no-platform]
  ${SCRIPT_NAME} --mode lgpl-replace --bin PATH --qt-lib-dir DIR [--bin-args "ARGS"] [--timeout SEC]
  ${SCRIPT_NAME} --mode scenario --scenario system-rviz|xgc1-standalone|xgc1-with-rviz --distro focal|noble [--arch-mode path-a|path-b] [--qt-prefix DIR] [--dry-run]
EOF
}

# Normalize merged-/usr paths (/lib/<arch> -> /usr/lib/<arch>) and strip trailing slashes.
normalize_prefix() {
  local p="$1"
  p="${p%/}"
  case "$p" in
    /lib/x86_64-linux-gnu|/lib/x86_64-linux-gnu/*)
      p="/usr${p}"
      ;;
    /lib/aarch64-linux-gnu|/lib/aarch64-linux-gnu/*)
      p="/usr${p}"
      ;;
    /lib64|/lib64/*)
      p="/usr${p}"
      ;;
  esac
  printf '%s' "$p"
}

# Extract canonical Qt installation prefix from a mapped Qt library or plugin path.
# Examples:
#   /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Core.so.5.15.19      -> /opt/xgc/toolchains/qt/5.15.19
#   /opt/xgc/toolchains/qt/5.15.19/plugins/platforms/libqxcb.so   -> /opt/xgc/toolchains/qt/5.15.19
#   /usr/lib/x86_64-linux-gnu/libQt5Core.so.5.15.13               -> /usr/lib/x86_64-linux-gnu
#   /lib/x86_64-linux-gnu/libQt5Widgets.so.5.15.13                -> /usr/lib/x86_64-linux-gnu
#   /usr/lib/x86_64-linux-gnu/qt5/plugins/platforms/libqxcb.so    -> /usr/lib/x86_64-linux-gnu
derive_qt_prefix_from_path() {
  local raw="$1"
  raw="${raw% (deleted)}"
  local p
  p="$(normalize_prefix "$raw")"
  if [[ "$p" =~ ^(.+)/qt5/plugins/[^/]+/[^/]+\.so(\..*)?$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  elif [[ "$p" =~ ^(.+)/plugins/[^/]+/[^/]+\.so(\..*)?$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  elif [[ "$p" =~ ^(/usr/lib/[^/]+)/libQt5[^/]+\.so(\..*)?$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  elif [[ "$p" =~ ^(.+)/lib/libQt5[^/]+\.so(\..*)?$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    dirname "$p"
  fi
}

# Check a single maps file (either /proc/<pid>/maps or a captured snapshot).
check_maps_stream() {
  local maps_file="$1"
  local expected_prefix="$2"
  local forbid_gui="$3"
  local allow_no_qt="$4"
  local label="$5"

  expected_prefix="$(normalize_prefix "$expected_prefix")"

  if [[ ! -r "$maps_file" ]]; then
    log_fail "${label}: cannot read maps file: ${maps_file}"
    return 1
  fi

  local -A seen_qt_prefixes=()
  local -a qt_lib_paths=()
  local -a qt_plugin_paths=()
  local -a gui_lib_hits=()
  local -a plugin_leaks=()

  local line path canonical prefix
  while IFS= read -r line; do
    # /proc/<pid>/maps column 6+ is pathname (starts at first '/' token)
    [[ "$line" == *"/"* ]] || continue
    path="${line#*/}"
    path="/${path}"
    path="${path% (deleted)}"

    # Match Qt5 shared libraries (libQt5*.so*)
    if [[ "$path" =~ /libQt5[^/]*\.so(\.[0-9]+)*$ ]]; then
      canonical="$(normalize_prefix "$path")"
      qt_lib_paths+=("$canonical")
      prefix="$(derive_qt_prefix_from_path "$canonical")"
      seen_qt_prefixes["$prefix"]=1
      if [[ "$forbid_gui" == "1" ]] && [[ "$canonical" =~ /libQt5(Gui|Widgets|XcbQpa|OpenGL|Svg)\.so ]]; then
        gui_lib_hits+=("$canonical")
      fi
    # Match Qt plugins (either .../qt5/plugins/<cat>/*.so or .../plugins/<qt-plugin-cat>/*.so)
    elif [[ "$path" =~ (/qt5/plugins/|/plugins/(platforms|xcbglintegrations|imageformats|iconengines|platformthemes|platforminputcontexts|styles|bearer|sqldrivers|printsupport|wayland-[^/]+)/)[^/]+\.so$ ]]; then
      canonical="$(normalize_prefix "$path")"
      qt_plugin_paths+=("$canonical")
      prefix="$(derive_qt_prefix_from_path "$canonical")"
      seen_qt_prefixes["$prefix"]=1
      if [[ "$prefix" != "$expected_prefix" ]]; then
        plugin_leaks+=("${canonical} (prefix=${prefix}, expected=${expected_prefix})")
      fi
    fi
  done < "$maps_file"

  local status=0
  local uniq_count="${#seen_qt_prefixes[@]}"

  if (( ${#qt_lib_paths[@]} == 0 )); then
    if [[ "$allow_no_qt" == "1" ]]; then
      log_pass "${label}: no Qt5 libraries mapped (--allow-no-qt)"
      return 0
    fi
    log_fail "${label}: ZERO libQt5*.so* libraries mapped in ${maps_file}"
    return 1
  fi

  if (( uniq_count > 1 )); then
    log_fail "${label}: DUAL_QT_DETECTED (${uniq_count} distinct Qt prefixes mapped in one process):"
    for prefix in "${!seen_qt_prefixes[@]}"; do
      printf '  - prefix: %s\n' "$prefix" >&2
    done
    status=1
  fi

  for prefix in "${!seen_qt_prefixes[@]}"; do
    if [[ "$prefix" != "$expected_prefix" ]]; then
      log_fail "${label}: UNEXPECTED_QT_PREFIX mapped '${prefix}' (expected '${expected_prefix}')"
      status=1
    fi
  done

  if (( ${#plugin_leaks[@]} > 0 )); then
    log_fail "${label}: PLUGIN_PREFIX_LEAK detected:"
    for item in "${plugin_leaks[@]}"; do
      printf '  - %s\n' "$item" >&2
    done
    status=1
  fi

  if [[ "$forbid_gui" == "1" ]] && (( ${#gui_lib_hits[@]} > 0 )); then
    log_fail "${label}: HEADLESS_FORBID_GUI_VIOLATION (GUI Qt libs mapped in headless process):"
    for item in "${gui_lib_hits[@]}"; do
      printf '  - %s\n' "$item" >&2
    done
    status=1
  fi

  if (( status == 0 )); then
    log_pass "${label}: single-Qt verified (prefix=${expected_prefix}, qt_libs=${#qt_lib_paths[@]}, qt_plugins=${#qt_plugin_paths[@]})"
  fi
  return "$status"
}

# Collect descendant PIDs recursively from /proc/<pid>/task/*/children
collect_descendant_pids() {
  local root_pid="$1"
  local -a queue=("$root_pid")
  local -A visited=()
  visited["$root_pid"]=1
  local idx=0
  while (( idx < ${#queue[@]} )); do
    local p="${queue[$idx]}"
    idx=$((idx + 1))
    printf '%s\n' "$p"
    local cfile child
    for cfile in "/proc/${p}/task"/*/children; do
      [[ -r "$cfile" ]] || continue
      for child in $(cat "$cfile" 2>/dev/null || true); do
        if [[ -z "${visited[$child]:-}" ]]; then
          visited["$child"]=1
          queue+=("$child")
        fi
      done
    done
  done
}

run_mode_maps() {
  local pid="" maps_file="" expected_prefix="" follow_children="0" forbid_gui="0" allow_no_qt="0"
  local -A child_expected=()

  while (( $# > 0 )); do
    case "$1" in
      --pid) pid="$2"; shift 2 ;;
      --maps-file) maps_file="$2"; shift 2 ;;
      --expected-qt-prefix) expected_prefix="$2"; shift 2 ;;
      --follow-children) follow_children="1"; shift ;;
      --child-expect)
        local kv="$2"
        child_expected["${kv%%=*}"]="${kv#*=}"
        shift 2
        ;;
      --forbid-gui) forbid_gui="1"; shift ;;
      --allow-no-qt) allow_no_qt="1"; shift ;;
      *) log_fail "Unknown option for --mode maps: $1"; return 2 ;;
    esac
  done

  if [[ -z "$expected_prefix" ]]; then
    log_fail "--mode maps requires --expected-qt-prefix"
    return 2
  fi

  if [[ -n "$maps_file" ]]; then
    check_maps_stream "$maps_file" "$expected_prefix" "$forbid_gui" "$allow_no_qt" "maps(${maps_file})"
    return $?
  fi

  if [[ -z "$pid" ]]; then
    log_fail "--mode maps requires --pid PID or --maps-file FILE"
    return 2
  fi

  if [[ ! -r "/proc/${pid}/maps" ]]; then
    log_fail "Cannot read /proc/${pid}/maps (process exited or insufficient permissions)"
    return 1
  fi

  if [[ "$follow_children" == "0" ]]; then
    local comm=""
    comm="$(cat "/proc/${pid}/comm" 2>/dev/null || echo "pid-${pid}")"
    check_maps_stream "/proc/${pid}/maps" "$expected_prefix" "$forbid_gui" "$allow_no_qt" "pid=${pid}(${comm})"
    return $?
  fi

  local overall=0
  local p comm exp allow_child
  while IFS= read -r p; do
    [[ -r "/proc/${p}/maps" ]] || continue
    comm="$(cat "/proc/${p}/comm" 2>/dev/null || echo "pid-${p}")"
    if [[ "$p" == "$pid" ]]; then
      exp="$expected_prefix"
      allow_child="$allow_no_qt"
    elif [[ -n "${child_expected[$comm]:-}" ]]; then
      exp="${child_expected[$comm]}"
      allow_child="0"
    else
      exp="$expected_prefix"
      # Non-Qt helper children (bash, xdotool, roscore) may have zero Qt libs
      allow_child="1"
    fi
    if ! check_maps_stream "/proc/${p}/maps" "$exp" "$forbid_gui" "$allow_child" "pid=${p}(${comm})"; then
      overall=1
    fi
  done < <(collect_descendant_pids "$pid")
  return "$overall"
}

run_mode_plugins() {
  local log_file="" expected_prefix="" allow_no_platform="0"
  while (( $# > 0 )); do
    case "$1" in
      --log) log_file="$2"; shift 2 ;;
      --expected-qt-prefix) expected_prefix="$2"; shift 2 ;;
      --allow-no-platform) allow_no_platform="1"; shift ;;
      *) log_fail "Unknown option for --mode plugins: $1"; return 2 ;;
    esac
  done

  if [[ -z "$log_file" || -z "$expected_prefix" ]]; then
    log_fail "--mode plugins requires --log FILE and --expected-qt-prefix PREFIX"
    return 2
  fi
  if [[ ! -r "$log_file" ]]; then
    log_fail "Cannot read plugin log: ${log_file}"
    return 1
  fi

  expected_prefix="$(normalize_prefix "$expected_prefix")"
  local status=0
  local loaded_count=0
  local platform_loaded=0
  local line lib_path canonical prefix

  if grep -Eq 'Cannot mix incompatible Qt library|Could not load the Qt platform plugin' "$log_file"; then
    log_fail "plugins(${log_file}): fatal Qt plugin/ABI mix error found in log:"
    grep -En 'Cannot mix incompatible Qt library|Could not load the Qt platform plugin' "$log_file" >&2 || true
    status=1
  fi

  while IFS= read -r line; do
    if [[ "$line" =~ loaded\ library\ \"([^\"]+)\" ]]; then
      lib_path="${BASH_REMATCH[1]}"
      # Skip non-Qt QLibrary dlopen lines (bare names such as "crypto", "ssl", "Xcursor", "resolv",
      # or non-Qt system .so files). Audit EVERY Qt plugin path and libQt5* library strictly fail-closed.
      if [[ "$lib_path" != /* ]]; then
        continue
      fi
      canonical="$(normalize_prefix "$lib_path")"
      if ! [[ "$canonical" =~ (/(qt5/)?plugins/|/qt5/|/libQt5[^/]*\.so|/(platforms|xcbglintegrations|imageformats|iconengines|platformthemes|platforminputcontexts|styles|bearer|sqldrivers|printsupport|wayland-[^/]+)/[^/]+\.so$) ]]; then
        continue
      fi
      loaded_count=$((loaded_count + 1))
      prefix="$(derive_qt_prefix_from_path "$canonical")"
      if [[ "$canonical" =~ /platforms/libq[^/]+\.so$ ]]; then
        platform_loaded=$((platform_loaded + 1))
      fi
      if [[ "$prefix" != "$expected_prefix" ]]; then
        log_fail "plugins(${log_file}): PLUGIN_PREFIX_LEAK loaded '${canonical}' (prefix=${prefix}, expected=${expected_prefix})"
        status=1
      fi
    fi
  done < "$log_file"

  if (( loaded_count == 0 )); then
    log_fail "plugins(${log_file}): ZERO 'loaded library \"...\"' entries found (was QT_DEBUG_PLUGINS=1 enabled?)"
    status=1
  fi

  if [[ "$allow_no_platform" == "0" ]] && (( platform_loaded == 0 )); then
    log_fail "plugins(${log_file}): ZERO QPA platform plugins loaded (expected platforms/libqxcb.so or libqoffscreen.so)"
    status=1
  fi

  if (( status == 0 )); then
    log_pass "plugins(${log_file}): all ${loaded_count} loaded plugin(s) strictly under ${expected_prefix} (platform=${platform_loaded})"
  fi
  return "$status"
}

run_mode_static() {
  local qt_prefix="${DEFAULT_QT_PREFIX}" bin_dir="" ros_lib_dir="" rviz_lib_dir="" dev_prefix=""
  while (( $# > 0 )); do
    case "$1" in
      --qt-prefix) qt_prefix="$2"; shift 2 ;;
      --bin-dir) bin_dir="$2"; shift 2 ;;
      --ros-lib-dir) ros_lib_dir="$2"; shift 2 ;;
      --rviz-lib-dir) rviz_lib_dir="$2"; shift 2 ;;
      --dev-prefix) dev_prefix="$2"; shift 2 ;;
      *) log_fail "Unknown option for --mode static: $1"; return 2 ;;
    esac
  done

  qt_prefix="$(normalize_prefix "$qt_prefix")"
  local status=0

  for tool in readelf ldd nm file; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      log_fail "Required tool not found: ${tool}"
      return 1
    fi
  done

  # 1. Forbidden GPLv3-only & Wayland modules inside qt_prefix
  if [[ -d "$qt_prefix" ]]; then
    local bad_qt
    bad_qt="$(find "$qt_prefix" -iregex '.*\(Qt5Charts\|Qt5DataVisualization\|Qt5NetworkAuth\|Qt5VirtualKeyboard\|Qt5WebGL\|Qt5Quick3D\|Qt5Wayland\|libqwayland\).*' 2>/dev/null || true)"
    if [[ -n "$bad_qt" ]]; then
      log_fail "static: forbidden GPLv3-only or Wayland Qt artifacts under ${qt_prefix}:"
      printf '%s\n' "$bad_qt" >&2
      status=1
    else
      log_pass "static: zero forbidden GPLv3-only / Wayland artifacts in ${qt_prefix}"
    fi
  fi

  # 2. Audit ELFs in qt_prefix/lib, qt_prefix/plugins, bin_dir, ros_lib_dir for DT_RPATH (forbidden!) & DT_RUNPATH & ldd closure
  local dir elf dyn ldd_out priv_syms
  for dir in "${qt_prefix}/lib" "${qt_prefix}/plugins" "$bin_dir" "$ros_lib_dir"; do
    [[ -n "$dir" && -d "$dir" ]] || continue
    while IFS= read -r elf; do
      [[ -L "$elf" ]] && continue
      file -b "$elf" | grep -q '^ELF' || continue
      dyn="$(readelf -d "$elf" 2>/dev/null || true)"
      if grep -q '(RPATH)' <<<"$dyn"; then
        log_fail "static: forbidden DT_RPATH (blocks LGPLv3 LD_LIBRARY_PATH override) in ${elf}"
        status=1
      fi
      if [[ "$dir" == "$bin_dir" || "$dir" == "${qt_prefix}/lib" || "$dir" == "${qt_prefix}/plugins" ]]; then
        ldd_out="$(env -u LD_LIBRARY_PATH ldd "$elf" 2>&1 || true)"
        if grep -q 'not found' <<<"$ldd_out"; then
          log_fail "static: unresolved shared libraries in ${elf} (with LD_LIBRARY_PATH unset):"
          grep 'not found' <<<"$ldd_out" >&2 || true
          status=1
        fi
        # Check single-Qt prefix in ldd output for binaries inside bin_dir
        if [[ "$dir" == "$bin_dir" ]]; then
          local qt_lines bad_line
          qt_lines="$(grep 'libQt5' <<<"$ldd_out" || true)"
          if [[ -n "$qt_lines" ]]; then
            bad_line="$(grep -Fv "${qt_prefix}/lib/" <<<"$qt_lines" || true)"
            if [[ -n "$bad_line" ]]; then
              log_fail "static: mixed/non-${qt_prefix} Qt5 library in ldd of ${elf}:"
              printf '%s\n' "$bad_line" >&2
              status=1
            fi
          fi
        fi
      fi
      priv_syms="$(nm -D --undefined-only "$elf" 2>/dev/null | grep 'Qt_5_PRIVATE_API' || true)"
      if [[ -n "$priv_syms" && "$dir" != "${qt_prefix}/lib" && "$dir" != "${qt_prefix}/plugins" ]]; then
        log_fail "static: undefined Qt_5_PRIVATE_API symbol in ${elf}"
        status=1
      fi
    done < <(find "$dir" -type f \( -perm -0100 -o -name '*.so' -o -name '*.so.*' \) 2>/dev/null | sort)
  done

  # 3. Check qt.conf in bin_dir if present
  if [[ -n "$bin_dir" && -d "$bin_dir" ]]; then
    if [[ -f "${bin_dir}/qt.conf" ]]; then
      if grep -Fq "Prefix = ${qt_prefix}" "${bin_dir}/qt.conf" && grep -Fq "Plugins = plugins" "${bin_dir}/qt.conf"; then
        log_pass "static: ${bin_dir}/qt.conf pins Prefix=${qt_prefix} and Plugins=plugins"
      else
        log_fail "static: ${bin_dir}/qt.conf does not pin expected Prefix=${qt_prefix}"
        status=1
      fi
    else
      log_fail "static: missing ${bin_dir}/qt.conf"
      status=1
    fi
  fi

  # 4. Check Qt_5_PRIVATE_API across librviz.so and ALL RViz plugin shared libs in rviz_lib_dir
  if [[ -n "$rviz_lib_dir" && -d "$rviz_lib_dir" ]]; then
    local rviz_elf
    while IFS= read -r rviz_elf; do
      priv_syms="$(nm -D --undefined-only "$rviz_elf" 2>/dev/null | grep 'Qt_5_PRIVATE_API' || true)"
      if [[ -n "$priv_syms" ]]; then
        log_fail "static: undefined Qt_5_PRIVATE_API in RViz binary/plugin: ${rviz_elf}"
        status=1
      fi
    done < <(find "$rviz_lib_dir" -maxdepth 2 -type f -name 'librviz*.so*' 2>/dev/null | sort)
    log_pass "static: checked librviz*.so* under ${rviz_lib_dir} for Qt_5_PRIVATE_API"
  fi

  # 5. Audit -dev metadata (.cmake, .pc, .prl, qmake -query) for /tmp/ or build-root path leaks
  if [[ -n "$dev_prefix" && -d "$dev_prefix" ]]; then
    local leaks
    leaks="$(grep -rnE '/tmp/|/workspace/|/work/|/home/' \
      "${dev_prefix}/lib/cmake" "${dev_prefix}/lib/pkgconfig" "${dev_prefix}/lib"/*.prl 2>/dev/null || true)"
    if [[ -n "$leaks" ]]; then
      log_fail "static: build-host path leaks detected in ${dev_prefix} -dev metadata:"
      printf '%s\n' "$leaks" | head -n 20 >&2
      status=1
    else
      log_pass "static: zero /tmp/ or build-host path leaks in ${dev_prefix} (.cmake/.pc/.prl)"
    fi
    if [[ -x "${dev_prefix}/bin/qmake" ]]; then
      local qmake_out
      qmake_out="$("${dev_prefix}/bin/qmake" -query 2>&1 || true)"
      if grep -qE '/tmp/|/workspace/|/work/|/home/' <<<"$qmake_out"; then
        log_fail "static: qmake -query contains leaked build-host path"
        status=1
      else
        log_pass "static: qmake -query prefix clean"
      fi
    fi
  fi

  return "$status"
}

run_mode_lgpl_replace() {
  local bin_path="" qt_lib_dir="" bin_args="--version" timeout_sec="15"
  while (( $# > 0 )); do
    case "$1" in
      --bin) bin_path="$2"; shift 2 ;;
      --qt-lib-dir) qt_lib_dir="$2"; shift 2 ;;
      --bin-args) bin_args="$2"; shift 2 ;;
      --timeout) timeout_sec="$2"; shift 2 ;;
      *) log_fail "Unknown option for --mode lgpl-replace: $1"; return 2 ;;
    esac
  done

  if [[ -z "$bin_path" || -z "$qt_lib_dir" ]]; then
    log_fail "--mode lgpl-replace requires --bin PATH and --qt-lib-dir DIR"
    return 2
  fi
  if [[ ! -x "$bin_path" || ! -d "$qt_lib_dir" ]]; then
    log_fail "lgpl-replace: invalid --bin (${bin_path}) or --qt-lib-dir (${qt_lib_dir})"
    return 1
  fi

  # Verify binary uses DT_RUNPATH (not DT_RPATH)
  if readelf -d "$bin_path" 2>/dev/null | grep -q '(RPATH)'; then
    log_fail "lgpl-replace: ${bin_path} uses DT_RPATH instead of DT_RUNPATH — blocks LGPLv3 override!"
    return 1
  fi

  local tmpdir
  tmpdir="$(mktemp -d /tmp/xgc-lgpl-replace.XXXXXX)"
  trap 'rm -rf "${tmpdir:-}"' RETURN

  cp -a "${qt_lib_dir}" "${tmpdir}/lib"
  local ld_debug_log="${tmpdir}/ld-debug.log"

  # Run target under LD_LIBRARY_PATH pointing at relocated copy & capture loader resolution via LD_DEBUG=libs
  local rc=0
  # shellcheck disable=SC2086
  timeout "${timeout_sec}" env \
    LD_LIBRARY_PATH="${tmpdir}/lib" \
    LD_DEBUG=libs \
    QT_QPA_PLATFORM=offscreen \
    "${bin_path}" ${bin_args} >/dev/null 2>"${ld_debug_log}" || rc=$?

  if [[ "${rc}" -ne 0 ]]; then
    log_fail "lgpl-replace: swapped binary exited non-zero (rc=${rc}, timeout=${timeout_sec}s): ${bin_path}"
    return 1
  fi

  if grep -Fq "trying file=${tmpdir}/lib/libQt5Core.so.5" "${ld_debug_log}" \
     && ! grep -Fq "calling init: ${qt_lib_dir}/libQt5Core.so.5" "${ld_debug_log}"; then
    if grep -Fq "calling init: ${tmpdir}/lib/libQt5Core.so.5" "${ld_debug_log}"; then
      log_pass "lgpl-replace: LGPLv3 s.4(d)(1) verified — libQt5Core.so.5 loaded from relocated LD_LIBRARY_PATH (${tmpdir}/lib)"
      return 0
    fi
  fi

  log_fail "lgpl-replace: libQt5Core.so.5 did NOT resolve from relocated directory ${tmpdir}/lib"
  grep -E 'libQt5Core\.so\.5' "${ld_debug_log}" >&2 || true
  return 1
}

run_mode_scenario() {
  local scenario="" distro="" arch_mode="path-a" qt_prefix="${DEFAULT_QT_PREFIX}" dry_run="0"
  while (( $# > 0 )); do
    case "$1" in
      --scenario) scenario="$2"; shift 2 ;;
      --distro) distro="$2"; shift 2 ;;
      --arch-mode) arch_mode="$2"; shift 2 ;;
      --qt-prefix) qt_prefix="$2"; shift 2 ;;
      --dry-run) dry_run="1"; shift ;;
      *) log_fail "Unknown option for --mode scenario: $1"; return 2 ;;
    esac
  done

  case "$distro" in
    focal|noble) ;;
    *) log_fail "--distro must be focal or noble (got '${distro}')"; return 2 ;;
  esac
  case "$arch_mode" in
    path-a|path-b) ;;
    *) log_fail "--arch-mode must be path-a or path-b (got '${arch_mode}')"; return 2 ;;
  esac

  local expected_openssl="1.1."
  local system_qt_ver="5.12.8"
  if [[ "$distro" == "noble" ]]; then
    expected_openssl="3."
    system_qt_ver="5.15.13"
  fi

  case "$scenario" in
    system-rviz)
      cat <<EOF
[SCENARIO] system-rviz | distro=${distro} (system Qt ${system_qt_ver}) | arch=${arch_mode}
  1. Source /opt/ros/noetic/setup.bash (+ /opt/xgc1/ros_ws/setup.bash if installed).
  2. Start roscore + xvfb-run -a env QT_DEBUG_PLUGINS=1 /opt/ros/noetic/bin/rviz (with AerialMapDisplay config).
  3. Run: ${SCRIPT_NAME} --mode maps --pid <RVIZ_PID> --expected-qt-prefix ${SYSTEM_QT_CANONICAL}
  4. Run: ${SCRIPT_NAME} --mode plugins --log <RVIZ_PLUGIN_LOG> --expected-qt-prefix ${SYSTEM_QT_CANONICAL}
  PASS criterion: ZERO mappings or plugins under ${qt_prefix}; AerialMapDisplay instantiates without ABI error.
EOF
      ;;
    xgc1-standalone)
      cat <<EOF
[SCENARIO] xgc1-standalone | distro=${distro} (OpenSSL ${expected_openssl}x) | arch=${arch_mode}
  1. Inject hostile desktop env: QT_PLUGIN_PATH=${SYSTEM_QT_CANONICAL}/qt5/plugins QT_QPA_PLATFORMTHEME=gtk3 QT_IM_MODULE=fcitx
  2. Launch /usr/bin/xgc1 under xvfb-run with QT_DEBUG_PLUGINS=1 -> verify maps & plugins strictly under ${qt_prefix} (and ZERO librviz.so).
  3. Launch /usr/bin/xgc1-headless -> verify maps strictly under ${qt_prefix} with --forbid-gui (ZERO libQt5Gui/Widgets/XcbQpa).
  4. Verify TLS (QSslSocket::supportsSsl()==true, OpenSSL ${expected_openssl}x), SVG render, fontconfig, and LGPLv3 --mode lgpl-replace.
EOF
      ;;
    xgc1-with-rviz)
      local xrviz_prefix="${SYSTEM_QT_CANONICAL}"
      if [[ "$arch_mode" == "path-b" ]]; then
        xrviz_prefix="${qt_prefix}"
      fi
      cat <<EOF
[SCENARIO] xgc1-with-rviz | distro=${distro} (system Qt ${system_qt_ver}) | arch=${arch_mode}
  1. Inject hostile desktop env: QT_PLUGIN_PATH=${SYSTEM_QT_CANONICAL}/qt5/plugins QT_QPA_PLATFORMTHEME=gtk3 QT_IM_MODULE=fcitx
  2. Start roscore + /usr/bin/xgc1 under xvfb-run with QT_DEBUG_PLUGINS=1 and activate embedded XRviz view (incl. AerialMapDisplay).
  3. Run: ${SCRIPT_NAME} --mode maps --pid <XGC_PID> --expected-qt-prefix ${qt_prefix} --follow-children --child-expect xrviz=${xrviz_prefix} --child-expect gzclient=${SYSTEM_QT_CANONICAL} --child-expect plotjuggler=${SYSTEM_QT_CANONICAL}
  4. Run: ${SCRIPT_NAME} --mode plugins --log <XGC_PLUGIN_LOG> --expected-qt-prefix ${qt_prefix}
  5. Run: ${SCRIPT_NAME} --mode plugins --log <XRVIZ_PLUGIN_LOG> --expected-qt-prefix ${xrviz_prefix}
  PASS criterion: ZERO dual-Qt mappings in xgc OR xrviz; ZERO cross-prefix plugins; X11 window container embeds cleanly.
EOF
      ;;
    *)
      log_fail "--scenario must be system-rviz, xgc1-standalone, or xgc1-with-rviz (got '${scenario}')"
      return 2
      ;;
  esac

  if [[ "$dry_run" == "1" ]]; then
    log_pass "scenario(${scenario}/${distro}/${arch_mode}): dry-run plan emitted"
    return 0
  fi

  # Live execution requires container ROS/XGC1 environment
  if [[ ! -d "/opt/ros/noetic" ]]; then
    log_fail "scenario(${scenario}/${distro}): /opt/ros/noetic not installed on this host (use --dry-run or run inside clean Focal/Noble verification container)"
    return 1
  fi
  log_fail "scenario(${scenario}/${distro}): invoke live container runner with Xvfb + roscore wrapper (see plan above)"
  return 1
}

run_self_test() {
  local tmpdir
  tmpdir="$(mktemp -d /tmp/xgc-qt515-selftest.XXXXXX)"
  trap 'rm -rf "${tmpdir:-}"' RETURN

  local pass_count=0
  local fail_count=0

  assert_pass() {
    local name="$1"; shift
    if "$@" >/dev/null 2>&1; then
      log_pass "self-test ${name}"
      pass_count=$((pass_count + 1))
    else
      log_fail "self-test ${name} (expected PASS, got FAIL)"
      fail_count=$((fail_count + 1))
    fi
  }

  assert_fail() {
    local name="$1"; shift
    if "$@" >/dev/null 2>&1; then
      log_fail "self-test ${name} (expected FAIL-CLOSED, got PASS)"
      fail_count=$((fail_count + 1))
    else
      log_pass "self-test ${name} (correctly failed closed)"
      pass_count=$((pass_count + 1))
    fi
  }

  # Fixture 1: Clean single-Qt 5.15.19 maps
  cat >"${tmpdir}/clean_51519.maps" <<'EOF'
7f1000000000-7f1000500000 r-xp 00000000 08:01 101 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Core.so.5.15.19
7f1001000000-7f1001600000 r-xp 00000000 08:01 102 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Gui.so.5.15.19
7f1002000000-7f1002700000 r-xp 00000000 08:01 103 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Widgets.so.5.15.19
7f1003000000-7f1003100000 r-xp 00000000 08:01 104 /opt/xgc/toolchains/qt/5.15.19/plugins/platforms/libqxcb.so
7f1003200000-7f1003250000 r-xp 00000000 08:01 105 /opt/xgc/toolchains/qt/5.15.19/plugins/imageformats/libqsvg.so
EOF
  assert_pass "T1_clean_single_qt_51519_maps" \
    run_mode_maps --maps-file "${tmpdir}/clean_51519.maps" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19

  # Fixture 2: Dual-Qt collision (xrviz DT_RUNPATH leak: 5.15.19 + system libQt5OpenGL.so.5.15.13)
  cat >"${tmpdir}/dual_qt_collision.maps" <<'EOF'
7f1000000000-7f1000500000 r-xp 00000000 08:01 101 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Core.so.5.15.19
7f1002000000-7f1002700000 r-xp 00000000 08:01 103 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Widgets.so.5.15.19
7f1004000000-7f1004100000 r-xp 00000000 08:01 201 /usr/lib/x86_64-linux-gnu/libQt5OpenGL.so.5.15.13
EOF
  assert_fail "T2_dual_qt_collision_maps" \
    run_mode_maps --maps-file "${tmpdir}/dual_qt_collision.maps" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19

  # Fixture 3: Merged-/usr Noble system Qt normalization (/lib/... + /usr/lib/... = single system Qt)
  cat >"${tmpdir}/merged_usr_system_qt.maps" <<'EOF'
7f2000000000-7f2000500000 r-xp 00000000 08:01 301 /lib/x86_64-linux-gnu/libQt5Core.so.5.15.13
7f2001000000-7f2001600000 r-xp 00000000 08:01 302 /usr/lib/x86_64-linux-gnu/libQt5Widgets.so.5.15.13
7f2002000000-7f2002100000 r-xp 00000000 08:01 303 /usr/lib/x86_64-linux-gnu/qt5/plugins/platforms/libqxcb.so
EOF
  assert_pass "T3_merged_usr_system_qt_normalization" \
    run_mode_maps --maps-file "${tmpdir}/merged_usr_system_qt.maps" --expected-qt-prefix /usr/lib/x86_64-linux-gnu

  # Fixture 4: Single-Qt libs + leaked host GTK3 platformtheme plugin
  cat >"${tmpdir}/plugin_leak.maps" <<'EOF'
7f1000000000-7f1000500000 r-xp 00000000 08:01 101 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Core.so.5.15.19
7f1003000000-7f1003100000 r-xp 00000000 08:01 104 /opt/xgc/toolchains/qt/5.15.19/plugins/platforms/libqxcb.so
7f1005000000-7f1005050000 r-xp 00000000 08:01 401 /usr/lib/x86_64-linux-gnu/qt5/plugins/platformthemes/libqgtk3.so
EOF
  assert_fail "T4_leaked_host_gtk3_plugin_maps" \
    run_mode_maps --maps-file "${tmpdir}/plugin_leak.maps" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19

  # Fixture 5: Headless --forbid-gui catches libQt5Widgets.so.5.15.19
  assert_fail "T5_headless_forbid_gui_violation" \
    run_mode_maps --maps-file "${tmpdir}/clean_51519.maps" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19 --forbid-gui

  # Fixture 5b: Pure headless maps passes --forbid-gui
  cat >"${tmpdir}/clean_headless.maps" <<'EOF'
7f1000000000-7f1000500000 r-xp 00000000 08:01 101 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Core.so.5.15.19
7f1000600000-7f1000650000 r-xp 00000000 08:01 106 /opt/xgc/toolchains/qt/5.15.19/lib/libQt5Xml.so.5.15.19
EOF
  assert_pass "T5b_pure_headless_forbid_gui_pass" \
    run_mode_maps --maps-file "${tmpdir}/clean_headless.maps" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19 --forbid-gui

  # Fixture 6: Clean QT_DEBUG_PLUGINS=1 log
  cat >"${tmpdir}/clean_plugins.log" <<'EOF'
QFactoryLoader::QFactoryLoader() checking directory path "/opt/xgc/toolchains/qt/5.15.19/plugins/platforms" ...
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/platforms/libqxcb.so"
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/xcbglintegrations/libqxcb-glx-integration.so"
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/imageformats/libqsvg.so"
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/iconengines/libqsvgicon.so"
EOF
  assert_pass "T6_clean_qt_debug_plugins_log" \
    run_mode_plugins --log "${tmpdir}/clean_plugins.log" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19

  # Fixture 7: Contaminated QT_DEBUG_PLUGINS=1 log (host fcitx plugin + ABI mix error)
  cat >"${tmpdir}/bad_plugins.log" <<'EOF'
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/platforms/libqxcb.so"
loaded library "/usr/lib/x86_64-linux-gnu/qt5/plugins/platforminputcontexts/libfcitxplatforminputcontextplugin.so"
Cannot mix incompatible Qt library (5.15.13) with this library (5.15.19)
EOF
  assert_fail "T7_contaminated_qt_debug_plugins_log" \
    run_mode_plugins --log "${tmpdir}/bad_plugins.log" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19

  # Fixture 6b: Clean Qt plugins alongside bare/system QLibrary dlopen lines ("crypto", "ssl", "Xcursor")
  cat >"${tmpdir}/clean_plugins_with_qlibrary.log" <<'EOF'
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/platforms/libqoffscreen.so"
loaded library "crypto"
loaded library "ssl"
loaded library "Xcursor"
loaded library "/usr/lib/x86_64-linux-gnu/libXcursor.so.1"
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/sqldrivers/libqsqlite.so"
EOF
  assert_pass "T6b_qt_debug_plugins_with_bare_qlibrary" \
    run_mode_plugins --log "${tmpdir}/clean_plugins_with_qlibrary.log" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19

  # Fixture 7b: Custom QT_PLUGIN_PATH leak outside expected prefix still fails closed
  cat >"${tmpdir}/custom_plugin_leak.log" <<'EOF'
loaded library "/opt/xgc/toolchains/qt/5.15.19/plugins/platforms/libqoffscreen.so"
loaded library "/tmp/evil-qt/platformthemes/libqgtk3.so"
EOF
  assert_fail "T7b_custom_plugin_path_leak" \
    run_mode_plugins --log "${tmpdir}/custom_plugin_leak.log" --expected-qt-prefix /opt/xgc/toolchains/qt/5.15.19

  # Fixture 8: Scenario dry-run matrix (3 scenarios x 2 distros)
  local d s
  for d in focal noble; do
    for s in system-rviz xgc1-standalone xgc1-with-rviz; do
      assert_pass "T8_scenario_dryrun_${d}_${s}" \
        run_mode_scenario --scenario "$s" --distro "$d" --arch-mode path-a --dry-run
    done
  done

  if (( fail_count > 0 )); then
    log_fail "self-test summary: ${pass_count} passed, ${fail_count} failed"
    return 1
  fi
  log_pass "self-test summary: ${pass_count}/${pass_count} passed, 0 failed"
  return 0
}

main() {
  if (( $# == 0 )); then
    usage
    exit 2
  fi

  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --self-test)
      run_self_test
      exit $?
      ;;
    --mode)
      if (( $# < 2 )); then
        log_fail "--mode requires a value"
        exit 2
      fi
      local mode="$2"
      shift 2
      case "$mode" in
        static)       run_mode_static "$@" ;;
        maps)         run_mode_maps "$@" ;;
        plugins)      run_mode_plugins "$@" ;;
        lgpl-replace) run_mode_lgpl_replace "$@" ;;
        scenario)     run_mode_scenario "$@" ;;
        *)
          log_fail "Unknown mode: ${mode}"
          usage
          exit 2
          ;;
      esac
      ;;
    *)
      log_fail "Unknown argument: $1"
      usage
      exit 2
      ;;
  esac
}

main "$@"
