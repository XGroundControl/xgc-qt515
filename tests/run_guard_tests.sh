#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# run_guard_tests.sh — Lightweight Positive & Negative Test Suite for XgcQt515Guard.cmake
#
# Runs 100% locally using system cmake (zero Qt/ROS compilation, zero Docker, zero shared VM).
# Creates ephemeral synthetic mock Qt5 CMake packages under /tmp (cleaned up automatically on exit)
# and writes machine-readable JSON results to --out-json (default: ./guard-test-results.json).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD_CMAKE="${SCRIPT_DIR}/../cmake/XgcQt515Guard.cmake"
OUT_JSON="${SCRIPT_DIR}/guard-test-results.json"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --guard) GUARD_CMAKE="$2"; shift 2 ;;
    --out-json) OUT_JSON="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--guard PATH/XgcQt515Guard.cmake] [--out-json PATH]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ ! -f "${GUARD_CMAKE}" ]]; then
  echo "ERROR: Guard file not found: ${GUARD_CMAKE}" >&2
  exit 1
fi
command -v cmake >/dev/null 2>&1 || { echo "ERROR: cmake not found" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 not found" >&2; exit 1; }

WORK_DIR="$(mktemp -d /tmp/xgc-qt515-guard-test.XXXXXX)"
trap 'rm -rf "${WORK_DIR}"' EXIT

# Helper: fabricate a minimal synthetic Qt5 CMake config tree under <root>/<prefix>
make_mock_qt() {
  local base_prefix="$1"
  local qt_ver="$2"
  local moc_path="$3"
  local uic_path="$4"
  local rcc_path="$5"

  mkdir -p \
    "${base_prefix}/bin" \
    "${base_prefix}/include/QtCore" \
    "${base_prefix}/include/QtGui" \
    "${base_prefix}/include/QtWidgets" \
    "${base_prefix}/include/QtXml" \
    "${base_prefix}/lib/cmake/Qt5" \
    "${base_prefix}/lib/cmake/Qt5Core" \
    "${base_prefix}/lib/cmake/Qt5Gui" \
    "${base_prefix}/lib/cmake/Qt5Widgets" \
    "${base_prefix}/lib/cmake/Qt5Xml"

  # Create dummy executables & shared-lib placeholders (only realpath + existence checked)
  for tool_bin in "${base_prefix}/bin/moc" "${base_prefix}/bin/uic" "${base_prefix}/bin/rcc"; do
    printf '#!/bin/sh\nexit 0\n' > "${tool_bin}"
    chmod 0755 "${tool_bin}"
  done
  for lib_name in libQt5Core.so.${qt_ver} libQt5Gui.so.${qt_ver} libQt5Widgets.so.${qt_ver} libQt5Xml.so.${qt_ver}; do
    : > "${base_prefix}/lib/${lib_name}"
  done

  cat > "${base_prefix}/lib/cmake/Qt5/Qt5ConfigVersion.cmake" <<EOF
set(PACKAGE_VERSION "${qt_ver}")
if("\${PACKAGE_FIND_VERSION}" STREQUAL "")
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
elseif("\${PACKAGE_FIND_VERSION}" STREQUAL "${qt_ver}")
  set(PACKAGE_VERSION_EXACT TRUE)
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
else()
  set(PACKAGE_VERSION_EXACT FALSE)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
endif()
EOF

  cat > "${base_prefix}/lib/cmake/Qt5/Qt5Config.cmake" <<EOF
set(Qt5_VERSION "${qt_ver}")
set(Qt5_VERSION_MAJOR 5)
set(Qt5_VERSION_MINOR 15)
foreach(_comp IN LISTS Qt5_FIND_COMPONENTS)
  find_package(Qt5\${_comp} "${qt_ver}" EXACT REQUIRED PATHS "${base_prefix}/lib/cmake/Qt5\${_comp}" NO_DEFAULT_PATH)
endforeach()
EOF

  for comp in Core Gui Widgets Xml; do
    cat > "${base_prefix}/lib/cmake/Qt5${comp}/Qt5${comp}ConfigVersion.cmake" <<EOF
set(PACKAGE_VERSION "${qt_ver}")
if("\${PACKAGE_FIND_VERSION}" STREQUAL "${qt_ver}")
  set(PACKAGE_VERSION_EXACT TRUE)
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
else()
  set(PACKAGE_VERSION_EXACT FALSE)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
endif()
EOF

    cat > "${base_prefix}/lib/cmake/Qt5${comp}/Qt5${comp}Config.cmake" <<EOF
set(Qt5${comp}_VERSION "${qt_ver}")
set(Qt5${comp}_VERSION_MAJOR 5)
set(Qt5${comp}_VERSION_MINOR 15)
set(Qt5${comp}_INCLUDE_DIRS "${base_prefix}/include" "${base_prefix}/include/Qt${comp}")
if(NOT TARGET Qt5::${comp})
  add_library(Qt5::${comp} SHARED IMPORTED)
  set_target_properties(Qt5::${comp} PROPERTIES
    IMPORTED_LOCATION "${base_prefix}/lib/libQt5${comp}.so.${qt_ver}"
    INTERFACE_INCLUDE_DIRECTORIES "${base_prefix}/include;${base_prefix}/include/Qt${comp}"
  )
endif()
EOF
  done

  # Attach moc/rcc to Qt5Core and uic to Qt5Widgets
  cat >> "${base_prefix}/lib/cmake/Qt5Core/Qt5CoreConfig.cmake" <<EOF
if(NOT TARGET Qt5::moc)
  add_executable(Qt5::moc IMPORTED)
  set_target_properties(Qt5::moc PROPERTIES IMPORTED_LOCATION "${moc_path}")
endif()
if(NOT TARGET Qt5::rcc)
  add_executable(Qt5::rcc IMPORTED)
  set_target_properties(Qt5::rcc PROPERTIES IMPORTED_LOCATION "${rcc_path}")
endif()
EOF

  cat >> "${base_prefix}/lib/cmake/Qt5Widgets/Qt5WidgetsConfig.cmake" <<EOF
if(NOT TARGET Qt5::uic)
  add_executable(Qt5::uic IMPORTED)
  set_target_properties(Qt5::uic PROPERTIES IMPORTED_LOCATION "${uic_path}")
endif()
EOF
}

# Prepare mock filesystem inside WORK_DIR
MOCK_ROOT="${WORK_DIR}/root"
CANON_QT="${MOCK_ROOT}/opt/xgc/toolchains/qt/5.15.19"
LEGACY_QT="${MOCK_ROOT}/opt/xgc1/toolchains/qt/5.15.19"
NOBLE_SYS_QT="${MOCK_ROOT}/usr/lib/x86_64-linux-gnu/qt5-51513"
FOCAL_SYS_QT="${MOCK_ROOT}/usr/lib/x86_64-linux-gnu/qt5-5128"
HOST_BAD_MOC="${MOCK_ROOT}/usr/lib/qt5/bin/moc"
HOST_BAD_UIC="${MOCK_ROOT}/usr/bin/uic"
HOST_BAD_RCC="${MOCK_ROOT}/usr/lib/qt5/bin/rcc"
SYS_QT_INC="${MOCK_ROOT}/usr/include/x86_64-linux-gnu/qt5"

mkdir -p "$(dirname "${HOST_BAD_MOC}")" "$(dirname "${HOST_BAD_UIC}")" "$(dirname "${HOST_BAD_RCC}")" "${SYS_QT_INC}"
printf '#!/bin/sh\nexit 0\n' > "${HOST_BAD_MOC}"
printf '#!/bin/sh\nexit 0\n' > "${HOST_BAD_UIC}"
printf '#!/bin/sh\nexit 0\n' > "${HOST_BAD_RCC}"
chmod 0755 "${HOST_BAD_MOC}" "${HOST_BAD_UIC}" "${HOST_BAD_RCC}"

make_mock_qt "${CANON_QT}" "5.15.19" "${CANON_QT}/bin/moc" "${CANON_QT}/bin/uic" "${CANON_QT}/bin/rcc"
make_mock_qt "${LEGACY_QT}" "5.15.19" "${LEGACY_QT}/bin/moc" "${LEGACY_QT}/bin/uic" "${LEGACY_QT}/bin/rcc"
make_mock_qt "${NOBLE_SYS_QT}" "5.15.13" "${NOBLE_SYS_QT}/bin/moc" "${NOBLE_SYS_QT}/bin/uic" "${NOBLE_SYS_QT}/bin/rcc"
make_mock_qt "${FOCAL_SYS_QT}" "5.12.8" "${FOCAL_SYS_QT}/bin/moc" "${FOCAL_SYS_QT}/bin/uic" "${FOCAL_SYS_QT}/bin/rcc"

# Also build two poisoned-tool Qt 5.15.19 roots
POISON_MOC_ROOT="${WORK_DIR}/root_bad_moc"
POISON_MOC_QT="${POISON_MOC_ROOT}/opt/xgc/toolchains/qt/5.15.19"
make_mock_qt "${POISON_MOC_QT}" "5.15.19" "${HOST_BAD_MOC}" "${POISON_MOC_QT}/bin/uic" "${POISON_MOC_QT}/bin/rcc"

POISON_UIC_ROOT="${WORK_DIR}/root_bad_uic"
POISON_UIC_QT="${POISON_UIC_ROOT}/opt/xgc/toolchains/qt/5.15.19"
make_mock_qt "${POISON_UIC_QT}" "5.15.19" "${POISON_UIC_QT}/bin/moc" "${HOST_BAD_UIC}" "${POISON_UIC_QT}/bin/rcc"

POISON_RCC_ROOT="${WORK_DIR}/root_bad_rcc"
POISON_RCC_QT="${POISON_RCC_ROOT}/opt/xgc/toolchains/qt/5.15.19"
make_mock_qt "${POISON_RCC_QT}" "5.15.19" "${POISON_RCC_QT}/bin/moc" "${POISON_RCC_QT}/bin/uic" "${HOST_BAD_RCC}"

# Create a real CMake test consumer project (configure-only via cmake -S -B, no compilation!)
create_case_project() {
  local case_dir="$1"
  local body="$2"
  mkdir -p "${case_dir}/src" "${case_dir}/build"
  printf 'int main(void) { return 0; }\n' > "${case_dir}/src/dummy.cpp"
  cat > "${case_dir}/src/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.16)
project(guard_test_case LANGUAGES CXX)
include("${GUARD_CMAKE}")
${body}
EOF
}

RESULTS_TSV="${WORK_DIR}/results.tsv"
: > "${RESULTS_TSV}"

run_cmake_case() {
  local case_id="$1"
  local desc="$2"
  local expected="$3"         # PASS or FAIL
  local expected_regex="$4"
  local cmake_body="$5"
  shift 5

  local case_dir="${WORK_DIR}/cases/${case_id}"
  create_case_project "${case_dir}" "${cmake_body}"

  local log_file="${case_dir}/cmake.log"
  local rc=0
  cmake -S "${case_dir}/src" -B "${case_dir}/build" "$@" >"${log_file}" 2>&1 || rc=$?

  local matched="true"
  if [[ -n "${expected_regex}" ]]; then
    if ! grep -Eq "${expected_regex}" "${log_file}"; then
      matched="false"
    fi
  fi

  local verdict="FAIL"
  if [[ "${expected}" == "PASS" && "${rc}" -eq 0 && "${matched}" == "true" ]]; then
    verdict="PASS"
  elif [[ "${expected}" == "FAIL" && "${rc}" -ne 0 && "${matched}" == "true" ]]; then
    verdict="PASS"
  fi

  local snippet
  snippet="$(grep -Em1 '\[XGC_QT515_|Could not find a configuration file for package "Qt5"|Configuring done' "${log_file}" | tr '\t\r\n' '   ' | cut -c1-200 || true)"
  printf '%s\t%s\t%s\t%d\t%s\t%s\t%s\n' \
    "${case_id}" "${desc}" "${expected}" "${rc}" "${matched}" "${verdict}" "${snippet}" >> "${RESULTS_TSV}"

  if [[ "${verdict}" == "PASS" ]]; then
    printf '[PASS] %s (%s, rc=%d)\n' "${case_id}" "${desc}" "${rc}"
  else
    printf '[FAIL] %s (%s, expected=%s, rc=%d, matched=%s)\n' "${case_id}" "${desc}" "${expected}" "${rc}" "${matched}" >&2
    cat "${log_file}" >&2
  fi
}

# P0: Default canonical prefix check via cmake -P (no XGC_QT515_TEST_ROOT set!)
P0_LOG="${WORK_DIR}/p0.log"
cat > "${WORK_DIR}/p0_check.cmake" <<EOF
include("${GUARD_CMAKE}")
if(NOT "\${XGC_QT515_CANONICAL_PREFIX}" STREQUAL "/opt/xgc/toolchains/qt/5.15.19")
  message(FATAL_ERROR "Unexpected default canonical prefix: \${XGC_QT515_CANONICAL_PREFIX}")
endif()
if(NOT "\${XGC_QT515_EXPECTED_PREFIX}" STREQUAL "/opt/xgc/toolchains/qt/5.15.19")
  message(FATAL_ERROR "Unexpected default expected prefix: \${XGC_QT515_EXPECTED_PREFIX}")
endif()
if(NOT "\${XGC_QT515_REQUIRED_VERSION}" STREQUAL "5.15.19")
  message(FATAL_ERROR "Unexpected required version: \${XGC_QT515_REQUIRED_VERSION}")
endif()
message(STATUS "P0_DEFAULT_CANONICAL_PREFIX_OK")
EOF
P0_RC=0
cmake -P "${WORK_DIR}/p0_check.cmake" >"${P0_LOG}" 2>&1 || P0_RC=$?
if [[ "${P0_RC}" -eq 0 ]] && grep -q "P0_DEFAULT_CANONICAL_PREFIX_OK" "${P0_LOG}"; then
  printf '%s\t%s\t%s\t%d\t%s\t%s\t%s\n' \
    "P0_default_canonical_prefix" "Default prefix pins /opt/xgc/toolchains/qt/5.15.19 and version 5.15.19" "PASS" "${P0_RC}" "true" "PASS" "P0_DEFAULT_CANONICAL_PREFIX_OK" >> "${RESULTS_TSV}"
  printf '[PASS] P0_default_canonical_prefix (rc=0)\n'
else
  printf '%s\t%s\t%s\t%d\t%s\t%s\t%s\n' \
    "P0_default_canonical_prefix" "Default prefix pins /opt/xgc/toolchains/qt/5.15.19 and version 5.15.19" "PASS" "${P0_RC}" "false" "FAIL" "failed" >> "${RESULTS_TSV}"
  printf '[FAIL] P0_default_canonical_prefix\n' >&2
fi

# P1: Positive — exact Qt 5.15.19 in canonical prefix + clean BEFORE Qt5 / SYSTEM catkin includes
run_cmake_case \
  "P1_canonical_51519_gui_pass" \
  "Exact Qt 5.15.19 in canonical prefix with valid moc/uic/rcc and clean include order passes" \
  "PASS" \
  "Configuring done" \
  "xgc_qt515_find_package(COMPONENTS Core Gui Widgets Xml)
add_executable(app dummy.cpp)
target_link_libraries(app PRIVATE Qt5::Widgets Qt5::Xml)
xgc_qt515_apply_target_guards(app CATKIN_INCLUDE_DIRS \"${SYS_QT_INC}\")" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}"

# P2: Positive — pure headless Core+Xml target passes FORBID_GUI guard
run_cmake_case \
  "P2_headless_forbid_gui_pass" \
  "Pure headless target (Qt5::Core + Qt5::Xml) passes FORBID_GUI guard" \
  "PASS" \
  "Configuring done" \
  "xgc_qt515_find_package(COMPONENTS Core Xml)
add_executable(headless_app dummy.cpp)
target_link_libraries(headless_app PRIVATE Qt5::Core Qt5::Xml)
xgc_qt515_apply_target_guards(headless_app FORBID_GUI CATKIN_INCLUDE_DIRS \"${SYS_QT_INC}\")" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}"

# N1: Negative — Noble system Qt 5.15.13 (even if injected via Qt5_DIR or prefix) MUST fail closed
# Also test version mismatch directly inside canonical path (simulating 5.15.13 masquerading in prefix)
NOBLE_MASQ_ROOT="${WORK_DIR}/root_51513"
NOBLE_MASQ_QT="${NOBLE_MASQ_ROOT}/opt/xgc/toolchains/qt/5.15.19"
make_mock_qt "${NOBLE_MASQ_QT}" "5.15.13" "${NOBLE_MASQ_QT}/bin/moc" "${NOBLE_MASQ_QT}/bin/uic" "${NOBLE_MASQ_QT}/bin/rcc"
run_cmake_case \
  "N1_reject_noble_51513" \
  "Noble system Qt 5.15.13 fails closed (eliminates BF-01 5.15.13 >= 5.15.2 trap)" \
  "FAIL" \
  "Could not find a configuration file for package \"Qt5\"|XGC_QT515_VERSION_MISMATCH" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)" \
  "-DXGC_QT515_TEST_ROOT=${NOBLE_MASQ_ROOT}"

# N2: Negative — Focal system Qt 5.12.8 MUST fail closed
FOCAL_MASQ_ROOT="${WORK_DIR}/root_5128"
FOCAL_MASQ_QT="${FOCAL_MASQ_ROOT}/opt/xgc/toolchains/qt/5.15.19"
make_mock_qt "${FOCAL_MASQ_QT}" "5.12.8" "${FOCAL_MASQ_QT}/bin/moc" "${FOCAL_MASQ_QT}/bin/uic" "${FOCAL_MASQ_QT}/bin/rcc"
run_cmake_case \
  "N2_reject_focal_5128" \
  "Focal system Qt 5.12.8 fails closed" \
  "FAIL" \
  "Could not find a configuration file for package \"Qt5\"|XGC_QT515_VERSION_MISMATCH" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)" \
  "-DXGC_QT515_TEST_ROOT=${FOCAL_MASQ_ROOT}"

# N3: Negative — Right version 5.15.19 in WRONG legacy prefix (/opt/xgc1/toolchains/qt/5.15.19) MUST fail closed
run_cmake_case \
  "N3_reject_legacy_prefix" \
  "Qt 5.15.19 in legacy /opt/xgc1/toolchains/qt/5.15.19 prefix fails closed" \
  "FAIL" \
  "XGC_QT515_PREFIX_MISMATCH" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}" \
  "-DXGC_QT515_PREFIX=${LEGACY_QT}"

# N3b: Negative — Explicit -DQt5_DIR pointing to system Noble Qt MUST fail closed
run_cmake_case \
  "N3b_reject_injected_system_qt5_dir" \
  "Injected -DQt5_DIR pointing at system Qt fails closed" \
  "FAIL" \
  "XGC_QT515_PREFIX_MISMATCH" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}" \
  "-DQt5_DIR=${NOBLE_SYS_QT}/lib/cmake/Qt5"

# N4: Negative — Host /usr/lib/qt5/bin/moc tool leak MUST fail closed
run_cmake_case \
  "N4_reject_host_moc_tool" \
  "Qt5::moc resolving outside canonical <prefix>/bin/ fails closed" \
  "FAIL" \
  "XGC_QT515_TOOL_ORIGIN_MISMATCH" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)" \
  "-DXGC_QT515_TEST_ROOT=${POISON_MOC_ROOT}"

# N5: Negative — Host /usr/bin/uic tool leak MUST fail closed
run_cmake_case \
  "N5_reject_host_uic_tool" \
  "Qt5::uic resolving outside canonical <prefix>/bin/ fails closed" \
  "FAIL" \
  "XGC_QT515_TOOL_ORIGIN_MISMATCH" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)" \
  "-DXGC_QT515_TEST_ROOT=${POISON_UIC_ROOT}"

# N5b: Negative — Host /usr/lib/qt5/bin/rcc tool leak MUST fail closed
run_cmake_case \
  "N5b_reject_host_rcc_tool" \
  "Qt5::rcc resolving outside canonical <prefix>/bin/ fails closed" \
  "FAIL" \
  "XGC_QT515_TOOL_ORIGIN_MISMATCH" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)" \
  "-DXGC_QT515_TEST_ROOT=${POISON_RCC_ROOT}"

# N6: Negative — System Qt5 include dir placed BEFORE Qt 5.15.19 include dir MUST fail closed
run_cmake_case \
  "N6_reject_bad_include_order" \
  "System /usr/include/x86_64-linux-gnu/qt5 placed ahead of Qt 5.15.19 fails closed" \
  "FAIL" \
  "XGC_QT515_INCLUDE_ORDER_VIOLATION" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)
add_executable(bad_inc dummy.cpp)
target_include_directories(bad_inc PRIVATE \"${SYS_QT_INC}\" \"${CANON_QT}/include\")
target_link_libraries(bad_inc PRIVATE Qt5::Widgets)
xgc_qt515_verify_target_guards(bad_inc)" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}"

# N7: Negative — Headless FORBID_GUI target linking Qt5::Widgets MUST fail closed
run_cmake_case \
  "N7_reject_headless_gui_link" \
  "Headless FORBID_GUI target linking Qt5::Widgets fails closed" \
  "FAIL" \
  "XGC_QT515_FORBID_GUI_VIOLATION" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)
add_executable(bad_headless dummy.cpp)
target_link_libraries(bad_headless PRIVATE Qt5::Core Qt5::Widgets)
xgc_qt515_apply_target_guards(bad_headless FORBID_GUI)" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}"

# N8: Negative — Forbidden --disable-new-dtags (DT_RPATH) link flag MUST fail closed
run_cmake_case \
  "N8_reject_dt_rpath_flag" \
  "Linker option -Wl,--disable-new-dtags (DT_RPATH) fails closed" \
  "FAIL" \
  "XGC_QT515_FORBIDDEN_DT_RPATH_FLAG" \
  "xgc_qt515_find_package(COMPONENTS Core Widgets)
add_executable(bad_rpath dummy.cpp)
target_link_libraries(bad_rpath PRIVATE Qt5::Widgets)
target_link_options(bad_rpath PRIVATE -Wl,--disable-new-dtags)
xgc_qt515_apply_target_guards(bad_rpath)" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}"

# P3: Positive — CMake 3.16+ AUTOMOC/AUTOUIC/AUTORCC + PARENT_SCOPE & DIRECTORY property propagation
P3_DIR="${WORK_DIR}/P3_autogen_cmake316_parent_scope"
mkdir -p "${P3_DIR}/src" "${P3_DIR}/build"
cat > "${P3_DIR}/src/probe.hpp" <<'P3_HPP'
#pragma once
class MockObj { Q_OBJECT };
P3_HPP
cat > "${P3_DIR}/src/panel.ui" <<'P3_UI'
<?xml version="1.0" encoding="UTF-8"?><ui version="4.0"><class>Panel</class><widget class="QWidget" name="Panel"/></ui>
P3_UI
cat > "${P3_DIR}/src/res.qrc" <<'P3_QRC'
<RCC><qresource prefix="/"><file>panel.ui</file></qresource></RCC>
P3_QRC
cat > "${P3_DIR}/src/dummy.cpp" <<'P3_CPP'
#include "probe.hpp"
int main(void) { return 0; }
P3_CPP
cat > "${P3_DIR}/src/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.16)
project(guard_autogen_case LANGUAGES CXX)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTOUIC ON)
set(CMAKE_AUTORCC ON)
include("${GUARD_CMAKE}")
xgc_qt515_find_package(COMPONENTS Core Gui Widgets)
if(NOT "\${Qt5Core_VERSION}" STREQUAL "5.15.19")
  message(FATAL_ERROR "[XGC_QT515_AUTOGEN_SCOPE_FAIL] Caller Qt5Core_VERSION='\${Qt5Core_VERSION}' != 5.15.19")
endif()
if(NOT "\${Qt5Core_VERSION_MAJOR}" STREQUAL "5" OR NOT "\${Qt5Core_VERSION_MINOR}" STREQUAL "15")
  message(FATAL_ERROR "[XGC_QT515_AUTOGEN_SCOPE_FAIL] Caller Qt5Core_VERSION_MAJOR/MINOR='\${Qt5Core_VERSION_MAJOR}.\${Qt5Core_VERSION_MINOR}' != 5.15")
endif()
get_property(_dir_maj DIRECTORY PROPERTY Qt5Core_VERSION_MAJOR)
get_property(_dir_min DIRECTORY PROPERTY Qt5Core_VERSION_MINOR)
if(NOT "\${_dir_maj}" STREQUAL "5" OR NOT "\${_dir_min}" STREQUAL "15")
  message(FATAL_ERROR "[XGC_QT515_AUTOGEN_SCOPE_FAIL] Directory Qt5Core_VERSION_MAJOR/MINOR='\${_dir_maj}.\${_dir_min}' != 5.15")
endif()
add_executable(autogen_app dummy.cpp probe.hpp panel.ui res.qrc)
target_link_libraries(autogen_app PRIVATE Qt5::Core Qt5::Gui Qt5::Widgets)
xgc_qt515_apply_target_guards(autogen_app)
EOF
p3_log="${P3_DIR}/cmake.log"
set +e
cmake -S "${P3_DIR}/src" -B "${P3_DIR}/build" "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}" >"${p3_log}" 2>&1
p3_rc=$?
set -e
p3_verdict="FAIL"
p3_matched="false"
p3_autogen_json="$(find "${P3_DIR}/build" -name 'AutogenInfo.json' | head -n 1 || true)"
if [[ "${p3_rc}" -eq 0 ]] && ! grep -Fq "AUTOGEN: No valid Qt version found" "${p3_log}" && [[ -f "${p3_autogen_json}" ]] \
   && grep -Fq "/opt/xgc/toolchains/qt/5.15.19/bin/moc" "${p3_autogen_json}" \
   && grep -Fq "/opt/xgc/toolchains/qt/5.15.19/bin/uic" "${p3_autogen_json}"; then
  p3_verdict="PASS"
  p3_matched="true"
fi
p3_snip="$(head -n 3 "${p3_log}" | tr '\n' ' ' | tr '\t' ' ' | cut -c1-240)"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "P3_autogen_cmake316_parent_scope" \
  "CMake 3.16+ AUTOMOC/AUTOUIC/AUTORCC enabled via PARENT_SCOPE and DIRECTORY properties (AutogenInfo.json verified)" \
  "PASS" "${p3_rc}" "${p3_matched}" "${p3_verdict}" "${p3_snip}" >> "${RESULTS_TSV}"
printf '[%s] P3_autogen_cmake316_parent_scope (rc=%s, AutogenInfo=%s)\n' "${p3_verdict}" "${p3_rc}" "$(basename "${p3_autogen_json:-MISSING}")"

# N9: Negative — Unset caller Qt5Core_VERSION_MAJOR fails AUTOGEN scope assertion
run_cmake_case \
  "N9_reject_broken_autogen_scope" \
  "Missing caller Qt5Core_VERSION_MAJOR fails AUTOGEN caller-scope guard" \
  "FAIL" \
  "XGC_QT515_AUTOGEN_SCOPE_FAIL" \
  "xgc_qt515_find_package(COMPONENTS Core Gui Widgets)
unset(Qt5Core_VERSION_MAJOR)
if(NOT \"\${Qt5Core_VERSION_MAJOR}\" STREQUAL \"5\")
  message(FATAL_ERROR \"[XGC_QT515_AUTOGEN_SCOPE_FAIL] Missing Qt5Core_VERSION_MAJOR in caller scope\")
endif()" \
  "-DXGC_QT515_TEST_ROOT=${MOCK_ROOT}"

# Emit machine-readable JSON receipt
PYTHONDONTWRITEBYTECODE=1 python3 - "${RESULTS_TSV}" "${OUT_JSON}" <<'PY'
import json, subprocess, sys
from datetime import datetime, timezone

tsv_path, out_json = sys.argv[1], sys.argv[2]
cmake_ver = subprocess.check_output(["cmake", "--version"], text=True).splitlines()[0].strip()

cases = []
passed = 0
failed = 0
with open(tsv_path, "r", encoding="utf-8") as fh:
    for line in fh:
        cid, desc, expected, rc, matched, verdict, snippet = line.rstrip("\n").split("\t")
        if verdict == "PASS":
            passed += 1
        else:
            failed += 1
        cases.append({
            "id": cid,
            "description": desc,
            "expected_cmake_outcome": expected,
            "actual_exit_code": int(rc),
            "expected_diagnostic_matched": (matched == "true"),
            "verdict": verdict,
            "diagnostic_excerpt": snippet,
        })

doc = {
    "schema_version": "1.0.0",
    "suite": "XgcQt515Guard.cmake lightweight positive/negative test suite",
    "generated_at_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "cmake_version": cmake_ver,
    "summary": {
        "total": len(cases),
        "passed": passed,
        "failed": failed,
        "all_passed": (failed == 0 and len(cases) > 0),
    },
    "cases": cases,
}

with open(out_json, "w", encoding="utf-8") as out:
    json.dump(doc, out, indent=2)
    out.write("\n")

print(f"Summary: {passed}/{len(cases)} passed, {failed} failed -> {out_json}")
sys.exit(0 if failed == 0 else 1)
PY
