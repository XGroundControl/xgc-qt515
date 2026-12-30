#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Full offline verification suite for xgc-qt515 (ZERO Qt source compile, ZERO network, ZERO apt-get).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -f "${REPO_ROOT}/.xgc2/product.yml" ]]; then
  META_FILE="${REPO_ROOT}/.xgc2/product.yml"
elif [[ -f "${REPO_ROOT}/.xgc2/release.yml" ]]; then
  META_FILE="${REPO_ROOT}/.xgc2/release.yml"
else
  echo "[FAIL] Neither .xgc2/product.yml nor .xgc2/release.yml exists" >&2
  exit 1
fi

VERSION="$(awk '/^version:/ {print $2; exit}' "${META_FILE}")"
SOURCE_SHA="$(git -C "${REPO_ROOT}" rev-parse HEAD 2>/dev/null || echo '0000000000000000000000000000000000000000')"

TMP_BASE="/dev/shm"
[[ -d "${TMP_BASE}" && -w "${TMP_BASE}" ]] || TMP_BASE="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "${TMP_BASE}/root-qt515-h1-offline.XXXXXX")"
trap 'rm -rf "${WORK:-}"' EXIT

echo "=== [1/8] Running repository & script compliance checks ==="
bash "${REPO_ROOT}/.xgc2/scripts/check_package_compliance.sh"
python3 - "${REPO_ROOT}" <<'PY38_AUDIT'
from __future__ import annotations
import ast, re, sys
from pathlib import Path

root = Path(sys.argv[1])
PY39_ATTRS = {"removeprefix", "removesuffix", "is_relative_to", "readlink", "with_stem"}
PEP585_BUILTINS = {"list", "dict", "set", "frozenset", "tuple", "type"}

def extract_blocks(p: Path) -> list[tuple[str, str]]:
    text = p.read_text(encoding="utf-8", errors="replace")
    if p.suffix == ".py":
        return [(p.relative_to(root).as_posix(), text)]
    blocks: list[tuple[str, str]] = []
    lines = text.splitlines(keepends=True)
    i = 0
    while i < len(lines):
        # Join backslash-continued shell command lines to catch multi-line python3 ... <<'TAG'
        cmd_start = i
        joined = lines[i]
        while joined.rstrip().endswith("\\") and i + 1 < len(lines):
            i += 1
            joined += lines[i]
        m = re.search(r"\bpython3\b[\s\S]*<<-?\s*['\"]?([A-Za-z0-9_]+)['\"]?", joined)
        if m:
            tag = m.group(1)
            body: list[str] = []
            i += 1
            while i < len(lines) and lines[i].strip() != tag:
                body.append(lines[i])
                i += 1
            blocks.append((f"{p.relative_to(root).as_posix()}:L{cmd_start+1}<<{tag}", "".join(body)))
        i += 1
    return blocks

findings: list[str] = []
checked = 0
for p in sorted(root.rglob("*")):
    if ".git" in p.parts or not p.is_file():
        continue
    if p.suffix not in (".py", ".sh"):
        continue
    for label, code in extract_blocks(p):
        checked += 1
        try:
            tree = ast.parse(code, filename=label, feature_version=(3, 8))
        except SyntaxError as exc:
            findings.append(f"{label}: SyntaxError under Python 3.8: {exc}")
            continue
        has_future = any(
            isinstance(n, ast.ImportFrom) and n.module == "__future__"
            and any(a.name == "annotations" for a in n.names)
            for n in tree.body[:10]
        )
        ann_nodes: set[ast.AST] = set()
        for n in ast.walk(tree):
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)):
                if n.returns is not None:
                    ann_nodes.update(ast.walk(n.returns))
                for arg in n.args.posonlyargs + n.args.args + n.args.kwonlyargs + [n.args.vararg, n.args.kwarg]:
                    if arg and arg.annotation is not None:
                        ann_nodes.update(ast.walk(arg.annotation))
            elif isinstance(n, ast.AnnAssign) and n.annotation is not None:
                ann_nodes.update(ast.walk(n.annotation))
        for n in ast.walk(tree):
            if isinstance(n, ast.Attribute) and n.attr in PY39_ATTRS:
                findings.append(f"{label}:L{n.lineno}: Python 3.9+ attribute .{n.attr}()")
            if isinstance(n, ast.Subscript) and isinstance(n.value, ast.Name) and n.value.id in PEP585_BUILTINS:
                if n in ann_nodes:
                    if not has_future:
                        findings.append(f"{label}:L{n.lineno}: PEP 585 annotation {n.value.id}[...] missing future annotations")
                else:
                    findings.append(f"{label}:L{n.lineno}: PEP 585 runtime expression {n.value.id}[...]")
            if isinstance(n, ast.BinOp) and isinstance(n.op, ast.BitOr) and n in ann_nodes and not has_future:
                findings.append(f"{label}:L{n.lineno}: PEP 604 union annotation missing future annotations")
            if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in ("isinstance", "issubclass"):
                if len(n.args) >= 2 and any(isinstance(x, ast.BinOp) and isinstance(x.op, ast.BitOr) for x in ast.walk(n.args[1])):
                    findings.append(f"{label}:L{n.lineno}: PEP 604 isinstance/issubclass union unsupported in Python 3.8")

assert checked >= 10, f"Expected >=10 Python blocks, audited {checked}"
if findings:
    raise SystemExit("[FAIL] Python 3.8.10 compatibility violations:\n" + "\n".join(findings))
print(f"[PASS] Python 3.8.10 AST & PEP 585/604 compatibility verified across {checked} Python files/heredocs")
PY38_AUDIT

echo "=== [2/8] Running XgcQt515Guard.cmake 15-case positive/negative + CMake 3.16 AUTOGEN suite ==="
bash "${REPO_ROOT}/tests/run_guard_tests.sh" \
  --guard "${REPO_ROOT}/cmake/XgcQt515Guard.cmake" \
  --out-json "${WORK}/guard-results.json"

echo "=== [3/8] Running verify_single_qt_maps.sh --self-test (16 cases) ==="
bash "${REPO_ROOT}/tests/verify_single_qt_maps.sh" --self-test

echo "=== [4/8] Running verify_lgplv3_swap.sh --self-test (4 ELF cases: ok/rpath/exit42/timeout124) ==="
bash "${REPO_ROOT}/tests/verify_lgplv3_swap.sh" --self-test
bash "${REPO_ROOT}/packaging/verify-clean-runtime-in-docker.sh" --self-test-ldd-parser
# Verify Stage 2a --run-in-container env & CLI argument propagation for focal & noble + fail-closed missing/invalid checks
rt_script="${REPO_ROOT}/packaging/verify-clean-runtime-in-docker.sh"
grep -Fq -- '--distro "${DISTRO}" --arch "${ARCH}" --version "${VERSION}" --run-in-container' "${rt_script}" || {
  echo "[FAIL] verify-clean-runtime-in-docker.sh docker invocation must pass --distro/--arch/--version before --run-in-container" >&2; exit 1
}
focal_ctx="$(DISTRO=focal ARCH=amd64 VERSION="${VERSION}~focal" bash "${rt_script}" --run-in-container --dry-run-validate)"
grep -Fq "DISTRO=focal ARCH=amd64 VERSION=${VERSION}~focal EXPECTED_SSL=1.1. RT_DEB=/debs/xgc-qt515-runtime_${VERSION}~focal_amd64.deb" <<<"${focal_ctx}" || {
  echo "[FAIL] Stage 2a focal env propagation mismatch: ${focal_ctx}" >&2; exit 1
}
noble_ctx="$(env -u DISTRO -u ARCH -u VERSION bash "${rt_script}" --distro noble --arch amd64 --version "${VERSION}~noble" --run-in-container --dry-run-validate)"
grep -Fq "DISTRO=noble ARCH=amd64 VERSION=${VERSION}~noble EXPECTED_SSL=3. RT_DEB=/debs/xgc-qt515-runtime_${VERSION}~noble_amd64.deb" <<<"${noble_ctx}" || {
  echo "[FAIL] Stage 2a noble CLI propagation mismatch: ${noble_ctx}" >&2; exit 1
}
if env -u DISTRO -u VERSION bash "${rt_script}" --run-in-container --dry-run-validate >/dev/null 2>&1; then
  echo "[FAIL] Stage 2a --run-in-container failed to reject empty DISTRO/VERSION!" >&2; exit 1
fi
if env -u DISTRO -u VERSION bash "${rt_script}" --distro jammy --version "${VERSION}~jammy" --run-in-container --dry-run-validate >/dev/null 2>&1; then
  echo "[FAIL] Stage 2a --run-in-container failed to reject unsupported distro jammy!" >&2; exit 1
fi
echo "[PASS] Stage 2a --run-in-container env/CLI propagation & fail-closed checks PASSED (4/4: focal/1.1., noble/3., empty-fail, jammy-fail)"

echo "=== [5/8] Running build-qt515.sh config.summary check + collect-qt-third-party-notices.py positive/negative suite ==="
SYNTH_SRC="${WORK}/synthetic-qt-src"
mkdir -p "${SYNTH_SRC}/qtbase-everywhere-src-5.15.19/src/3rdparty" "${SYNTH_SRC}/qtsvg-everywhere-src-5.15.19/src/svg"
cat > "${WORK}/config.summary" <<'CFG_EOF'
Build options:
  Building shared libraries .............. yes
  Using new DTAGS ........................ yes
  Relocatable ............................ yes
Qt modules and options:
  Qt D-Bus directly linked to libdbus .... yes
Support enabled for:
  Using system zlib ...................... yes
  Zstandard support ...................... yes
Qt Core:
  DoubleConversion ....................... yes
    Using system DoubleConversion ........ yes
  GLib ................................... yes
  ICU .................................... yes
  PCRE2 .................................. yes
    Using system PCRE2 ................... yes
Qt Network:
  OpenSSL ................................ yes
    Qt directly linked to OpenSSL ........ yes
Qt Gui:
  FreeType ............................... yes
    Using system FreeType ................ yes
  HarfBuzz ............................... yes
    Using system HarfBuzz ................ yes
  Fontconfig ............................. yes
  Image formats:
    JPEG ................................. yes
      Using system libjpeg ............... yes
    PNG .................................. yes
      Using system libpng ................ yes
  Text formats:
    MarkdownReader ....................... yes
      Using system libmd4c ............... no
  xkbcommon .............................. yes
  X11 specific:
    XCB Xlib ............................. yes
QPA backends:
  XCB:
    Using system-provided xcb-xinput ..... no
    GL integrations:
      GLX Plugin ......................... yes
        XCB GLX .......................... yes
Qt Widgets:
  GTK+ ................................... no
Qt PrintSupport:
  CUPS ................................... no
Qt Sql Drivers:
  SQLite ................................. yes
    Using system provided SQLite ......... yes
CFG_EOF

bash "${REPO_ROOT}/packaging/build-qt515.sh" --check-summary-only "${WORK}/config.summary"

python3 - "${SYNTH_SRC}" <<'ATTR_PY'
import json, sys
from pathlib import Path

qtbase_3p = Path(sys.argv[1]) / "qtbase-everywhere-src-5.15.19" / "src" / "3rdparty"
qtsvg_svg = Path(sys.argv[1]) / "qtsvg-everywhere-src-5.15.19" / "src" / "svg"

entries = [
    ("xcb", "xcb-xinput", "XCB-XInput", "MIT", "Copyright (c) X.Org / XCB contributors"),
    ("double-conversion", "doubleconversion", "Double Conversion", "BSD-3-Clause", "Copyright (c) Google Inc."),
    ("easing", "easing", "Easing Equations", "BSD-3-Clause", "Copyright (c) Robert Penner"),
    ("md4", "md4", "MD4", "Public Domain", "Public Domain"),
    ("md4c", "md4c", "MD4C", "MIT", "Copyright (c) Martin Mitas"),
    ("md5", "md5", "MD5", "Public Domain", "Public Domain"),
    ("sha1", "sha1", "SHA-1", "Public Domain", "Public Domain"),
    ("sha3", "sha3_keccak", "SHA-3 Keccak", "CC0-1.0", "Keccak Team"),
    ("rfc6234", "rfc6234", "RFC 6234 SHA-2", "BSD-3-Clause", "Copyright (c) IETF Trust"),
    ("tinycbor", "tinycbor", "TinyCBOR", "MIT", "Copyright (c) Intel Corporation"),
]
for sub, cid, name, lic, cpy in entries:
    d = qtbase_3p / sub
    d.mkdir(parents=True, exist_ok=True)
    (d / "qt_attribution.json").write_text(json.dumps({
        "Id": cid, "Name": name, "LicenseId": lic, "License": lic, "Copyright": cpy,
    }, indent=2), encoding="utf-8")

forkfd_raw = (
    '{\n'
    '    "Id": "forkfd",\n'
    '    "Name": "forkfd",\n'
    '    "QDocModule": "qtcore",\n'
    '    "QtUsage": "Used on most Unix platforms in Qt Core.",\n'
    '    "Files": "No upstream; treat as final",\n'
    '    "Files": "forkfd.c forkfd.h forkfd_gcc.h",\n'
    '\n'
    '    "License": "MIT License",\n'
    '    "LicenseId": "MIT",\n'
    '    "LicenseFile": "LICENSE",\n'
    '    "Copyright": "Copyright (C) 2016 Intel Corporation\n'
    'Copyright (C) 2015 Klarälvdalens Datakonsult AB, a KDAB Group company, info@kdab.com"\n'
    '}\n'
)
(qtbase_3p / "forkfd").mkdir(parents=True, exist_ok=True)
(qtbase_3p / "forkfd" / "qt_attribution.json").write_bytes(forkfd_raw.encode("utf-8"))

freebsd_raw = (
    '{\n'
    '    "Id": "freebsd",\n'
    '    "Name": "FreeBSD strtoll and strtoull",\n'
    '    "QDocModule": "qtcore",\n'
    '    "QtUsage": "Used in Qt Core.",\n'
    '    "Files": "strtoll.c strtoull.c",\n'
    '\n'
    '    "Description": "strtoll() and strtoull() are functions for converting a string to (unsigned) long long integer.",\n'
    '    "Homepage": "https://github.com/freebsd/freebsd/",\n'
    '    "DownloadLocation": "https://github.com/freebsd/freebsd/tree/master/lib/libc/stdlib",\n'
    '    "Version": "upstream has complicated with std locales; do not update",\n'
    '    "Version": "18b29f3fb8abee5d57ed8f4a44f806bec7e0eeff",\n'
    '    "License": "BSD 3-clause \\"New\\" or \\"Revised\\" License",\n'
    '    "LicenseId": "BSD-3-Clause",\n'
    '    "LicenseFile": "LICENSE",\n'
    '    "Copyright": "Copyright (c) 1992, 1993 The Regents of the University of California.\n'
    'Copyright (c) 2011 The FreeBSD Foundation"\n'
    '}\n'
)
(qtbase_3p / "freebsd").mkdir(parents=True, exist_ok=True)
(qtbase_3p / "freebsd" / "qt_attribution.json").write_bytes(freebsd_raw.encode("utf-8"))

qtsvg_svg.mkdir(parents=True, exist_ok=True)
(qtsvg_svg / "qt_attribution.json").write_text(json.dumps({
    "Id": "xsvg", "Name": "XSVG", "LicenseId": "HPND-sell-variant", "License": "HPND", "Copyright": "Copyright (c) USC",
}, indent=2), encoding="utf-8")
ATTR_PY

python3 "${REPO_ROOT}/packaging/collect-qt-third-party-notices.py" \
  --qt-src-dir "${SYNTH_SRC}" \
  --config-summary "${WORK}/config.summary" \
  --out "${WORK}/notices-pos.txt"

# Verify exact verbatim multiline copyright bytes + accurate classification (md4c bundled, DoubleConversion/SQLite system-linked)
grep -Fq "Copyright (C) 2016 Intel Corporation" "${WORK}/notices-pos.txt"
grep -Fq "Copyright (C) 2015 Klarälvdalens Datakonsult AB, a KDAB Group company, info@kdab.com" "${WORK}/notices-pos.txt"
grep -Fq "Copyright (c) 1992, 1993 The Regents of the University of California." "${WORK}/notices-pos.txt"
grep -Fq "Copyright (c) 2011 The FreeBSD Foundation" "${WORK}/notices-pos.txt"
grep -Fq "[md4c]" "${WORK}/notices-pos.txt"
grep -Fq "DoubleConversion (system libdouble-conversion)" "${WORK}/notices-pos.txt"
grep -Fq "SQLite3 (-system-sqlite)" "${WORK}/notices-pos.txt"
if grep -Fq "[double-conversion]" "${WORK}/notices-pos.txt"; then
  echo "[FAIL] double-conversion wrongly classified as compiled/bundled when config.summary says system=yes!" >&2; exit 1
fi

cp -a "${SYNTH_SRC}" "${WORK}/src-neg-missing"
rm -rf "${WORK}/src-neg-missing/qtbase-everywhere-src-5.15.19/src/3rdparty/tinycbor"
if python3 "${REPO_ROOT}/packaging/collect-qt-third-party-notices.py" \
  --qt-src-dir "${WORK}/src-neg-missing" --config-summary "${WORK}/config.summary" --out "${WORK}/n1.txt" >/dev/null 2>&1; then
  echo "[FAIL] Collector did NOT fail closed on missing tinycbor!" >&2; exit 1
fi

cp -a "${SYNTH_SRC}" "${WORK}/src-neg-newline"
printf '{\n  "Id": "tinycbor",\n  "Name": "TinyCBOR",\n  "Copyright": "Line1\nLine2"\n}\n' \
  > "${WORK}/src-neg-newline/qtbase-everywhere-src-5.15.19/src/3rdparty/tinycbor/qt_attribution.json"
if python3 "${REPO_ROOT}/packaging/collect-qt-third-party-notices.py" \
  --qt-src-dir "${WORK}/src-neg-newline" --config-summary "${WORK}/config.summary" --out "${WORK}/n2.txt" >/dev/null 2>&1; then
  echo "[FAIL] Collector did NOT fail closed on unallowlisted raw newline JSON!" >&2; exit 1
fi

cp -a "${SYNTH_SRC}" "${WORK}/src-neg-malformed"
printf '{ invalid json\n' > "${WORK}/src-neg-malformed/qtbase-everywhere-src-5.15.19/src/3rdparty/tinycbor/qt_attribution.json"
if python3 "${REPO_ROOT}/packaging/collect-qt-third-party-notices.py" \
  --qt-src-dir "${WORK}/src-neg-malformed" --config-summary "${WORK}/config.summary" --out "${WORK}/n3.txt" >/dev/null 2>&1; then
  echo "[FAIL] Collector did NOT fail closed on malformed JSON!" >&2; exit 1
fi
echo "[PASS] config.summary check + collect-qt-third-party-notices.py positive/classification + 3 negative tests PASSED"

echo "=== [6/8] Building cross-linked synthetic-ELF staged Qt 5.15.19 tree in tmpfs (for real dpkg-shlibdeps) ==="
STAGE="${WORK}/staged-qt"
mkdir -p \
  "${STAGE}/bin" \
  "${STAGE}/include/QtCore" \
  "${STAGE}/include/QtSvg" \
  "${STAGE}/lib/cmake/Qt5" \
  "${STAGE}/lib/cmake/Qt5Core" \
  "${STAGE}/lib/cmake/Qt5Gui" \
  "${STAGE}/lib/cmake/Qt5Sql" \
  "${STAGE}/lib/pkgconfig" \
  "${STAGE}/mkspecs/linux-g++" \
  "${STAGE}/mkspecs/modules" \
  "${STAGE}/lib/cmake/Qt5OpenGLExtensions" \
  "${STAGE}/lib/cmake/Qt5AccessibilitySupport" \
  "${STAGE}/lib/cmake/Qt5ServiceSupport" \
  "${STAGE}/lib/cmake/Qt5XcbQpa" \
  "${STAGE}/plugins/platforms" \
  "${STAGE}/plugins/xcbglintegrations" \
  "${STAGE}/plugins/imageformats" \
  "${STAGE}/plugins/iconengines" \
  "${STAGE}/plugins/platforminputcontexts" \
  "${STAGE}/plugins/bearer" \
  "${STAGE}/plugins/generic" \
  "${STAGE}/plugins/platformthemes" \
  "${STAGE}/plugins/sqldrivers"

cat > "${WORK}/core_stub.c" <<'CORE_C'
#include <stdio.h>
int xgc_qt5_core_ver(void) { return 51519; }
CORE_C
cat > "${WORK}/dep_stub.c" <<'DEP_C'
extern int xgc_qt5_core_ver(void);
int xgc_qt5_dep_call(void) { return xgc_qt5_core_ver(); }
DEP_C
cat > "${WORK}/tool_stub.c" <<'TOOL_C'
#include <stdio.h>
extern int xgc_qt5_core_ver(void);
int main(void) { printf("5.15.19 (%d)\n", xgc_qt5_core_ver()); return 0; }
TOOL_C

gcc -shared -fPIC -Wl,--enable-new-dtags -Wl,-rpath,'$ORIGIN' \
  -Wl,-soname,libQt5Core.so.5 \
  -o "${STAGE}/lib/libQt5Core.so.5.15.19" "${WORK}/core_stub.c"
ln -s libQt5Core.so.5.15.19 "${STAGE}/lib/libQt5Core.so.5.15"
ln -s libQt5Core.so.5.15.19 "${STAGE}/lib/libQt5Core.so.5"
ln -s libQt5Core.so.5.15.19 "${STAGE}/lib/libQt5Core.so"
cat > "${STAGE}/lib/libQt5Core.prl" <<'PRL_EOF'
QMAKE_PRL_BUILD_DIR = /tmp/should-be-scrubbed/qtbase
QMAKE_PRL_TARGET = libQt5Core.so.5.15.19
PRL_EOF

for lib in Qt5Gui Qt5Widgets Qt5Network Qt5Svg Qt5XcbQpa Qt5DBus Qt5OpenGL Qt5Concurrent Qt5Xml Qt5PrintSupport; do
  gcc -shared -fPIC -Wl,--enable-new-dtags -Wl,-rpath,'$ORIGIN' \
    -Wl,-soname,"lib${lib}.so.5" \
    "${WORK}/dep_stub.c" -L"${STAGE}/lib" -Wl,--no-as-needed -lQt5Core \
    -o "${STAGE}/lib/lib${lib}.so.5.15.19"
  ln -s "lib${lib}.so.5.15.19" "${STAGE}/lib/lib${lib}.so.5.15"
  ln -s "lib${lib}.so.5.15.19" "${STAGE}/lib/lib${lib}.so.5"
  ln -s "lib${lib}.so.5.15.19" "${STAGE}/lib/lib${lib}.so"
  cat > "${STAGE}/lib/lib${lib}.prl" <<PRL_EOF
QMAKE_PRL_BUILD_DIR = /tmp/should-be-scrubbed/qtbase
QMAKE_PRL_TARGET = lib${lib}.so.5.15.19
PRL_EOF
done

for pspec in \
  platforms/libqxcb.so \
  platforms/libqoffscreen.so \
  platforms/libqminimal.so \
  xcbglintegrations/libqxcb-glx-integration.so \
  imageformats/libqsvg.so \
  imageformats/libqjpeg.so \
  imageformats/libqgif.so \
  imageformats/libqico.so \
  iconengines/libqsvgicon.so \
  platforminputcontexts/libcomposeplatforminputcontextplugin.so \
  platforminputcontexts/libibusplatforminputcontextplugin.so \
  bearer/libqgenericbearer.so \
  generic/libqevdevkeyboardplugin.so \
  platformthemes/libqxdgdesktopportal.so \
  sqldrivers/libqsqlite.so; do
  gcc -shared -fPIC -Wl,--enable-new-dtags -Wl,-rpath,'$ORIGIN/../../lib' \
    "${WORK}/dep_stub.c" -L"${STAGE}/lib" -Wl,--no-as-needed -lQt5Core \
    -o "${STAGE}/plugins/${pspec}"
done

for tool in qmake moc uic rcc qlalr qvkgen; do
  gcc -Wl,--enable-new-dtags -Wl,-rpath,'$ORIGIN/../lib' \
    "${WORK}/tool_stub.c" -L"${STAGE}/lib" -Wl,--no-as-needed -lQt5Core \
    -o "${STAGE}/bin/${tool}"
done
printf '#!/usr/bin/env perl\nprint "5.15.19\\n";\n' > "${STAGE}/bin/syncqt.pl"
chmod +x "${STAGE}/bin/syncqt.pl"

printf '// synthetic header\n#define QT_VERSION_STR "5.15.19"\n' > "${STAGE}/include/QtCore/qglobal.h"
printf 'set(Qt5_VERSION "5.15.19")\n' > "${STAGE}/lib/cmake/Qt5/Qt5Config.cmake"
printf 'set(Qt5Core_VERSION "5.15.19")\n' > "${STAGE}/lib/cmake/Qt5Core/Qt5CoreConfig.cmake"
printf '_populate_Gui_plugin_properties(QXcbIntegrationPlugin RELEASE "platforms/libqxcb.so" False)\n' > "${STAGE}/lib/cmake/Qt5Gui/Qt5Gui_QXcbIntegrationPlugin.cmake"
printf '_populate_Gui_plugin_properties(QEvdevKeyboardPlugin RELEASE "generic/libqevdevkeyboardplugin.so" False)\n' > "${STAGE}/lib/cmake/Qt5Gui/Qt5Gui_QEvdevKeyboardPlugin.cmake"
printf '_populate_Gui_plugin_properties(QXdgDesktopPortalThemePlugin RELEASE "platformthemes/libqxdgdesktopportal.so" False)\n' > "${STAGE}/lib/cmake/Qt5Gui/Qt5Gui_QXdgDesktopPortalThemePlugin.cmake"
printf '_populate_Sql_plugin_properties(QSQLiteDriverPlugin RELEASE "sqldrivers/libqsqlite.so" False)\n' > "${STAGE}/lib/cmake/Qt5Sql/Qt5Sql_QSQLiteDriverPlugin.cmake"
printf 'prefix=/opt/xgc/toolchains/qt/5.15.19\nName: Qt5Core\nVersion: 5.15.19\n' > "${STAGE}/lib/pkgconfig/Qt5Core.pc"
printf 'QMAKE_CXX = g++\n' > "${STAGE}/mkspecs/linux-g++/qmake.conf"
cat > "${STAGE}/lib/cmake/Qt5Core/Qt5CoreConfig.cmake" <<'SC_CORE'
set(Qt5Core_VERSION "5.15.19")
set(_Qt5Core_MODULE_DEPENDENCIES "")
add_library(Qt5::Core SHARED IMPORTED)
_populate_Core_target_properties(RELEASE "libQt5Core.so.5.15.19" "" FALSE)
SC_CORE
cat > "${STAGE}/lib/cmake/Qt5Gui/Qt5GuiConfig.cmake" <<'SC_GUI'
set(Qt5Gui_VERSION "5.15.19")
set(_Qt5Gui_MODULE_DEPENDENCIES "Core")
add_library(Qt5::Gui SHARED IMPORTED)
_populate_Gui_target_properties(RELEASE "libQt5Gui.so.5.15.19" "" FALSE)
SC_GUI
cat > "${STAGE}/lib/cmake/Qt5Sql/Qt5SqlConfig.cmake" <<'SC_SQL'
set(Qt5Sql_VERSION "5.15.19")
set(_Qt5Sql_MODULE_DEPENDENCIES "Core")
add_library(Qt5::Sql SHARED IMPORTED)
_populate_Sql_target_properties(RELEASE "libQt5Sql.so.5.15.19" "" FALSE)
SC_SQL
cat > "${STAGE}/lib/pkgconfig/Qt5Core.pc" <<'PC_CORE'
prefix=/opt/xgc/toolchains/qt/5.15.19
Name: Qt5 Core
Version: 5.15.19
Libs: -L${prefix}/lib -lQt5Core
PC_CORE
cat > "${STAGE}/mkspecs/modules/qt_lib_core.pri" <<'PRI_CORE'
QT.core.module = Qt5Core
QT.core.depends =
QT.core.module_config = v2
PRI_CORE
cat > "${STAGE}/mkspecs/modules/qt_lib_core_private.pri" <<'PRI_CORE_P'
QT.core_private.module =
QT.core_private.depends = core
QT.core_private.module_config = v2 internal_module
PRI_CORE_P

# Realistic STATIC IMPORTED / .a metadata + internal Qt5XcbQpa metadata to prove package-debs.sh prunes cleanly
for smod in Qt5OpenGLExtensions Qt5AccessibilitySupport Qt5ServiceSupport; do
  short="${smod#Qt5}"
  cat > "${STAGE}/lib/cmake/${smod}/${smod}Config.cmake" <<SC_STAT
set(${smod}_VERSION "5.15.19")
set(_${smod}_MODULE_DEPENDENCIES "Core")
add_library(Qt5::${short} STATIC IMPORTED)
_populate_${short}_target_properties(RELEASE "lib${smod}.a" "" FALSE)
SC_STAT
  cat > "${STAGE}/lib/lib${smod}.prl" <<PRL_STAT
QMAKE_PRL_TARGET = lib${smod}.a
QMAKE_PRL_CONFIG = v2 staticlib
PRL_STAT
done
cat > "${STAGE}/lib/pkgconfig/Qt5OpenGLExtensions.pc" <<'PC_OGLEXT'
prefix=/opt/xgc/toolchains/qt/5.15.19
Name: Qt5 OpenGLExtensions
Version: 5.15.19
Libs: -L${prefix}/lib -lQt5OpenGLExtensions
Requires: Qt5Core
PC_OGLEXT
cat > "${STAGE}/mkspecs/modules/qt_lib_openglextensions.pri" <<'PRI_OGLEXT'
QT.openglextensions.module = Qt5OpenGLExtensions
QT.openglextensions.depends = core
QT.openglextensions.module_config = v2 staticlib
PRI_OGLEXT
cat > "${STAGE}/mkspecs/modules/qt_lib_openglextensions_private.pri" <<'PRI_OGLEXT_P'
QT.openglextensions_private.module =
QT.openglextensions_private.depends = openglextensions
QT.openglextensions_private.module_config = v2 staticlib internal_module
PRI_OGLEXT_P
cat > "${STAGE}/mkspecs/modules/qt_lib_bootstrap_private.pri" <<'PRI_BOOT'
QT.bootstrap_private.module = Qt5Bootstrap
QT.bootstrap_private.depends =
QT.bootstrap_private.module_config = v2 staticlib internal_module
PRI_BOOT
cat > "${STAGE}/lib/cmake/Qt5XcbQpa/Qt5XcbQpaConfig.cmake" <<'SC_XCB'
set(Qt5XcbQpa_VERSION "5.15.19")
set(_Qt5XcbQpa_MODULE_DEPENDENCIES "ServiceSupport;Gui;Core")
add_library(Qt5::XcbQpa SHARED IMPORTED)
_populate_XcbQpa_target_properties(RELEASE "libQt5XcbQpa.so.5.15.19" "" FALSE)
SC_XCB
cat > "${STAGE}/lib/libQt5XcbQpa.prl" <<'PRL_XCB'
QMAKE_PRL_TARGET = libQt5XcbQpa.so.5.15.19
QMAKE_PRL_CONFIG = v2 shared internal_module
QMAKE_PRL_LIBS = /opt/xgc/toolchains/qt/5.15.19/lib/libQt5ServiceSupport.a
PRL_XCB
cat > "${STAGE}/mkspecs/modules/qt_lib_xcb_qpa_lib_private.pri" <<'PRI_XCB'
QT.xcb_qpa_lib_private.module = Qt5XcbQpa
QT.xcb_qpa_lib_private.depends = core service_support_private
QT.xcb_qpa_lib_private.module_config = v2 internal_module
PRI_XCB
cat > "${STAGE}/mkspecs/modules/qt_lib_service_support_private.pri" <<'PRI_SVC'
QT.service_support_private.module = Qt5ServiceSupport
QT.service_support_private.depends = core_private
QT.service_support_private.module_config = v2 staticlib internal_module
PRI_SVC

echo "=== [7/8] Packaging (real dpkg-shlibdeps), verifying + negative Depends/CCS tests + manifest verify-build (focal & noble amd64) ==="
for distro in focal noble; do
  deb_ver="${VERSION}~${distro}"
  out_debs="${WORK}/out-${distro}/debs"
  out_man="${WORK}/out-${distro}/manifests"
  mkdir -p "${out_debs}" "${out_man}"

  bash "${REPO_ROOT}/packaging/package-debs.sh" \
    --staged-qt "${STAGE}" \
    --config-summary "${WORK}/config.summary" \
    --qt-src-dir "${SYNTH_SRC}" \
    --synthetic-ccs-placeholders \
    --output-dir "${out_debs}" \
    --distro "${distro}" \
    --arch amd64 \
    --version "${deb_ver}" \
    --base-version "${VERSION}" \
    --verify-existing-runpath

  if bash "${REPO_ROOT}/packaging/verify-qt515-debs.sh" "${out_debs}" amd64 >/dev/null 2>&1; then
    echo "[FAIL] verify-qt515-debs.sh strict mode did NOT reject synthetic CCS placeholders (${distro})!" >&2
    exit 1
  fi
  echo "[PASS] Strict real-CCS mode correctly rejected synthetic placeholders (${distro})"

  bash "${REPO_ROOT}/packaging/verify-qt515-debs.sh" --allow-synthetic-ccs "${out_debs}" amd64

  if [[ "${distro}" == "focal" ]]; then
    for bad_dep in "libqt5core5a" "libssl-dev"; do
      bad_dir="${WORK}/bad-dep-${bad_dep}"
      mkdir -p "${bad_dir}/unpack" "${bad_dir}/debs"
      cp -a "${out_debs}/xgc-qt515-dev_${deb_ver}_amd64.deb" "${bad_dir}/debs/"
      dpkg-deb -R "${out_debs}/xgc-qt515-runtime_${deb_ver}_amd64.deb" "${bad_dir}/unpack"
      sed -i "s/^Depends: /Depends: ${bad_dep}, /" "${bad_dir}/unpack/DEBIAN/control"
      dpkg-deb --root-owner-group -Zxz --build "${bad_dir}/unpack" "${bad_dir}/debs/xgc-qt515-runtime_${deb_ver}_amd64.deb" >/dev/null
      if bash "${REPO_ROOT}/packaging/verify-qt515-debs.sh" --allow-synthetic-ccs "${bad_dir}/debs" amd64 >/dev/null 2>&1; then
        echo "[FAIL] verify-qt515-debs.sh did NOT reject forbidden runtime Depends '${bad_dep}'!" >&2
        exit 1
      fi
      echo "[PASS] Negative Depends gate correctly rejected '${bad_dep}' in xgc-qt515-runtime"
    done

    # Negative gate 4: dangling Qt5Gui_QMissingPlugin.cmake (missing .so in runtime) -> MUST fail closed!
    dang_dir="${WORK}/bad-dangling-plugin"
    mkdir -p "${dang_dir}/unpack" "${dang_dir}/debs"
    cp -a "${out_debs}/xgc-qt515-runtime_${deb_ver}_amd64.deb" "${dang_dir}/debs/"
    dpkg-deb -R "${out_debs}/xgc-qt515-dev_${deb_ver}_amd64.deb" "${dang_dir}/unpack"
    printf '_populate_Gui_plugin_properties(QMissingPlugin RELEASE "generic/libqmissing.so" False)\n'       > "${dang_dir}/unpack/opt/xgc/toolchains/qt/5.15.19/lib/cmake/Qt5Gui/Qt5Gui_QMissingPlugin.cmake"
    dpkg-deb --root-owner-group -Zxz --build "${dang_dir}/unpack" "${dang_dir}/debs/xgc-qt515-dev_${deb_ver}_amd64.deb" >/dev/null
    if bash "${REPO_ROOT}/packaging/verify-qt515-debs.sh" --allow-synthetic-ccs "${dang_dir}/debs" amd64 >/dev/null 2>&1; then
      echo "[FAIL] verify-qt515-debs.sh did NOT reject dangling Qt5Gui_QMissingPlugin.cmake!" >&2
      exit 1
    fi
    echo "[PASS] Negative 1-to-1 plugin parity gate correctly rejected dangling Qt5Gui_QMissingPlugin.cmake"

    # Negative gates 5-8 (#592): dangling STATIC IMPORTED cmake / .pc / .prl / .pri MUST fail closed!
    for kind in cmake_static pc_dangling prl_static pri_static; do
      sbad="${WORK}/bad-sdk-${kind}"
      mkdir -p "${sbad}/unpack" "${sbad}/debs"
      cp -a "${out_debs}/xgc-qt515-runtime_${deb_ver}_amd64.deb" "${sbad}/debs/"
      dpkg-deb -R "${out_debs}/xgc-qt515-dev_${deb_ver}_amd64.deb" "${sbad}/unpack"
      case "${kind}" in
        cmake_static)
          mkdir -p "${sbad}/unpack/opt/xgc/toolchains/qt/5.15.19/lib/cmake/Qt5OpenGLExtensions"
          printf 'add_library(Qt5::OpenGLExtensions STATIC IMPORTED)
' > "${sbad}/unpack/opt/xgc/toolchains/qt/5.15.19/lib/cmake/Qt5OpenGLExtensions/Qt5OpenGLExtensionsConfig.cmake"
          ;;
        pc_dangling)
          printf 'Libs: -L${prefix}/lib -lQt5OpenGLExtensions
' > "${sbad}/unpack/opt/xgc/toolchains/qt/5.15.19/lib/pkgconfig/Qt5OpenGLExtensions.pc"
          ;;
        prl_static)
          printf 'QMAKE_PRL_TARGET = libQt5OpenGLExtensions.a
QMAKE_PRL_CONFIG = v2 staticlib
' > "${sbad}/unpack/opt/xgc/toolchains/qt/5.15.19/lib/libQt5OpenGLExtensions.prl"
          ;;
        pri_static)
          printf 'QT.openglextensions.module = Qt5OpenGLExtensions
QT.openglextensions.module_config = v2 staticlib
' > "${sbad}/unpack/opt/xgc/toolchains/qt/5.15.19/mkspecs/modules/qt_lib_openglextensions.pri"
          ;;
      esac
      dpkg-deb --root-owner-group -Zxz --build "${sbad}/unpack" "${sbad}/debs/xgc-qt515-dev_${deb_ver}_amd64.deb" >/dev/null
      if bash "${REPO_ROOT}/packaging/verify-qt515-debs.sh" --allow-synthetic-ccs "${sbad}/debs" amd64 >/dev/null 2>&1; then
        echo "[FAIL] verify-qt515-debs.sh did NOT reject dangling SDK metadata (${kind})!" >&2
        exit 1
      fi
      echo "[PASS] Negative SDK parity gate correctly rejected ${kind}"
    done
  fi

  python3 "${REPO_ROOT}/.xgc2/scripts/xgc2_artifact_manifest.py" build \
    --deb-dir "${out_debs}" \
    --output-dir "${out_man}" \
    --product xgc-qt515 \
    --product-version "${VERSION}" \
    --distribution "${distro}" \
    --architecture amd64 \
    --source-sha "${SOURCE_SHA}" \
    --ci-run-id "0" \
    --ci-workflow "ci" \
    --ci-workflow-ref "XGroundControl/xgc-qt515/.github/workflows/ci.yml@refs/heads/main"

  verify_debs="${WORK}/verify-${distro}/debs"
  verify_man="${WORK}/verify-${distro}/manifests"
  mkdir -p "${verify_debs}" "${verify_man}"
  python3 "${REPO_ROOT}/.xgc2/scripts/xgc2_artifact_manifest.py" verify-build \
    --artifact-dir "${WORK}/out-${distro}" \
    --deb-output-dir "${verify_debs}" \
    --manifest-output-dir "${verify_man}" \
    --product xgc-qt515 \
    --product-version "${VERSION}" \
    --distribution "${distro}" \
    --architecture amd64 \
    --source-sha "${SOURCE_SHA}" \
    --ci-run-id "0"

  echo "[PASS] End-to-end synthetic dual-deb (real dpkg-shlibdeps) + manifest verify-build PASSED (${distro}/amd64, version=${deb_ver})"
done

echo "=== [8/8] Proving standalone pure-Qt rebuild directly from extracted /usr/share/xgc-qt515/corresponding-source/ ==="
CCS_UNPACK="${WORK}/ccs-unpack"
CCS_STANDALONE="${WORK}/ccs-standalone"
CCS_OUT="${WORK}/ccs-standalone-debs"
mkdir -p "${CCS_UNPACK}" "${CCS_STANDALONE}" "${CCS_OUT}"
dpkg-deb -x "${WORK}/out-focal/debs/xgc-qt515-dev_${VERSION}~focal_amd64.deb" "${CCS_UNPACK}"
cp -a "${CCS_UNPACK}/usr/share/xgc-qt515/corresponding-source/." "${CCS_STANDALONE}/"

# Assert ZERO noncommercial XGC files exist inside extracted standalone CCS
if find "${CCS_STANDALONE}" \( -name 'XgcQt515Guard.cmake' -o -name 'LicenseRef-XGC-NonCommercial-1.0*' -o -path '*/tests/*' \) | grep -q .; then
  echo "[FAIL] Noncommercial XGC file found inside extracted standalone CCS!" >&2
  exit 1
fi
(cd "${CCS_STANDALONE}" && sha256sum --strict --check CCS_SHA256SUMS >/dev/null)

# Rebuild BOTH .debs directly from extracted standalone CCS directory (zero XGC repo files!)
(
  cd "${CCS_STANDALONE}"
  bash packaging/package-debs.sh \
    --staged-qt "${STAGE}" \
    --config-summary "${CCS_STANDALONE}/config.summary" \
    --qt-src-dir "${SYNTH_SRC}" \
    --synthetic-ccs-placeholders \
    --output-dir "${CCS_OUT}" \
    --distro focal \
    --arch amd64 \
    --version "${VERSION}~focal" \
    --base-version "${VERSION}" \
    --verify-existing-runpath
)
bash "${REPO_ROOT}/packaging/verify-qt515-debs.sh" --standalone-ccs --allow-synthetic-ccs "${CCS_OUT}" amd64
echo "[PASS] Standalone pure-Qt rebuild directly from extracted CCS directory PASSED (0 errors, 0 noncommercial files)"

echo "[SUMMARY] verify-offline-pipeline.sh PASSED 8/8 stages (ephemeral tmpfs cleaned on exit)."
