# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
cmake_minimum_required(VERSION 3.16)
project(xgc_qt515_tls_smoke LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(XGC_QT515_PREFIX "/opt/xgc/toolchains/qt/5.15.19" CACHE PATH "Canonical XGC Qt 5.15.19 toolchain prefix")
include("${XGC_QT515_PREFIX}/lib/cmake/XgcQt515/XgcQt515Guard.cmake")

xgc_qt515_find_package(COMPONENTS Core Gui Widgets Xml Svg Network)

add_executable(qt515_tls_smoke tls_smoke.cpp)
target_link_libraries(qt515_tls_smoke PRIVATE
  Qt5::Core
  Qt5::Gui
  Qt5::Widgets
  Qt5::Xml
  Qt5::Svg
  Qt5::Network
)
xgc_qt515_apply_target_guards(qt515_tls_smoke)
