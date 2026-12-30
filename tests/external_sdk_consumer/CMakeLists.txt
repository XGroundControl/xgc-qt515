# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
cmake_minimum_required(VERSION 3.16)
project(xgc_qt515_external_sdk_consumer LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTOUIC ON)
set(CMAKE_AUTORCC ON)

set(XGC_QT515_PREFIX "/opt/xgc/toolchains/qt/5.15.19" CACHE PATH "Canonical XGC Qt 5.15.19 toolchain prefix")
include("${XGC_QT515_PREFIX}/lib/cmake/XgcQt515/XgcQt515Guard.cmake")

xgc_qt515_find_package(COMPONENTS Core Gui Widgets Xml Svg Network Sql Test)

add_executable(external_sdk_probe
  main.cpp
  probe_widget.hpp
  probe_panel.ui
  probe_assets.qrc
)
target_link_libraries(external_sdk_probe PRIVATE
  Qt5::Core
  Qt5::Gui
  Qt5::Widgets
  Qt5::Xml
  Qt5::Svg
  Qt5::Network
  Qt5::Sql
  Qt5::Test
)
xgc_qt515_apply_target_guards(external_sdk_probe)
