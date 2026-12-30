# XGC Qt 5.15.19 Toolchain (`xgc-qt515`)

Self-contained LGPLv3 Qt `5.15.19` (`qtbase` + `qtsvg` only) runtime and development Debian packages for Ubuntu `20.04` (Focal) and Ubuntu `24.04` (Noble) on `amd64`.

## Key Properties
- **Unified Prefix**: `/opt/xgc/toolchains/qt/5.15.19` (never modifies system Qt, `/usr`, `/etc/ld.so.conf.d`, or global `QT_PLUGIN_PATH`).
- **Two Split Packages**:
  - `xgc-qt515-runtime`: shared libraries (`libQt5*.so.5*`, `DT_RUNPATH=$ORIGIN`), required XCB/offscreen/image/SVG/input-context plugins (`DT_RUNPATH=$ORIGIN/../../lib`), and `/usr/share/doc/xgc-qt515-runtime/{copyright,THIRD_PARTY_NOTICES.txt,CCS_MANIFEST.txt,checksums.sha256,config.summary}`.
  - `xgc-qt515-dev`: headers, CMake targets, `pkg-config` `.pc`, host build tools (`qmake`, `moc`, `uic`, `rcc`, `qlalr`, `qvkgen`, `syncqt.pl` under `GPL-3.0-only WITH Qt-GPL-exception-1.0`), `mkspecs`, separate aggregate `XgcQt515Guard.cmake`, and embedded Complete Corresponding Source under `/usr/share/xgc-qt515/corresponding-source/`, strictly pinned to `xgc-qt515-runtime (= ${binary:Version})`.
- **Zero ROS Dependency**: Completely independent of ROS, catkin, RViz, or Gazebo.
- **Strict License Boundary & Durable Anonymous CCS**:
  - Upstream Qt `5.15.19` (`qtbase` + `qtsvg`) and its Corresponding Source build/install scripts remain strictly under upstream `LGPL-3.0-only OR (GPL-3.0-only WITH Qt-GPL-exception-1.0)` with zero noncommercial restriction.
  - Independent XGC original tools, consumer guards (`cmake/XgcQt515Guard.cmake`), and verification suites are licensed under `LicenseRef-XGC-NonCommercial-1.0`. See `LICENSE` and `THIRD_PARTY_NOTICES.md` for the exact enumerated file-path split.
  - Complete Corresponding Source (both verified `.tar.xz` tarballs + exact build/packaging recipes + `config.summary` + `CCS_SHA256SUMS`) is embedded directly inside `xgc-qt515-dev` and anonymously fetchable from `https://apt.xgroundcontrol.com` and `https://github.com/XGroundControl/xgc-qt515`.

## Offline Verification (Zero Qt Source Compilation)
```bash
bash scripts/verify-offline-pipeline.sh
```
