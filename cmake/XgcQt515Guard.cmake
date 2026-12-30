# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# XgcQt515Guard.cmake — Build-Time Qt 5.15.19 Prefix, Version, Tool & Include-Order Guard
#
# Intended install path inside xgc-qt515-dev:
#   /opt/xgc/toolchains/qt/5.15.19/lib/cmake/XgcQt515/XgcQt515Guard.cmake
#
# Guarantees enforced (fail-closed):
#   1. Exact Qt version 5.15.19 (rejects Noble system Qt 5.15.13, Focal 5.12.8, and Qt6).
#   2. Canonical toolchain prefix /opt/xgc/toolchains/qt/5.15.19 (rejects /usr and legacy /opt/xgc1/*).
#   3. Qt5::moc, Qt5::uic, Qt5::rcc tool binaries originate strictly from <prefix>/bin/.
#   4. Qt5 5.15.19 include directories precede any catkin or system Qt include directories,
#      and catkin_INCLUDE_DIRS are attached as SYSTEM PRIVATE.
#   5. Optional FORBID_GUI invariant for headless / ROS-core targets (blocks Qt5::Gui/Widgets/Svg/OpenGL).
#   6. Rejects -Wl,--disable-new-dtags (which emits DT_RPATH and breaks LGPLv3 s.4(d)(1) LD_LIBRARY_PATH override).

include_guard(GLOBAL)

set(XGC_QT515_REQUIRED_VERSION "5.15.19")
set(XGC_QT515_CANONICAL_PREFIX "/opt/xgc/toolchains/qt/5.15.19")

# Optional test-only chroot prefix (must be empty in production builds).
# Even when set, the suffix MUST remain /opt/xgc/toolchains/qt/5.15.19.
if(DEFINED XGC_QT515_TEST_ROOT AND NOT "${XGC_QT515_TEST_ROOT}" STREQUAL "")
  string(REGEX REPLACE "/+$" "" _xgc_qt_test_root "${XGC_QT515_TEST_ROOT}")
  set(XGC_QT515_EXPECTED_PREFIX "${_xgc_qt_test_root}${XGC_QT515_CANONICAL_PREFIX}")
else()
  set(XGC_QT515_EXPECTED_PREFIX "${XGC_QT515_CANONICAL_PREFIX}")
endif()

if(NOT DEFINED XGC_QT515_PREFIX OR "${XGC_QT515_PREFIX}" STREQUAL "")
  set(XGC_QT515_PREFIX "${XGC_QT515_EXPECTED_PREFIX}" CACHE PATH "Canonical XGC Qt 5.15.19 toolchain prefix")
endif()

function(_xgc_qt515_get_target_location target_name out_var)
  set(_loc "")
  foreach(_prop IN ITEMS IMPORTED_LOCATION IMPORTED_LOCATION_RELEASE IMPORTED_LOCATION_NOCONFIG IMPORTED_LOCATION_DEBUG IMPORTED_LOCATION_RELWITHDEBINFO)
    get_target_property(_cand "${target_name}" "${_prop}")
    if(_cand AND NOT "${_cand}" STREQUAL "_cand-NOTFOUND")
      set(_loc "${_cand}")
      break()
    endif()
  endforeach()
  set(${out_var} "${_loc}" PARENT_SCOPE)
endfunction()

function(_xgc_qt515_assert_under_prefix label raw_path expected_dir code)
  if("${raw_path}" STREQUAL "")
    message(FATAL_ERROR "[${code}] ${label} resolved to an empty path (expected under ${expected_dir})")
  endif()
  get_filename_component(_real_path "${raw_path}" REALPATH)
  get_filename_component(_real_expected "${expected_dir}" REALPATH)
  string(REGEX REPLACE "/+$" "" _real_expected "${_real_expected}")
  string(FIND "${_real_path}" "${_real_expected}/" _pos)
  if(NOT _pos EQUAL 0 AND NOT "${_real_path}" STREQUAL "${_real_expected}")
    message(FATAL_ERROR
      "[${code}] ${label} resolved outside canonical Qt 5.15.19 prefix!\n"
      "  actual:   ${_real_path} (raw: ${raw_path})\n"
      "  expected: ${_real_expected}/...")
  endif()
endfunction()

function(xgc_qt515_find_package)
  cmake_parse_arguments(ARG "" "" "COMPONENTS" ${ARGN})
  if(NOT ARG_COMPONENTS)
    message(FATAL_ERROR "[XGC_QT515_INVALID_CALL] xgc_qt515_find_package requires COMPONENTS <...>")
  endif()

  string(REGEX REPLACE "/+$" "" _norm_prefix "${XGC_QT515_PREFIX}")
  string(REGEX REPLACE "/+$" "" _norm_expected "${XGC_QT515_EXPECTED_PREFIX}")
  if(NOT "${_norm_prefix}" STREQUAL "${_norm_expected}")
    message(FATAL_ERROR
      "[XGC_QT515_PREFIX_MISMATCH] XGC_QT515_PREFIX must be canonical '${_norm_expected}', got '${_norm_prefix}'")
  endif()

  # Guard against pre-populated Qt5_DIR pointing at system Qt or legacy /opt/xgc1 prefix
  set(_expected_cmake_dir "${_norm_expected}/lib/cmake/Qt5")
  if(DEFINED Qt5_DIR AND NOT "${Qt5_DIR}" STREQUAL "" AND NOT "${Qt5_DIR}" STREQUAL "Qt5_DIR-NOTFOUND")
    _xgc_qt515_assert_under_prefix("Qt5_DIR" "${Qt5_DIR}" "${_expected_cmake_dir}" "XGC_QT515_PREFIX_MISMATCH")
  else()
    set(Qt5_DIR "${_expected_cmake_dir}" CACHE PATH "Pinned XGC Qt 5.15.19 CMake config dir" FORCE)
  endif()

  # Prevent silent fallback to system /usr/lib/*/cmake/Qt5
  find_package(Qt5 ${XGC_QT515_REQUIRED_VERSION} EXACT REQUIRED
    COMPONENTS ${ARG_COMPONENTS}
    PATHS "${_norm_expected}"
    NO_DEFAULT_PATH
  )

  # Double-check version variables (catches misconfigured mock/broken configs)
  if(NOT "${Qt5_VERSION}" STREQUAL "${XGC_QT515_REQUIRED_VERSION}")
    message(FATAL_ERROR
      "[XGC_QT515_VERSION_MISMATCH] Expected Qt5_VERSION=${XGC_QT515_REQUIRED_VERSION}, got '${Qt5_VERSION}'")
  endif()
  if(DEFINED Qt5Core_VERSION AND NOT "${Qt5Core_VERSION}" STREQUAL "${XGC_QT515_REQUIRED_VERSION}")
    message(FATAL_ERROR
      "[XGC_QT515_VERSION_MISMATCH] Expected Qt5Core_VERSION=${XGC_QT515_REQUIRED_VERSION}, got '${Qt5Core_VERSION}'")
  endif()

  # Verify Qt5Core & every requested component originate strictly under canonical prefix
  if(DEFINED Qt5Core_DIR)
    _xgc_qt515_assert_under_prefix("Qt5Core_DIR" "${Qt5Core_DIR}" "${_norm_expected}/lib/cmake" "XGC_QT515_PREFIX_MISMATCH")
  endif()

  set(_all_qt_inc_dirs "")
  foreach(_comp IN LISTS ARG_COMPONENTS)
    if(DEFINED Qt5${_comp}_DIR)
      _xgc_qt515_assert_under_prefix("Qt5${_comp}_DIR" "${Qt5${_comp}_DIR}" "${_norm_expected}/lib/cmake" "XGC_QT515_PREFIX_MISMATCH")
    endif()
    if(NOT TARGET Qt5::${_comp})
      message(FATAL_ERROR "[XGC_QT515_MISSING_TARGET] Imported target Qt5::${_comp} was not created")
    endif()
    _xgc_qt515_get_target_location("Qt5::${_comp}" _comp_loc)
    if(NOT "${_comp_loc}" STREQUAL "")
      _xgc_qt515_assert_under_prefix("Qt5::${_comp}" "${_comp_loc}" "${_norm_expected}/lib" "XGC_QT515_LIB_ORIGIN_MISMATCH")
    endif()
    if(DEFINED Qt5${_comp}_INCLUDE_DIRS)
      list(APPEND _all_qt_inc_dirs ${Qt5${_comp}_INCLUDE_DIRS})
    endif()
    get_target_property(_iface_incs "Qt5::${_comp}" INTERFACE_INCLUDE_DIRECTORIES)
    if(_iface_incs AND NOT "${_iface_incs}" STREQUAL "_iface_incs-NOTFOUND")
      list(APPEND _all_qt_inc_dirs ${_iface_incs})
    endif()
  endforeach()

  # Verify moc, rcc, and (when present / Widgets requested) uic originate strictly under <prefix>/bin/
  set(_required_tools "moc" "rcc")
  list(FIND ARG_COMPONENTS "Widgets" _has_widgets)
  if(NOT _has_widgets EQUAL -1 OR TARGET Qt5::uic)
    list(APPEND _required_tools "uic")
  endif()

  foreach(_tool IN LISTS _required_tools)
    if(NOT TARGET Qt5::${_tool})
      message(FATAL_ERROR "[XGC_QT515_TOOL_MISSING] Required build tool target Qt5::${_tool} not found")
    endif()
    _xgc_qt515_get_target_location("Qt5::${_tool}" _tool_loc)
    _xgc_qt515_assert_under_prefix("Qt5::${_tool}" "${_tool_loc}" "${_norm_expected}/bin" "XGC_QT515_TOOL_ORIGIN_MISMATCH")
  endforeach()

  # Ensure Qt5Core_VERSION_MAJOR / MINOR / PATCH exist, set DIRECTORY properties for
  # Focal CMake 3.16 cmQtAutoGenInitializer (AUTOGEN), and propagate all Qt5* variables
  # to the caller's variable scope.
  if(NOT DEFINED Qt5Core_VERSION OR "${Qt5Core_VERSION}" STREQUAL "")
    set(Qt5Core_VERSION "${XGC_QT515_REQUIRED_VERSION}")
  endif()
  if(NOT DEFINED Qt5_VERSION_MAJOR OR "${Qt5_VERSION_MAJOR}" STREQUAL "")
    set(Qt5_VERSION_MAJOR "5")
  endif()
  if(NOT DEFINED Qt5_VERSION_MINOR OR "${Qt5_VERSION_MINOR}" STREQUAL "")
    set(Qt5_VERSION_MINOR "15")
  endif()
  if(NOT DEFINED Qt5_VERSION_PATCH OR "${Qt5_VERSION_PATCH}" STREQUAL "")
    set(Qt5_VERSION_PATCH "19")
  endif()
  if(NOT DEFINED Qt5Core_VERSION_MAJOR OR "${Qt5Core_VERSION_MAJOR}" STREQUAL "")
    set(Qt5Core_VERSION_MAJOR "${Qt5_VERSION_MAJOR}")
  endif()
  if(NOT DEFINED Qt5Core_VERSION_MINOR OR "${Qt5Core_VERSION_MINOR}" STREQUAL "")
    set(Qt5Core_VERSION_MINOR "${Qt5_VERSION_MINOR}")
  endif()
  if(NOT DEFINED Qt5Core_VERSION_PATCH OR "${Qt5Core_VERSION_PATCH}" STREQUAL "")
    set(Qt5Core_VERSION_PATCH "${Qt5_VERSION_PATCH}")
  endif()

  set_property(DIRECTORY PROPERTY Qt5Core_VERSION_MAJOR "${Qt5Core_VERSION_MAJOR}")
  set_property(DIRECTORY PROPERTY Qt5Core_VERSION_MINOR "${Qt5Core_VERSION_MINOR}")

  get_cmake_property(_xgc_all_vars VARIABLES)
  foreach(_v IN LISTS _xgc_all_vars)
    if("${_v}" MATCHES "^Qt5(_|[A-Z])")
      set("${_v}" "${${_v}}" PARENT_SCOPE)
    endif()
  endforeach()

  list(REMOVE_DUPLICATES _all_qt_inc_dirs)
  set(XGC_QT515_INCLUDE_DIRS "${_all_qt_inc_dirs}" CACHE INTERNAL "Pinned Qt 5.15.19 include dirs")
  set(XGC_QT515_GUARD_VERIFIED TRUE CACHE INTERNAL "XgcQt515Guard verified")
endfunction()

function(xgc_qt515_verify_target_guards target_name)
  cmake_parse_arguments(ARG "FORBID_GUI" "" "" ${ARGN})

  if(NOT TARGET "${target_name}")
    message(FATAL_ERROR "[XGC_QT515_INVALID_TARGET] Target '${target_name}' does not exist")
  endif()

  string(REGEX REPLACE "/+$" "" _norm_expected "${XGC_QT515_EXPECTED_PREFIX}")
  get_filename_component(_real_expected "${_norm_expected}" REALPATH)

  # 1. Include-order invariant: NO system Qt5 include dir may appear ahead of canonical Qt 5.15.19 include dir
  get_target_property(_inc_dirs "${target_name}" INCLUDE_DIRECTORIES)
  if(_inc_dirs AND NOT "${_inc_dirs}" STREQUAL "_inc_dirs-NOTFOUND")
    set(_idx 0)
    set(_first_qt515_idx -1)
    set(_first_sysqt_idx -1)
    set(_first_sysqt_dir "")

    foreach(_dir IN LISTS _inc_dirs)
      # Strip generator expressions if plain path check is possible
      if("${_dir}" MATCHES "^\\$<")
        math(EXPR _idx "${_idx} + 1")
        continue()
      endif()
      get_filename_component(_real_dir "${_dir}" REALPATH)
      string(FIND "${_real_dir}" "${_real_expected}/include" _is_qt515)
      if(_is_qt515 EQUAL 0)
        if(_first_qt515_idx EQUAL -1)
          set(_first_qt515_idx ${_idx})
        endif()
      elseif("${_dir}" MATCHES "(^|/)(usr|usr/local)/include/([^/]+/)?qt5(/|$)" OR "${_real_dir}" MATCHES "(^|/)(usr|usr/local)/include/([^/]+/)?qt5(/|$)")
        if(_first_sysqt_idx EQUAL -1)
          set(_first_sysqt_idx ${_idx})
          set(_first_sysqt_dir "${_dir}")
        endif()
      endif()
      math(EXPR _idx "${_idx} + 1")
    endforeach()

    if(NOT _first_sysqt_idx EQUAL -1)
      if(_first_qt515_idx EQUAL -1 OR _first_sysqt_idx LESS _first_qt515_idx)
        message(FATAL_ERROR
          "[XGC_QT515_INCLUDE_ORDER_VIOLATION] Target '${target_name}' includes system Qt5 headers ahead of Qt 5.15.19!\n"
          "  system Qt5 include [${_first_sysqt_idx}]: ${_first_sysqt_dir}\n"
          "  canonical Qt 5.15.19 include index: ${_first_qt515_idx}\n"
          "  Fix: call xgc_qt515_apply_target_guards(${target_name} CATKIN_INCLUDE_DIRS ...)")
      endif()
    endif()
  endif()

  # 2. Optional FORBID_GUI invariant (headless / ROS core targets must NEVER link Qt5::Gui/Widgets/Svg/OpenGL)
  if(ARG_FORBID_GUI)
    set(_link_list "")
    foreach(_lprop IN ITEMS LINK_LIBRARIES INTERFACE_LINK_LIBRARIES)
      get_target_property(_ll "${target_name}" "${_lprop}")
      if(_ll AND NOT "${_ll}" STREQUAL "_ll-NOTFOUND")
        list(APPEND _link_list ${_ll})
      endif()
    endforeach()
    foreach(_lib IN LISTS _link_list)
      if("${_lib}" MATCHES "^Qt5::(Gui|Widgets|Svg|OpenGL)$" OR "${_lib}" MATCHES "libQt5(Gui|Widgets|Svg|OpenGL|XcbQpa)\\.so")
        message(FATAL_ERROR
          "[XGC_QT515_FORBID_GUI_VIOLATION] Headless target '${target_name}' links forbidden GUI Qt5 library '${_lib}'")
      endif()
    endforeach()
  endif()

  # 3. LGPLv3 DT_RUNPATH invariant: reject -Wl,--disable-new-dtags (forces DT_RPATH)
  set(_all_link_flags "${CMAKE_EXE_LINKER_FLAGS} ${CMAKE_SHARED_LINKER_FLAGS}")
  get_target_property(_t_link_opts "${target_name}" LINK_OPTIONS)
  if(_t_link_opts AND NOT "${_t_link_opts}" STREQUAL "_t_link_opts-NOTFOUND")
    string(JOIN " " _t_link_opts_str ${_t_link_opts})
    set(_all_link_flags "${_all_link_flags} ${_t_link_opts_str}")
  endif()
  if("${_all_link_flags}" MATCHES "--disable-new-dtags")
    message(FATAL_ERROR
      "[XGC_QT515_FORBIDDEN_DT_RPATH_FLAG] Target '${target_name}' passes --disable-new-dtags (emits DT_RPATH, breaking LGPLv3 s.4(d)(1) LD_LIBRARY_PATH override)")
  endif()
endfunction()

function(xgc_qt515_apply_target_guards target_name)
  cmake_parse_arguments(ARG "FORBID_GUI" "" "CATKIN_INCLUDE_DIRS" ${ARGN})

  if(NOT TARGET "${target_name}")
    message(FATAL_ERROR "[XGC_QT515_INVALID_TARGET] Target '${target_name}' does not exist")
  endif()

  # Prepend canonical Qt 5.15.19 include dirs BEFORE all other include dirs
  set(_qt_incs "${XGC_QT515_EXPECTED_PREFIX}/include")
  if(DEFINED XGC_QT515_INCLUDE_DIRS AND NOT "${XGC_QT515_INCLUDE_DIRS}" STREQUAL "")
    list(APPEND _qt_incs ${XGC_QT515_INCLUDE_DIRS})
  endif()
  list(REMOVE_DUPLICATES _qt_incs)
  target_include_directories("${target_name}" BEFORE PRIVATE ${_qt_incs})

  # Attach catkin include dirs strictly as SYSTEM PRIVATE (after Qt 5.15.19)
  if(ARG_CATKIN_INCLUDE_DIRS)
    target_include_directories("${target_name}" SYSTEM PRIVATE ${ARG_CATKIN_INCLUDE_DIRS})
  endif()

  if(ARG_FORBID_GUI)
    xgc_qt515_verify_target_guards("${target_name}" FORBID_GUI)
  else()
    xgc_qt515_verify_target_guards("${target_name}")
  endif()
endfunction()
