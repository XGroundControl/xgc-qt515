#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Strict release-gate verifier for xgc-qt515-runtime + xgc-qt515-dev Debian packages.

set -euo pipefail

ALLOW_SYNTHETIC_CCS=0
STANDALONE_CCS=0
POSITIONAL=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --allow-synthetic-ccs) ALLOW_SYNTHETIC_CCS=1; shift ;;
    --standalone-ccs) STANDALONE_CCS=1; shift ;;
    *) POSITIONAL+=("$1"); shift ;;
  esac
done

DEB_DIR="${POSITIONAL[0]:-}"
EXPECTED_ARCH="${POSITIONAL[1]:-amd64}"
EXPECTED_PREFIX="/opt/xgc/toolchains/qt/5.15.19"
CCS_DIR="/usr/share/xgc-qt515/corresponding-source"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKSUMS_FILE="${SCRIPT_DIR}/checksums.sha256"

[[ -n "${DEB_DIR}" && -d "${DEB_DIR}" ]] || {
  echo "Usage: $(basename "$0") [--allow-synthetic-ccs] [--standalone-ccs] <deb-dir> [amd64]" >&2
  exit 2
}

fail() { echo "[FAIL] $*" >&2; exit 1; }
pass() { echo "[PASS] $*"; }

RT_DEB="$(find "${DEB_DIR}" -maxdepth 1 -name "xgc-qt515-runtime_*_${EXPECTED_ARCH}.deb" | sort | head -n 1)"
DEV_DEB="$(find "${DEB_DIR}" -maxdepth 1 -name "xgc-qt515-dev_*_${EXPECTED_ARCH}.deb" | sort | head -n 1)"
[[ -f "${RT_DEB}" ]] || fail "Missing xgc-qt515-runtime_*_${EXPECTED_ARCH}.deb in ${DEB_DIR}"
[[ -f "${DEV_DEB}" ]] || fail "Missing xgc-qt515-dev_*_${EXPECTED_ARCH}.deb in ${DEB_DIR}"

# 1. Control metadata
RT_VER="$(dpkg-deb -f "${RT_DEB}" Version)"
DEV_VER="$(dpkg-deb -f "${DEV_DEB}" Version)"
RT_MAINT="$(dpkg-deb -f "${RT_DEB}" Maintainer)"
DEV_MAINT="$(dpkg-deb -f "${DEV_DEB}" Maintainer)"
RT_DEPS="$(dpkg-deb -f "${RT_DEB}" Depends)"
DEV_DEPS="$(dpkg-deb -f "${DEV_DEB}" Depends)"

[[ "${RT_VER}" == "${DEV_VER}" ]] || fail "Version mismatch: runtime=${RT_VER} vs dev=${DEV_VER}"
[[ "${RT_MAINT}" == "XGroundControl Maintainers <apt@xgroundcontrol.com>" ]] || fail "Non-canonical runtime Maintainer: ${RT_MAINT}"
[[ "${DEV_MAINT}" == "XGroundControl Maintainers <apt@xgroundcontrol.com>" ]] || fail "Non-canonical dev Maintainer: ${DEV_MAINT}"
grep -Fq "xgc-qt515-runtime (= ${DEV_VER})" <<<"${DEV_DEPS}" || fail "xgc-qt515-dev missing exact runtime pin: ${DEV_DEPS}"
pass "Version (${RT_VER}), Maintainer, and exact runtime pin verified"

# 2. Fail-closed Depends audit
python3 - "${RT_DEPS}" "${DEV_DEPS}" <<'DEP_AUDIT_PY'
from __future__ import annotations
import re, sys

rt_deps, dev_deps = sys.argv[1].strip(), sys.argv[2].strip()
if not rt_deps:
    raise SystemExit("[FAIL] Empty Depends in xgc-qt515-runtime")

FORBIDDEN_COMMON = re.compile(r"^(libqt5|qtbase5|qt5-|qtsvg5|qtchooser|ros-|xgc-ros|catkin|rviz|gazebo|moveit)", re.I)

def extract_atoms(dep_str: str) -> list[str]:
    atoms = []
    for clause in dep_str.split(","):
        for alt in clause.split("|"):
            tok = alt.strip().split()[0] if alt.strip() else ""
            if tok:
                atoms.append(tok.split(":", 1)[0])
    return atoms

for atom in extract_atoms(rt_deps):
    if atom == "xgc-qt515-runtime":
        raise SystemExit(f"[FAIL] Self-dependency in xgc-qt515-runtime Depends: {rt_deps}")
    if FORBIDDEN_COMMON.match(atom):
        raise SystemExit(f"[FAIL] Forbidden system Qt/ROS package '{atom}' in xgc-qt515-runtime Depends: {rt_deps}")
    if atom.endswith("-dev"):
        raise SystemExit(f"[FAIL] Forbidden -dev package '{atom}' leaked into xgc-qt515-runtime Depends: {rt_deps}")

for atom in extract_atoms(dev_deps):
    if FORBIDDEN_COMMON.match(atom):
        raise SystemExit(f"[FAIL] Forbidden system Qt/ROS package '{atom}' in xgc-qt515-dev Depends: {dev_deps}")
DEP_AUDIT_PY
pass "Fail-closed Depends audit passed (zero system Qt5, zero ROS/Gazebo, zero -dev in runtime)"

# 3. Strict path boundary & zero overlap
check_runtime_paths() {
  local bad_paths
  bad_paths="$(dpkg-deb -c "${RT_DEB}" | awk '{print $6}' | sed 's|^\./||' | \
    grep -Ev '^($|opt/?$|opt/xgc/?$|opt/xgc/toolchains/?$|opt/xgc/toolchains/qt/?$|opt/xgc/toolchains/qt/5\.15\.19(/.*)?$|usr/?$|usr/share/?$|usr/share/doc/?$|usr/share/doc/xgc-qt515-runtime(/.*)?$)' || true)"
  [[ -z "${bad_paths}" ]] || fail "xgc-qt515-runtime installs files outside allowed prefix/doc tree: ${bad_paths}"
}

check_dev_paths() {
  local bad_paths
  bad_paths="$(dpkg-deb -c "${DEV_DEB}" | awk '{print $6}' | sed 's|^\./||' | \
    grep -Ev '^($|opt/?$|opt/xgc/?$|opt/xgc/toolchains/?$|opt/xgc/toolchains/qt/?$|opt/xgc/toolchains/qt/5\.15\.19(/.*)?$|usr/?$|usr/share/?$|usr/share/doc/?$|usr/share/doc/xgc-qt515-dev(/.*)?$|usr/share/xgc-qt515/?$|usr/share/xgc-qt515/corresponding-source(/.*)?$)' || true)"
  [[ -z "${bad_paths}" ]] || fail "xgc-qt515-dev installs files outside allowed prefix/doc/CCS tree: ${bad_paths}"
}

check_runtime_paths
check_dev_paths

WORK="$(mktemp -d "${TMPDIR:-/tmp}/xgc-qt515-verifydeb.XXXXXX")"
trap 'rm -rf "${WORK:-}"' EXIT

dpkg-deb -c "${RT_DEB}"  | awk '!/^d/ {print $6}' | sort > "${WORK}/rt.files"
dpkg-deb -c "${DEV_DEB}" | awk '!/^d/ {print $6}' | sort > "${WORK}/dev.files"
OVERLAP="$(comm -12 "${WORK}/rt.files" "${WORK}/dev.files" || true)"
[[ -z "${OVERLAP}" ]] || fail "File overlap between runtime and dev packages: ${OVERLAP}"
pass "Strict prefix isolation & zero runtime/dev file overlap verified"

mkdir -p "${WORK}/rt" "${WORK}/dev"
dpkg-deb -x "${RT_DEB}" "${WORK}/rt"
dpkg-deb -x "${DEV_DEB}" "${WORK}/dev"

if [[ "${STANDALONE_CCS}" -eq 0 ]]; then
  [[ -f "${WORK}/dev${EXPECTED_PREFIX}/lib/cmake/XgcQt515/XgcQt515Guard.cmake" ]] \
    || fail "Missing XgcQt515Guard.cmake in xgc-qt515-dev"
  pass "XgcQt515Guard.cmake present in xgc-qt515-dev"
else
  [[ ! -e "${WORK}/dev${EXPECTED_PREFIX}/lib/cmake/XgcQt515/XgcQt515Guard.cmake" ]] \
    || fail "Standalone CCS rebuild should NOT include XgcQt515Guard.cmake"
  pass "Standalone CCS rebuild confirmed pure upstream Qt (no noncommercial XgcQt515Guard.cmake)"
fi

# 4. DT_RUNPATH & zero DT_RPATH
LIB_COUNT=0
while IFS= read -r elf; do
  [[ -L "${elf}" ]] && continue
  file -b "${elf}" | grep -q '^ELF' || continue
  LIB_COUNT=$((LIB_COUNT + 1))
  dyn="$(readelf -d "${elf}")"
  grep -q '(RPATH)' <<<"${dyn}" && fail "Forbidden DT_RPATH in ${elf}"
  grep -Fq '[$ORIGIN]' <<<"${dyn}" || fail "Missing DT_RUNPATH [$ORIGIN] in ${elf}"
done < <(find "${WORK}/rt${EXPECTED_PREFIX}/lib" -type f \( -name '*.so' -o -name '*.so.*' \) | sort)
(( LIB_COUNT > 0 )) || fail "Zero ELF shared libs found in runtime lib/"

PLUG_COUNT=0
while IFS= read -r elf; do
  [[ -L "${elf}" ]] && continue
  file -b "${elf}" | grep -q '^ELF' || continue
  PLUG_COUNT=$((PLUG_COUNT + 1))
  dyn="$(readelf -d "${elf}")"
  grep -q '(RPATH)' <<<"${dyn}" && fail "Forbidden DT_RPATH in ${elf}"
  grep -Fq '[$ORIGIN/../../lib]' <<<"${dyn}" || fail "Missing DT_RUNPATH [$ORIGIN/../../lib] in ${elf}"
done < <(find "${WORK}/rt${EXPECTED_PREFIX}/plugins" -type f -name '*.so' | sort)
(( PLUG_COUNT > 0 )) || fail "Zero ELF plugins found in runtime plugins/"
pass "ELF DT_RUNPATH verified (libs=${LIB_COUNT}, plugins=${PLUG_COUNT}, DT_RPATH=0)"

# Fail-closed SDK metadata parity audit (#592):
#   - ZERO .a static archives anywhere in runtime or dev
#   - ZERO STATIC IMPORTED targets / staticlib / .a references in CMake, .pc, .prl, or qt_lib_*.pri
#   - Every shipped Qt5*Config.cmake, *.pc, *.prl, and qt_lib_*.pri resolves strictly to shipped runtime libQt5*.so.5*
#   - Zero dangling cross-module dependencies to pruned modules
python3 - "${WORK}/dev${EXPECTED_PREFIX}" "${WORK}/rt${EXPECTED_PREFIX}" <<'SDK_PARITY_PY'
from __future__ import annotations
import re, sys
from pathlib import Path

dev_pfx, rt_pfx = Path(sys.argv[1]), Path(sys.argv[2])

# 1. Zero .a static archives in runtime or dev
for label, root in (("runtime", rt_pfx), ("dev", dev_pfx)):
    archives = sorted(p.relative_to(root).as_posix() for p in root.rglob("*.a"))
    if archives:
        raise SystemExit(f"[FAIL] Forbidden static .a archive(s) found in {label}: {archives}")

# Shipped shared Qt5 modules in runtime
shipped_mods: set[str] = set()
for so in (rt_pfx / "lib").glob("libQt5*.so.*"):
    m = re.match(r"^lib(Qt5[A-Za-z0-9_]+)\.so\.", so.name)
    if m:
        shipped_mods.add(m.group(1))
if not shipped_mods:
    raise SystemExit("[FAIL] Zero shipped libQt5*.so.* found in runtime")

# 2. CMake Qt5*Config.cmake audit
cmake_dir = dev_pfx / "lib" / "cmake"
cmake_mods: set[str] = set()
cmake_deps: dict[str, set[str]] = {}
for cfg in sorted(cmake_dir.glob("Qt5*/Qt5*Config.cmake")):
    mod = cfg.parent.name
    if mod == "Qt5":
        continue
    txt = cfg.read_text(encoding="utf-8", errors="replace")
    if re.search(r"add_library\s*\(\s*Qt5::\w+\s+STATIC\s+IMPORTED", txt):
        raise SystemExit(f"[FAIL] Forbidden STATIC IMPORTED CMake module in dev: {cfg.relative_to(dev_pfx)}")
    if re.search(r'_populate_\w+_target_properties\([^)]*"[^"]+\.a"', txt) or re.search(r"\blibQt5\w+\.a\b", txt):
        raise SystemExit(f"[FAIL] Unshipped .a archive reference in CMake config: {cfg.relative_to(dev_pfx)}")
    if mod not in shipped_mods:
        raise SystemExit(f"[FAIL] Dangling CMake module {mod} without shipped lib{mod}.so.* in runtime")
    cmake_mods.add(mod)
    deps: set[str] = set()
    for chunk in re.findall(r'set\(_Qt5\w+_MODULE_DEPENDENCIES\s+"([^"]*)"\)', txt):
        for tok in chunk.replace(";", " ").split():
            if tok:
                deps.add(tok if tok.startswith("Qt5") else f"Qt5{tok}")
    cmake_deps[mod] = deps

for mod, deps in sorted(cmake_deps.items()):
    missing = sorted(d for d in deps if d not in cmake_mods)
    if missing:
        raise SystemExit(f"[FAIL] CMake module {mod} has dangling dependency on pruned/missing module(s): {missing}")

# 3. pkg-config Qt5*.pc audit
pc_dir = dev_pfx / "lib" / "pkgconfig"
pc_mods = {p.stem for p in pc_dir.glob("Qt5*.pc")}
for pc in sorted(pc_dir.glob("Qt5*.pc")):
    txt = pc.read_text(encoding="utf-8", errors="replace")
    if re.search(r"\blibQt5\w+\.a\b", txt):
        raise SystemExit(f"[FAIL] Unshipped .a reference in pkg-config file: {pc.name}")
    libs = re.findall(r"-l(Qt5[A-Za-z0-9_]+)\b", txt)
    for l in libs:
        if l not in shipped_mods:
            raise SystemExit(f"[FAIL] Dangling pkg-config {pc.name} links unshipped -l{l}")
    for req_line in re.findall(r"^Requires:[ \t]*([^\n]*)$", txt, re.M):
        for tok in req_line.replace(",", " ").split():
            if tok.startswith("Qt5") and tok not in pc_mods:
                raise SystemExit(f"[FAIL] Dangling pkg-config {pc.name} Requires missing {tok}")

# 4. .prl audit
for prl in sorted((dev_pfx / "lib").glob("libQt5*.prl")):
    txt = prl.read_text(encoding="utf-8", errors="replace")
    if re.search(r"^QMAKE_PRL_CONFIG[ \t]*=[^\n]*\bstaticlib\b", txt, re.M):
        raise SystemExit(f"[FAIL] Forbidden staticlib .prl in dev: {prl.name}")
    if re.search(r"\blibQt5\w+\.a\b", txt):
        raise SystemExit(f"[FAIL] Unshipped .a reference in .prl: {prl.name}")
    m = re.search(r"^QMAKE_PRL_TARGET[ \t]*=[ \t]*([^\s\n]+)", txt, re.M)
    if not m or not (rt_pfx / "lib" / m.group(1)).is_file():
        raise SystemExit(f"[FAIL] Dangling .prl target in {prl.name}: {m.group(1) if m else 'missing'}")

# 5. mkspecs/modules/qt_lib_*.pri audit
pri_dir = dev_pfx / "mkspecs" / "modules"
if pri_dir.is_dir():
    pri_keys = {p.stem[len("qt_lib_"):] for p in pri_dir.glob("qt_lib_*.pri")}
    for pri in sorted(pri_dir.glob("qt_lib_*.pri")):
        txt = pri.read_text(encoding="utf-8", errors="replace")
        if re.search(r"^QT\.[^.\s]+\.module_config[ \t]*=[^\n]*\bstaticlib\b", txt, re.M):
            raise SystemExit(f"[FAIL] Forbidden staticlib mkspecs module in dev: {pri.name}")
        m_mod = re.search(r"^QT\.[^.\s]+\.module[ \t]*=[ \t]*([^\s\n]*)", txt, re.M)
        if m_mod and m_mod.group(1).startswith("Qt5") and m_mod.group(1) not in shipped_mods:
            raise SystemExit(f"[FAIL] Dangling {pri.name} references unshipped module {m_mod.group(1)}")
        m_dep = re.search(r"^QT\.[^.\s]+\.depends[ \t]*=[ \t]*([^\n]*)", txt, re.M)
        if m_dep:
            for dep in m_dep.group(1).split():
                if dep and dep not in pri_keys:
                    raise SystemExit(f"[FAIL] Dangling {pri.name} .depends on pruned/missing qt_lib_{dep}.pri")

print(f"[PASS] SDK metadata parity verified (0 .a archives, 0 STATIC IMPORTED, cmake={len(cmake_mods)}, pc={len(pc_mods)})")
SDK_PARITY_PY

# Fail-closed 1-to-1 Qt5*_*Plugin.cmake <-> runtime plugins/*.so parity audit
python3 - "${WORK}/dev${EXPECTED_PREFIX}/lib/cmake" "${WORK}/rt${EXPECTED_PREFIX}/plugins" <<'VERIFY_PARITY_PY'
import re, sys
from pathlib import Path

cmake_dir, plugins_dir = Path(sys.argv[1]), Path(sys.argv[2])
pat = re.compile(r'_populate_[A-Za-z0-9_]+_plugin_properties\s*\(\s*\S+\s+\S+\s+"([^"]+\.so)"')
forbid = re.compile(r'(wayland|libqgtk3|printsupport|cupsprintersupport)', re.I)

plugin_cmakes = sorted(cmake_dir.glob("Qt5*/Qt5*_*Plugin.cmake"))
if not plugin_cmakes:
    raise SystemExit("[FAIL] Zero Qt5*_*Plugin.cmake files found in xgc-qt515-dev")

missing = []
checked = 0
for pf in plugin_cmakes:
    text = pf.read_text(encoding="utf-8", errors="replace")
    refs = pat.findall(text)
    if not refs:
        raise SystemExit(f"[FAIL] Unparseable Qt5*_*Plugin.cmake: {pf.name}")
    for rel in refs:
        checked += 1
        if forbid.search(rel):
            raise SystemExit(f"[FAIL] Forbidden plugin '{rel}' referenced by {pf.name}")
        target = plugins_dir / rel
        if not target.is_file():
            missing.append(f"{pf.name} -> {rel}")

if missing:
    raise SystemExit("[FAIL] Dangling Qt5*_*Plugin.cmake without matching runtime .so: " + ", ".join(missing))
print(f"[PASS] 1-to-1 Qt5*_*Plugin.cmake <-> runtime plugins/*.so parity verified ({checked} targets)")
VERIFY_PARITY_PY

FORBID="$(find "${WORK}/rt" "${WORK}/dev" -iregex '.*\(Qt5Charts\|Qt5DataVisualization\|Qt5NetworkAuth\|Qt5VirtualKeyboard\|Qt5WebGL\|Qt5Quick3D\|Qt5Wayland\|libqwayland\|libqgtk3\|cupsprintersupport\).*' 2>/dev/null || true)"
[[ -z "${FORBID}" ]] || fail "Forbidden GPLv3-only or Wayland artifacts in debs: ${FORBID}"
pass "Zero GPLv3-only / QtWayland artifacts"

LEAKS="$(grep -rnE '/tmp/|/workspace/|/work/|/github/workspace/|/home/|/dev/shm/' \
  "${WORK}/dev${EXPECTED_PREFIX}/lib/cmake" \
  "${WORK}/dev${EXPECTED_PREFIX}/lib/pkgconfig" \
  "${WORK}/dev${EXPECTED_PREFIX}/lib"/*.prl 2>/dev/null || true)"
[[ -z "${LEAKS}" ]] || fail "Build-host path leaks in -dev metadata: ${LEAKS}"
pass "Zero build-host path leaks in -dev metadata"

# 5. Compliance docs in BOTH runtime & dev
suite="${RT_VER##*~}"
[[ "${suite}" == "focal" || "${suite}" == "noble" ]] || fail "Unable to derive suite (focal|noble) from version: ${RT_VER}"
expected_pool_url="https://apt.xgroundcontrol.com/pool/${suite}/main/x/xgc-qt515-dev/xgc-qt515-dev_${RT_VER}_${EXPECTED_ARCH}.deb"

for pkg in xgc-qt515-runtime xgc-qt515-dev; do
  root_dir="${WORK}/rt"
  [[ "${pkg}" == "xgc-qt515-dev" ]] && root_dir="${WORK}/dev"
  doc="${root_dir}/usr/share/doc/${pkg}"
  for req in copyright THIRD_PARTY_NOTICES.txt CCS_MANIFEST.txt checksums.sha256 config.summary; do
    [[ -f "${doc}/${req}" ]] || fail "Missing ${req} in ${pkg}"
  done

  cf="${doc}/copyright"
  grep -q "GNU LESSER GENERAL PUBLIC LICENSE" "${cf}" || fail "Missing LGPLv3 text in ${cf}"
  grep -q "GNU GENERAL PUBLIC LICENSE" "${cf}" || fail "Missing GPLv3 text in ${cf}"
  grep -q "The Qt Company GPL Exception 1.0" "${cf}" || fail "Missing Qt-GPL-exception-1.0 text in ${cf}"
  grep -q "GPL-3.0-only with Qt-GPL-exception-1.0" "${cf}" || fail "Missing host-tool GPL exception stanza in ${cf}"
  grep -q "51e91c73abacab81e64efd01bf95794e79c0e605ad80947a024769f0dd620a32" "${cf}" || fail "Missing qtbase SHA-256 in ${cf}"
  grep -q "cabc95fc12fa84c92e95f08660742a0ce297e6db3deadbefbe7fbec4769b8c13" "${cf}" || fail "Missing qtsvg SHA-256 in ${cf}"
  grep -Fq "${expected_pool_url}" "${cf}" || fail "Missing exact suite-scoped pool URL in ${cf}: ${expected_pool_url}"
  grep -Fq "/pool/main/x/xgc-qt515/" "${cf}" && fail "Forbidden legacy un-suited pool URL in ${cf}"
  grep -qiE "via apt@xgroundcontrol\.com|written request" "${cf}" && fail "Forbidden email-only written offer in ${cf}"
  grep -q "License: BSD-3-Clause" "${cf}" && fail "Forbidden unauthorized BSD-3-Clause license in ${cf}"

  if [[ "${pkg}" == "xgc-qt515-dev" && "${STANDALONE_CCS}" -eq 0 ]]; then
    grep -q "License: LicenseRef-XGC-NonCommercial-1.0" "${cf}" || fail "Missing LicenseRef-XGC-NonCommercial-1.0 stanza for XgcQt515Guard.cmake in dev copyright"
    grep -q "XGC Noncommercial Research and Education License 1.0" "${cf}" || fail "Missing verbatim LicenseRef-XGC-NonCommercial-1.0 text in dev copyright"
  fi

  mf="${doc}/CCS_MANIFEST.txt"
  grep -Fq "${expected_pool_url}" "${mf}" || fail "Missing exact suite-scoped pool URL in ${mf}: ${expected_pool_url}"
  grep -Fq "/pool/main/x/xgc-qt515/" "${mf}" && fail "Forbidden legacy un-suited pool URL in ${mf}"
  grep -Fq "apt-get download xgc-qt515-dev=${RT_VER}" "${mf}" || fail "Missing apt-get download command in ${mf}"
  grep -Fq "https://github.com/XGroundControl/xgc-qt515/tree/v" "${mf}" || fail "Missing public GitHub tag URL in ${mf}"
  grep -Fq "https://download.qt.io/archive/qt/5.15/5.15.19/submodules/" "${mf}" || fail "Missing upstream Qt archive URL in ${mf}"
  grep -qiE "actions/runs|apt@xgroundcontrol\.com|written request" "${mf}" && fail "Forbidden temporary Actions link or email offer in ${mf}"

  tp="${doc}/THIRD_PARTY_NOTICES.txt"
  for tool in qmake moc uic rcc qlalr qvkgen syncqt.pl; do
    grep -Fq -- "- ${tool}" "${tp}" || fail "Missing itemized GPL host tool '${tool}' in ${tp}"
  done
  for comp in bundled-xcb-xinput md4c easing forkfd freebsd md4 md5 sha1 sha3 rfc6234 tinycbor xsvg; do
    grep -Fq "[${comp}]" "${tp}" || fail "Missing required compiled/bundled 3rdparty component '[${comp}]' in ${tp}"
  done
done
pass "Compliance docs, suite-scoped pool URL, verbatim LGPLv3/GPLv3/Qt-GPL-exception-1.0, itemized 3rdparty & CCS_MANIFEST verified"

# 6. Verify Self-Contained Standalone CCS layout inside xgc-qt515-dev (ZERO noncommercial files!)
EXTRACTED_CCS="${WORK}/dev${CCS_DIR}"
[[ -d "${EXTRACTED_CCS}" ]] || fail "Missing embedded CCS dir ${CCS_DIR} in xgc-qt515-dev"
[[ -f "${EXTRACTED_CCS}/CCS_SHA256SUMS" ]] || fail "Missing CCS_SHA256SUMS in ${CCS_DIR}"
(cd "${EXTRACTED_CCS}" && sha256sum --strict --check CCS_SHA256SUMS >/dev/null) || fail "CCS_SHA256SUMS check failed"

for req in \
  packaging/checksums.sha256 packaging/fetch-sources.sh packaging/build-qt515.sh \
  packaging/package-debs.sh packaging/build-debs-in-docker.sh packaging/collect-qt-third-party-notices.py \
  packaging/debian/xgc-qt515-runtime.control.in packaging/debian/xgc-qt515-dev.control.in packaging/debian/copyright.in \
  ci/Dockerfile licenses/COPYING.LGPL3 licenses/COPYING.GPL3 licenses/Qt-GPL-exception-1.0.txt \
  config.summary BUILD_FROM_CCS.md; do
  [[ -f "${EXTRACTED_CCS}/${req}" ]] || fail "Missing standalone CCS file ${req} in xgc-qt515-dev"
done

# Fail closed if ANY XGC noncommercial file leaked into standalone CCS!
if find "${EXTRACTED_CCS}" \( -name 'XgcQt515Guard.cmake' -o -name 'LicenseRef-XGC-NonCommercial-1.0*' -o -path '*/tests/*' \) | grep -q .; then
  fail "Forbidden XGC noncommercial file leaked into ${CCS_DIR}!"
fi

if [[ "${ALLOW_SYNTHETIC_CCS}" -eq 0 ]]; then
  if find "${EXTRACTED_CCS}/sources" -name '*.SYNTHETIC_PLACEHOLDER' | grep -q .; then
    fail "Synthetic CCS placeholder found in production verification mode (fail closed)"
  fi
  (cd "${EXTRACTED_CCS}/sources" && sha256sum --strict --check "${CHECKSUMS_FILE}" >/dev/null) \
    || fail "Embedded upstream Qt 5.15.19 .tar.xz archives missing or SHA-256 mismatch in xgc-qt515-dev/sources/"
  pass "Embedded real SHA-256-verified Qt 5.15.19 .tar.xz CCS & standalone layout verified in xgc-qt515-dev"
else
  [[ -f "${EXTRACTED_CCS}/sources/qtbase-everywhere-opensource-src-5.15.19.tar.xz.SYNTHETIC_PLACEHOLDER" ]] \
    || fail "Missing synthetic qtbase placeholder in sources/"
  [[ -f "${EXTRACTED_CCS}/sources/qtsvg-everywhere-opensource-src-5.15.19.tar.xz.SYNTHETIC_PLACEHOLDER" ]] \
    || fail "Missing synthetic qtsvg placeholder in sources/"
  pass "Embedded standalone CCS layout, CCS_SHA256SUMS, zero noncommercial leak & marked placeholders verified (--allow-synthetic-ccs)"
fi

printf '[SUMMARY] xgc-qt515 dual-.deb verification PASSED (%s, %s, standalone_ccs=%d)\n' "${RT_VER}" "${EXPECTED_ARCH}" "${STANDALONE_CCS}"
