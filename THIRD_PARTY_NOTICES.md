# Third-Party Notices and License Boundary (`xgc-qt515`)

## 1. Strict License Boundary by Exact Enumerated File Path
- **Scope A — Upstream Qt `5.15.19` (`qtbase` + `qtsvg`) & Required Corresponding Source Build/Install Control Scripts** (`LGPL-3.0-only OR (GPL-3.0-only WITH Qt-GPL-exception-1.0)`, ZERO noncommercial restriction):
  - `packaging/checksums.sha256`
  - `packaging/fetch-sources.sh`
  - `packaging/build-qt515.sh`
  - `packaging/package-debs.sh`
  - `packaging/build-debs-in-docker.sh`
  - `packaging/collect-qt-third-party-notices.py`
  - `packaging/debian/xgc-qt515-runtime.control.in`
  - `packaging/debian/xgc-qt515-dev.control.in`
  - `packaging/debian/copyright.in`
  - `ci/Dockerfile`
  - `ci/apt-host-focal.txt`
  - `ci/apt-host-noble.txt`
  - `licenses/COPYING.LGPL3`
  - `licenses/COPYING.GPL3`
  - `licenses/Qt-GPL-exception-1.0.txt`
- **Scope B — Independent XGC Original Tools, Consumer Guards & Verification Suites** (`LicenseRef-XGC-NonCommercial-1.0`; separate aggregate files not linked into Qt and not required to build or install Qt):
  - `cmake/XgcQt515Guard.cmake` (shipped in `xgc-qt515-dev` as a separate aggregate independent helper file)
  - `packaging/verify-qt515-debs.sh`, `packaging/verify-clean-runtime-in-docker.sh`, `packaging/verify-external-sdk-in-docker.sh`
  - `tests/CMakeLists.txt`, `tests/tls_smoke.cpp`, `tests/run_guard_tests.sh`, `tests/verify_lgplv3_swap.sh`, `tests/verify_single_qt_maps.sh`, `tests/external_sdk_consumer/*`
  - `scripts/verify-offline-pipeline.sh`
  - `.xgc2/scripts/check_package_compliance.sh`, `.xgc2/scripts/xgc2_artifact_manifest.py`
  - `.xgc2/release.yml` (exported as `.xgc2/product.yml`), `.xgc2/release/workflows/{ci-bootstrap-gate.yml,ci.yml,release.yml}`, `contracts/index.json`
  - `LICENSE`, `NOTICE`, `README.md`, `THIRD_PARTY_NOTICES.md`, `licenses/LicenseRef-XGC-NonCommercial-1.0.txt`

## 2. Upstream Qt 5.15.19 Libraries (`qtbase` + `qtsvg` only)
- **Upstream**: The Qt Company Ltd. and contributors
- **Runtime Libraries & Plugins (`xgc-qt515-runtime`)**: `LGPL-3.0-only OR GPL-3.0-only` (verbatim texts in `licenses/COPYING.LGPL3` and `licenses/COPYING.GPL3`)
- **Upstream Archive**: `https://download.qt.io/archive/qt/5.15/5.15.19/submodules/`
- **Obligations Reference**: `https://www.qt.io/development/open-source-lgpl-obligations`
- **Verified Source Tarballs (`packaging/checksums.sha256`)**:
  - `qtbase-everywhere-opensource-src-5.15.19.tar.xz` (`51,588,440` bytes, `SHA-256: 51e91c73abacab81e64efd01bf95794e79c0e605ad80947a024769f0dd620a32`)
  - `qtsvg-everywhere-opensource-src-5.15.19.tar.xz` (`1,867,700` bytes, `SHA-256: cabc95fc12fa84c92e95f08660742a0ce297e6db3deadbefbe7fbec4769b8c13`)
- **Excluded Modules**: Zero GPLv3-only Qt5 runtime modules (`QtCharts`, `QtDataVisualization`, `QtNetworkAuth`, `QtVirtualKeyboard`, `QtWebGL`, `QtQuick3D`) and zero `QtWayland`.

## 3. Itemized GPL-3.0-only Host Build Tools (`xgc-qt515-dev`)
The following upstream Qt `5.15.19` host build tools installed under `/opt/xgc/toolchains/qt/5.15.19/bin/` in `xgc-qt515-dev` are licensed strictly under **`GPL-3.0-only WITH Qt-GPL-exception-1.0`** (verbatim texts in `licenses/COPYING.GPL3` and `licenses/Qt-GPL-exception-1.0.txt`):
- `qmake`
- `moc`
- `uic`
- `rcc`
- `qlalr`
- `qvkgen`
- `syncqt.pl`

## 4. Bundled & System-Linked Third-Party Components Inside `qtbase` + `qtsvg`
At build/package time, `packaging/collect-qt-third-party-notices.py` inspects `config.summary` and all upstream `qt_attribution.json` files inside the unpacked Qt `5.15.19` source tree to emit the verified per-package `/usr/share/doc/xgc-qt515-{runtime,dev}/THIRD_PARTY_NOTICES.txt` (failing closed if any required bundled component is missing):
- **Required Bundled/Compiled `src/3rdparty/*` Components Verified at Package Time**:
  - `bundled-xcb-xinput` (`src/3rdparty/xcb/` — MIT / X11, enabled via `-bundled-xcb-xinput`)
  - `double-conversion` (`src/3rdparty/double-conversion/` — BSD-3-Clause)
  - `easing` (`src/3rdparty/easing/` — BSD-3-Clause)
  - `forkfd` (`src/3rdparty/forkfd/` — MIT)
  - `freebsd` (`src/corelib` / `src/3rdparty/freebsd` — BSD-2-Clause / BSD-3-Clause)
  - `md4` (`src/3rdparty/md4/` — Public Domain / RSA permissive)
  - `md5` (`src/3rdparty/md5/` — Public Domain / RSA permissive)
  - `sha1` (`src/3rdparty/sha1/` — Public Domain)
  - `sha3` (`src/3rdparty/sha3/` — CC0-1.0 / Public Domain)
  - `rfc6234` (`src/3rdparty/rfc6234/` — BSD-3-Clause / IETF Trust)
  - `tinycbor` (`src/3rdparty/tinycbor/` — MIT)
  - Additional compiled helpers when present in upstream `qt_attribution.json` (e.g., `md4c` MIT, `sRGB2014.icc` ICC permissive).
- **System-Linked Libraries (NOT bundled in `xgc-qt515`)**:
  - HarfBuzz (`-system-harfbuzz`), FreeType (`-system-freetype`), zlib (`-system-zlib`), libpng (`-system-libpng`), libjpeg-turbo (`-system-libjpeg`), PCRE2 (`-system-pcre`), SQLite3 (`-system-sqlite`), ICU (`-icu`), D-Bus (`-dbus-linked`), XKBCommon (`libxkbcommon`), and OpenSSL (`-openssl-linked`: OpenSSL 1.1 on Ubuntu 20.04 Focal, OpenSSL 3.0 on Ubuntu 24.04 Noble).

## 5. Durable Anonymous Complete Corresponding Source (CCS)
No email-only written offer is used. Complete Corresponding Source is distributed anonymously and durably alongside the binaries:
1. **Embedded in `xgc-qt515-dev`** under `/usr/share/xgc-qt515/corresponding-source/`: both SHA-256-verified upstream Qt `5.15.19` `.tar.xz` archives (`qtbase` + `qtsvg`), exact build/packaging scripts (`fetch-sources.sh`, `build-qt515.sh`, `package-debs.sh`, `build-debs-in-docker.sh`, `collect-qt-third-party-notices.py`, `checksums.sha256`, `debian/*.in`, `ci/Dockerfile`, `ci/apt-host-<suite>.txt`), `config.summary`, and `CCS_SHA256SUMS`.
2. **Anonymous Durable APT & Git Tag Mirror** (referenced in `/usr/share/doc/xgc-qt515-runtime/CCS_MANIFEST.txt` — never temporary CI run artifacts):
   - Same-version `xgc-qt515-dev` package on `https://apt.xgroundcontrol.com`: `apt-get download xgc-qt515-dev=<version>` and `https://apt.xgroundcontrol.com/pool/<suite>/main/x/xgc-qt515-dev/xgc-qt515-dev_<version>_amd64.deb`
   - Public repository release tag: `https://github.com/XGroundControl/xgc-qt515/tree/v<base_version>`
   - Canonical upstream Qt archive: `https://download.qt.io/archive/qt/5.15/5.15.19/submodules/`
