#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only OR GPL-3.0-only WITH Qt-GPL-exception-1.0
# Split a staged Qt 5.15.19 install prefix into two clean Debian packages:
#   - xgc-qt515-runtime_<version>_<arch>.deb
#   - xgc-qt515-dev_<version>_<arch>.deb  (Depends: xgc-qt515-runtime (= <version>))
#
# Works BOTH inside the full XGC repository (installing optional separate aggregate
# cmake/XgcQt515Guard.cmake) AND standalone directly from an extracted
# /usr/share/xgc-qt515/corresponding-source/ directory (zero noncommercial files required!).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
QT_VERSION="5.15.19"
UNIFIED_PREFIX="/opt/xgc/toolchains/qt/${QT_VERSION}"
CCS_INSTALL_DIR="/usr/share/xgc-qt515/corresponding-source"

STAGED_QT_DIR=""
CONFIG_SUMMARY=""
OUTPUT_DIR=""
DISTRO=""
ARCH="amd64"
VERSION=""
BASE_VERSION="${BASE_VERSION:-5.15.19-2}"
TARBALLS_DIR=""
QT_SRC_DIR=""
SYNTHETIC_CCS_PLACEHOLDERS=0
VERIFY_EXISTING_RUNPATH=0
CCS_MIRROR_URL="${CCS_MIRROR_URL:-https://download.qt.io/archive/qt/5.15/${QT_VERSION}/submodules/}"

usage() {
  cat <<USAGE >&2
Usage: $(basename "$0") --staged-qt DIR --config-summary FILE --output-dir DIR \\
  --distro focal|noble --version VER --qt-src-dir DIR \\
  (--tarballs-dir DIR | --synthetic-ccs-placeholders) \\
  [--arch amd64] [--base-version 5.15.19-2] [--verify-existing-runpath]
USAGE
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --staged-qt) STAGED_QT_DIR="$2"; shift 2 ;;
    --config-summary) CONFIG_SUMMARY="$2"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    --distro) DISTRO="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --base-version) BASE_VERSION="$2"; shift 2 ;;
    --tarballs-dir) TARBALLS_DIR="$2"; shift 2 ;;
    --qt-src-dir) QT_SRC_DIR="$2"; shift 2 ;;
    --synthetic-ccs-placeholders) SYNTHETIC_CCS_PLACEHOLDERS=1; shift ;;
    --verify-existing-runpath) VERIFY_EXISTING_RUNPATH=1; shift ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage ;;
  esac
done

[[ -n "${STAGED_QT_DIR}" && -n "${CONFIG_SUMMARY}" && -n "${OUTPUT_DIR}" && -n "${DISTRO}" && -n "${VERSION}" && -n "${QT_SRC_DIR}" ]] || usage
[[ -d "${STAGED_QT_DIR}/lib" ]] || { echo "ERROR: Missing staged Qt lib dir: ${STAGED_QT_DIR}/lib" >&2; exit 1; }
[[ -f "${CONFIG_SUMMARY}" ]] || { echo "ERROR: Missing config.summary: ${CONFIG_SUMMARY}" >&2; exit 1; }
[[ -d "${QT_SRC_DIR}" ]] || { echo "ERROR: Missing unpacked Qt source dir: ${QT_SRC_DIR}" >&2; exit 1; }
[[ "${DISTRO}" == "focal" || "${DISTRO}" == "noble" ]] || { echo "ERROR: Unsupported distro: ${DISTRO}" >&2; exit 1; }
command -v dpkg-shlibdeps >/dev/null 2>&1 || { echo "ERROR: dpkg-shlibdeps is required" >&2; exit 1; }

if [[ "${SYNTHETIC_CCS_PLACEHOLDERS}" -eq 0 ]]; then
  [[ -n "${TARBALLS_DIR}" && -d "${TARBALLS_DIR}" ]] || {
    echo "ERROR: --tarballs-dir with SHA-256-verified Qt 5.15.19 .tar.xz archives is required" >&2
    exit 1
  }
fi

case "${ARCH}" in
  amd64) EXPECTED_ELF_MACHINE="Advanced Micro Devices X86-64" ;;
  *) echo "ERROR: Unsupported architecture (amd64 only): ${ARCH}" >&2; exit 1 ;;
esac

if ! command -v patchelf >/dev/null 2>&1 && [[ "${VERIFY_EXISTING_RUNPATH}" -ne 1 ]]; then
  echo "ERROR: patchelf is required for production packaging (pass --verify-existing-runpath only for offline synthetic tests)" >&2
  exit 1
fi

LGPL_FILE="${REPO_ROOT}/licenses/COPYING.LGPL3"
GPL_FILE="${REPO_ROOT}/licenses/COPYING.GPL3"
QT_EX_FILE="${REPO_ROOT}/licenses/Qt-GPL-exception-1.0.txt"
CHECKSUMS_FILE="${SCRIPT_DIR}/checksums.sha256"
COLLECTOR_PY="${SCRIPT_DIR}/collect-qt-third-party-notices.py"

for req in "${LGPL_FILE}" "${GPL_FILE}" "${QT_EX_FILE}" "${CHECKSUMS_FILE}" "${COLLECTOR_PY}"; do
  [[ -f "${req}" ]] || { echo "ERROR: Missing required CCS compliance file: ${req}" >&2; exit 1; }
done

# Optional separate aggregate XGC helper (present in XGC repo; intentionally ABSENT in pure standalone CCS!)
GUARD_FILE="${REPO_ROOT}/cmake/XgcQt515Guard.cmake"
NC_LIC_FILE="${REPO_ROOT}/licenses/LicenseRef-XGC-NonCommercial-1.0.txt"
INCLUDE_XGC_GUARD=0
if [[ -f "${GUARD_FILE}" && -f "${NC_LIC_FILE}" ]]; then
  INCLUDE_XGC_GUARD=1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/xgc-qt515-pkg.XXXXXX")"
trap 'rm -rf "${WORK:-}"' EXIT

# 0. Collect and verify THIRD_PARTY_NOTICES.txt from config.summary + qt_attribution.json (fail closed)
THIRD_PARTY_TXT="${WORK}/THIRD_PARTY_NOTICES.txt"
python3 "${COLLECTOR_PY}" \
  --qt-src-dir "${QT_SRC_DIR}" \
  --config-summary "${CONFIG_SUMMARY}" \
  --qt-version "${QT_VERSION}" \
  --out "${THIRD_PARTY_TXT}"

# Generate durable anonymous CCS_MANIFEST.txt (exact suite-scoped pool URL, zero email offer)
CCS_MANIFEST="${WORK}/CCS_MANIFEST.txt"
cat > "${CCS_MANIFEST}" <<CCS_MANIFEST_EOF
XGC Qt ${QT_VERSION} Toolchain - Durable Anonymous Complete Corresponding Source (CCS)
======================================================================================

Package Version: ${VERSION} (${DISTRO}/${ARCH})
Base Release Tag: v${BASE_VERSION}

Complete Corresponding Source (CCS) is distributed anonymously and durably without
requiring email correspondence or temporary CI run artifacts:

1. Same-Version Embedded CCS Package (xgc-qt515-dev on https://apt.xgroundcontrol.com):
   - APT command:
       apt-get download xgc-qt515-dev=${VERSION}
   - Deterministic APT pool URL:
       https://apt.xgroundcontrol.com/pool/${DISTRO}/main/x/xgc-qt515-dev/xgc-qt515-dev_${VERSION}_${ARCH}.deb
   - Installed/embedded self-contained CCS directory inside xgc-qt515-dev:
       ${CCS_INSTALL_DIR}/
     Contains real relative layout: sources/*.tar.xz (both SHA-256-verified
     upstream Qt ${QT_VERSION} archives), packaging/, ci/, licenses/
     (COPYING.LGPL3, COPYING.GPL3, Qt-GPL-exception-1.0.txt — zero noncommercial
     files), config.summary, BUILD_FROM_CCS.md, and CCS_SHA256SUMS.

2. Public Source Repository Release Tag:
   - https://github.com/XGroundControl/xgc-qt515/tree/v${BASE_VERSION}

3. Canonical Upstream Qt ${QT_VERSION} Submodule Archives (Verified SHA-256):
   - Mirror: ${CCS_MIRROR_URL}
   - qtbase-everywhere-opensource-src-5.15.19.tar.xz
     Size: 51588440 bytes
     SHA-256: 51e91c73abacab81e64efd01bf95794e79c0e605ad80947a024769f0dd620a32
   - qtsvg-everywhere-opensource-src-5.15.19.tar.xz
     Size: 1867700 bytes
     SHA-256: cabc95fc12fa84c92e95f08660742a0ce297e6db3deadbefbe7fbec4769b8c13
   - Upstream obligations reference:
     https://www.qt.io/development/open-source-lgpl-obligations
CCS_MANIFEST_EOF

RT_ROOT="${WORK}/xgc-qt515-runtime"
DEV_ROOT="${WORK}/xgc-qt515-dev"

mkdir -p \
  "${RT_ROOT}/DEBIAN" \
  "${RT_ROOT}${UNIFIED_PREFIX}/lib" \
  "${RT_ROOT}${UNIFIED_PREFIX}/plugins" \
  "${RT_ROOT}/usr/share/doc/xgc-qt515-runtime" \
  "${DEV_ROOT}/DEBIAN" \
  "${DEV_ROOT}${UNIFIED_PREFIX}/lib" \
  "${DEV_ROOT}/usr/share/doc/xgc-qt515-dev" \
  "${DEV_ROOT}${CCS_INSTALL_DIR}/sources" \
  "${DEV_ROOT}${CCS_INSTALL_DIR}/packaging/debian" \
  "${DEV_ROOT}${CCS_INSTALL_DIR}/ci" \
  "${DEV_ROOT}${CCS_INSTALL_DIR}/licenses"

# 1. Stage runtime shared libs (*.so.5*) and dynamically copy ALL compiled plugin subdirs
#    (never hardcode a fixed subset; hard-forbid wayland*, *gtk3*, printsupport / cupsprintersupport)
cp -a "${STAGED_QT_DIR}/lib"/libQt5*.so.5* "${RT_ROOT}${UNIFIED_PREFIX}/lib/"
if [[ -d "${STAGED_QT_DIR}/plugins" ]]; then
  if find "${STAGED_QT_DIR}/plugins" -iregex '.*\(wayland\|libqgtk3\|printsupport\|cupsprintersupport\).*' | grep -q .; then
    echo "ERROR: Forbidden plugin (wayland/gtk3/printsupport) present in staged Qt plugins!" >&2
    exit 1
  fi
  for pdir in "${STAGED_QT_DIR}/plugins"/*; do
    [[ -d "${pdir}" ]] || continue
    cp -a "${pdir}" "${RT_ROOT}${UNIFIED_PREFIX}/plugins/"
  done
fi

# 2. Enforce DT_RUNPATH (and hard-forbid DT_RPATH) + target-arch match + strip
enforce_elf_tree() {
  local dir="$1"
  local expected_rpath="$2"
  local elf dyn machine
  while IFS= read -r elf; do
    [[ -L "${elf}" ]] && continue
    file -b "${elf}" | grep -q '^ELF' || continue
    machine="$(readelf -h "${elf}" | awk -F: '/Machine:/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}')"
    if [[ "${machine}" != "${EXPECTED_ELF_MACHINE}" ]]; then
      echo "ERROR: Foreign-arch ELF (${machine} != ${EXPECTED_ELF_MACHINE}): ${elf}" >&2
      exit 1
    fi
    if command -v patchelf >/dev/null 2>&1; then
      patchelf --set-rpath "${expected_rpath}" "${elf}"
    fi
    strip --strip-unneeded "${elf}" 2>/dev/null || true
    dyn="$(readelf -d "${elf}")"
    if grep -q '(RPATH)' <<<"${dyn}"; then
      echo "ERROR: Forbidden DT_RPATH in ${elf}" >&2
      exit 1
    fi
    if ! grep -Fq "[${expected_rpath}]" <<<"${dyn}"; then
      echo "ERROR: Expected DT_RUNPATH [${expected_rpath}] not found in ${elf}" >&2
      exit 1
    fi
  done < <(find "${dir}" -type f \( -name '*.so' -o -name '*.so.*' \) | sort)
}

enforce_elf_tree "${RT_ROOT}${UNIFIED_PREFIX}/lib" '$ORIGIN'
enforce_elf_tree "${RT_ROOT}${UNIFIED_PREFIX}/plugins" '$ORIGIN/../../lib'

# 3. Stage development files (headers, tools, CMake, pkg-config, .prl, unversioned .so links, optional guard)
cp -a "${STAGED_QT_DIR}/bin" "${DEV_ROOT}${UNIFIED_PREFIX}/"
cp -a "${STAGED_QT_DIR}/include" "${DEV_ROOT}${UNIFIED_PREFIX}/"
cp -a "${STAGED_QT_DIR}/mkspecs" "${DEV_ROOT}${UNIFIED_PREFIX}/"
cp -a "${STAGED_QT_DIR}/lib/cmake" "${DEV_ROOT}${UNIFIED_PREFIX}/lib/"
cp -a "${STAGED_QT_DIR}/lib/pkgconfig" "${DEV_ROOT}${UNIFIED_PREFIX}/lib/"
find "${STAGED_QT_DIR}/lib" -maxdepth 1 -type f -name '*.prl' -exec cp -a {} "${DEV_ROOT}${UNIFIED_PREFIX}/lib/" \;
find "${STAGED_QT_DIR}/lib" -maxdepth 1 -type l -name 'libQt5*.so' -exec cp -a {} "${DEV_ROOT}${UNIFIED_PREFIX}/lib/" \;

if [[ "${INCLUDE_XGC_GUARD}" -eq 1 ]]; then
  mkdir -p "${DEV_ROOT}${UNIFIED_PREFIX}/lib/cmake/XgcQt515"
  cp -a "${GUARD_FILE}" "${DEV_ROOT}${UNIFIED_PREFIX}/lib/cmake/XgcQt515/XgcQt515Guard.cmake"
  chmod 0644 "${DEV_ROOT}${UNIFIED_PREFIX}/lib/cmake/XgcQt515/XgcQt515Guard.cmake"
fi

# 3b. Prune unshipped STATIC IMPORTED / .a metadata (shared-library-only SDK; ZERO .a archives!)
#     Removes staticlib CMake configs, .pc, .prl, and qt_lib_*.pri (plus internal-only dev metadata
#     like Qt5XcbQpa whose CMake/prl/pri depends on pruned static *Support archives, while keeping
#     libQt5XcbQpa.so.5* intact in xgc-qt515-runtime and keeping all 12 public shared modules + *_private.pri intact!)
find "${DEV_ROOT}${UNIFIED_PREFIX}" -type f -name '*.a' -delete 2>/dev/null || true

python3 - "${DEV_ROOT}${UNIFIED_PREFIX}" "${RT_ROOT}${UNIFIED_PREFIX}/lib" <<'PRUNE_STATIC_PY'
from __future__ import annotations
import re, shutil, sys
from pathlib import Path

dev_pfx, rt_lib = Path(sys.argv[1]), Path(sys.argv[2])
cmake_dir = dev_pfx / "lib" / "cmake"
pc_dir = dev_pfx / "lib" / "pkgconfig"
dev_lib = dev_pfx / "lib"
pri_dir = dev_pfx / "mkspecs" / "modules"

# Shipped shared Qt5 module names in runtime (e.g. Qt5Core, Qt5Gui, ..., Qt5XcbQpa)
shipped_mods: set[str] = set()
for so in rt_lib.glob("libQt5*.so.*"):
    m = re.match(r"^lib(Qt5[A-Za-z0-9_]+)\.so\.", so.name)
    if m:
        shipped_mods.add(m.group(1))

pruned_mods: set[str] = set()
pruned_pri_keys: set[str] = set()

# 1. Detect STATIC IMPORTED or .a-targeted modules from CMake configs
mod_deps: dict[str, set[str]] = {}
internal_mods: set[str] = set()
if cmake_dir.is_dir():
    for cfg in sorted(cmake_dir.glob("Qt5*/Qt5*Config.cmake")):
        mod = cfg.parent.name
        if mod == "Qt5":
            continue
        txt = cfg.read_text(encoding="utf-8", errors="replace")
        is_static = bool(re.search(r"add_library\s*\(\s*Qt5::\w+\s+STATIC\s+IMPORTED", txt))
        has_a_target = bool(re.search(r'_populate_\w+_target_properties\([^)]*"[^"]+\.a"', txt))
        if is_static or has_a_target or mod not in shipped_mods:
            pruned_mods.add(mod)
        deps_raw = re.findall(r'set\(_Qt5\w+_MODULE_DEPENDENCIES\s+"([^"]*)"\)', txt)
        dep_set: set[str] = set()
        for chunk in deps_raw:
            for tok in chunk.replace(";", " ").split():
                if tok:
                    dep_set.add(tok if tok.startswith("Qt5") else f"Qt5{tok}")
        mod_deps[mod] = dep_set

# 2. Detect .a / staticlib modules from .prl files (and record internal_module flags)
for prl in sorted(dev_lib.glob("libQt5*.prl")):
    mod = prl.stem[3:] if prl.stem.startswith("lib") else prl.stem
    txt = prl.read_text(encoding="utf-8", errors="replace")
    is_static = bool(re.search(r"^QMAKE_PRL_TARGET[ \t]*=[ \t]*\S+\.a\b", txt, re.M)) or bool(
        re.search(r"^QMAKE_PRL_CONFIG[ \t]*=[^\n]*\bstaticlib\b", txt, re.M)
    )
    if re.search(r"^QMAKE_PRL_CONFIG[ \t]*=[^\n]*\binternal_module\b", txt, re.M):
        internal_mods.add(mod)
    if is_static or mod not in shipped_mods:
        pruned_mods.add(mod)

# 3. Detect staticlib / unshipped .pri modules from mkspecs/modules/qt_lib_*.pri
pri_info: dict[str, tuple[Path, str, bool, bool, list[str]]] = {}
if pri_dir.is_dir():
    for pri in sorted(pri_dir.glob("qt_lib_*.pri")):
        key = pri.stem[len("qt_lib_"):]
        txt = pri.read_text(encoding="utf-8", errors="replace")
        is_static = bool(re.search(r"^QT\.[^.\s]+\.module_config[ \t]*=[^\n]*\bstaticlib\b", txt, re.M))
        is_internal = bool(re.search(r"^QT\.[^.\s]+\.module_config[ \t]*=[^\n]*\binternal_module\b", txt, re.M))
        m_mod = re.search(r"^QT\.[^.\s]+\.module[ \t]*=[ \t]*([^\s\n]*)", txt, re.M)
        mod = m_mod.group(1) if m_mod else ""
        m_dep = re.search(r"^QT\.[^.\s]+\.depends[ \t]*=[ \t]*([^\n]*)", txt, re.M)
        deps = m_dep.group(1).split() if m_dep else []
        pri_info[key] = (pri, mod, is_static, is_internal, deps)
        if is_internal and mod:
            internal_mods.add(mod)
        if is_static or (mod and mod not in shipped_mods):
            pruned_pri_keys.add(key)
            if mod:
                pruned_mods.add(mod)

# 4. Transitive closure: if an internal_module (e.g. Qt5XcbQpa) depends on a pruned static module,
#    prune its dev metadata (keeping its runtime .so.5* intact in xgc-qt515-runtime!);
#    if any PUBLIC shared module depends on a pruned module, fail closed!
changed = True
while changed:
    changed = False
    for mod, deps in list(mod_deps.items()):
        if mod in pruned_mods:
            continue
        bad = deps & pruned_mods
        if bad:
            if mod in internal_mods:
                pruned_mods.add(mod)
                changed = True
            else:
                raise SystemExit(f"ERROR: Public shared module {mod} depends on pruned static module(s): {sorted(bad)}")
    for key, (_p, mod, _st, is_int, deps) in pri_info.items():
        if key in pruned_pri_keys:
            continue
        if (mod and mod in pruned_mods) or any(d in pruned_pri_keys for d in deps):
            if is_int or key.endswith("_private") or (mod and mod in pruned_mods):
                pruned_pri_keys.add(key)
                if mod:
                    pruned_mods.add(mod)
                changed = True
            else:
                raise SystemExit(f"ERROR: Public shared .pri qt_lib_{key}.pri depends on pruned static .pri: {deps}")

# 5. Execute pruning across CMake, .prl, .pc, unversioned dev .so symlink, and mkspecs/modules/qt_lib_*.pri
removed_counts = {"cmake": 0, "prl": 0, "pc": 0, "pri": 0, "dev_so": 0}
for mod in sorted(pruned_mods):
    cdir = cmake_dir / mod
    if cdir.is_dir():
        shutil.rmtree(cdir)
        removed_counts["cmake"] += 1
    for ext in (".prl", ".la"):
        fp = dev_lib / f"lib{mod}{ext}"
        if fp.exists():
            fp.unlink()
            if ext == ".prl":
                removed_counts["prl"] += 1
    dev_so = dev_lib / f"lib{mod}.so"
    if dev_so.is_symlink() or dev_so.exists():
        dev_so.unlink()
        removed_counts["dev_so"] += 1
    pc = pc_dir / f"{mod}.pc"
    if pc.exists():
        pc.unlink()
        removed_counts["pc"] += 1

# Also prune any .pc whose Libs: references an unshipped -lQt5<Mod> or pruned module
if pc_dir.is_dir():
    for pc in sorted(pc_dir.glob("Qt5*.pc")):
        txt = pc.read_text(encoding="utf-8", errors="replace")
        libs = re.findall(r"-l(Qt5[A-Za-z0-9_]+)\b", txt)
        if any(l in pruned_mods or l not in shipped_mods for l in libs):
            pc.unlink()
            removed_counts["pc"] += 1

for key in sorted(pruned_pri_keys):
    pri = pri_dir / f"qt_lib_{key}.pri"
    if pri.exists():
        pri.unlink()
        removed_counts["pri"] += 1

print(
    f"[package-debs] Pruned unshipped static/internal-static metadata: "
    f"mods={len(pruned_mods)} cmake={removed_counts['cmake']} prl={removed_counts['prl']} "
    f"pc={removed_counts['pc']} pri={removed_counts['pri']}"
)
PRUNE_STATIC_PY

# Scrub QMAKE_PRL_BUILD_DIR and verify zero /tmp/ or build-host path leaks in -dev metadata
find "${DEV_ROOT}${UNIFIED_PREFIX}/lib" -maxdepth 1 -type f -name '*.prl' -exec \
  sed -i -E '/^QMAKE_PRL_BUILD_DIR[[:space:]]*=/d' {} +

LEAKS="$(grep -rnE '/tmp/|/workspace/|/work/|/github/workspace/|/home/|/dev/shm/' \
  "${DEV_ROOT}${UNIFIED_PREFIX}/lib/cmake" \
  "${DEV_ROOT}${UNIFIED_PREFIX}/lib/pkgconfig" \
  "${DEV_ROOT}${UNIFIED_PREFIX}/lib"/*.prl 2>/dev/null || true)"
if [[ -n "${LEAKS}" ]]; then
  echo "ERROR: Build-host path leaks found in xgc-qt515-dev metadata:" >&2
  printf '%s\n' "${LEAKS}" | head -n 30 >&2
  exit 1
fi

# 4. Compute REAL runtime & dev Depends via dpkg-shlibdeps + debian/shlibs.local (fail closed!)
SHLIB_CTX="${WORK}/shlibdeps-ctx"
mkdir -p "${SHLIB_CTX}/debian"

cat > "${SHLIB_CTX}/debian/control" <<'SHLIB_CTRL'
Source: xgc-qt515
Section: libs
Priority: optional
Maintainer: XGroundControl Maintainers <apt@xgroundcontrol.com>

Package: xgc-qt515-runtime
Architecture: any

Package: xgc-qt515-dev
Architecture: any
SHLIB_CTRL

: > "${SHLIB_CTX}/debian/shlibs.local.raw"
RT_ELFS=()
while IFS= read -r elf; do
  [[ -L "${elf}" ]] && continue
  file -b "${elf}" | grep -q '^ELF' || continue
  RT_ELFS+=("${elf}")
  soname="$(readelf -d "${elf}" | awk '/\(SONAME\)/ {gsub(/^.*\[|\].*$/, "", $NF); print $NF; exit}')"
  if [[ -n "${soname}" && "${soname}" == *.so.* ]]; then
    libname="${soname%%.so.*}"
    sover="${soname#*.so.}"
    printf '%s %s xgc-qt515-runtime (= %s)\n' "${libname}" "${sover}" "${VERSION}" >> "${SHLIB_CTX}/debian/shlibs.local.raw"
  fi
done < <(find "${RT_ROOT}${UNIFIED_PREFIX}/lib" "${RT_ROOT}${UNIFIED_PREFIX}/plugins" -type f \( -name '*.so' -o -name '*.so.*' \) | sort)

(( ${#RT_ELFS[@]} > 0 )) || { echo "ERROR: Zero runtime ELFs found for dpkg-shlibdeps" >&2; exit 1; }
LC_ALL=C sort -u "${SHLIB_CTX}/debian/shlibs.local.raw" > "${SHLIB_CTX}/debian/shlibs.local"
[[ -s "${SHLIB_CTX}/debian/shlibs.local" ]] || { echo "ERROR: Empty debian/shlibs.local (missing SONAME on libQt5*.so)" >&2; exit 1; }

(
  cd "${SHLIB_CTX}"
  dpkg-shlibdeps \
    -T"${SHLIB_CTX}/runtime.substvars" \
    -l"${RT_ROOT}${UNIFIED_PREFIX}/lib" \
    "${RT_ELFS[@]}"
)

DEV_ELFS=()
while IFS= read -r binf; do
  [[ -L "${binf}" ]] && continue
  file -b "${binf}" | grep -q '^ELF' || continue
  DEV_ELFS+=("${binf}")
done < <(find "${DEV_ROOT}${UNIFIED_PREFIX}/bin" -maxdepth 1 -type f | sort)

if (( ${#DEV_ELFS[@]} > 0 )); then
  (
    cd "${SHLIB_CTX}"
    dpkg-shlibdeps \
      -T"${SHLIB_CTX}/dev.substvars" \
      -l"${RT_ROOT}${UNIFIED_PREFIX}/lib" \
      "${DEV_ELFS[@]}"
  )
else
  : > "${SHLIB_CTX}/dev.substvars"
fi

readarray -t COMPUTED_DEPS < <(
  python3 - "${SHLIB_CTX}/runtime.substvars" "${SHLIB_CTX}/dev.substvars" "${VERSION}" <<'DEPS_PY'
from __future__ import annotations
import re, sys
from pathlib import Path

rt_path, dev_path, ver = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]

def parse_shlibs(p: Path) -> list[str]:
    if not p.is_file():
        return []
    for line in p.read_text(encoding="utf-8").splitlines():
        if line.startswith("shlibs:Depends="):
            raw = line.split("=", 1)[1].strip()
            return [x.strip() for x in raw.split(",") if x.strip()]
    return []

def pkg_atoms(dep_clause: str) -> list[str]:
    atoms = []
    for alt in dep_clause.split("|"):
        name = alt.strip().split()[0] if alt.strip() else ""
        if name:
            atoms.append(name.split(":", 1)[0])
    return atoms

FORBIDDEN_COMMON = re.compile(r"^(libqt5|qtbase5|qt5-|qtsvg5|qtchooser|ros-|xgc-ros|catkin|rviz|gazebo|moveit)", re.I)

rt_deps: list[str] = []
for clause in parse_shlibs(rt_path):
    atoms = pkg_atoms(clause)
    if atoms == ["xgc-qt515-runtime"]:
        continue
    for a in atoms:
        if a == "xgc-qt515-runtime":
            raise SystemExit(f"ERROR: Unexpected self-dependency alternative in runtime Depends: {clause}")
        if FORBIDDEN_COMMON.match(a):
            raise SystemExit(f"ERROR: Forbidden system Qt/ROS dependency in runtime Depends: {clause}")
        if a.endswith("-dev"):
            raise SystemExit(f"ERROR: Forbidden -dev package leaked into runtime Depends: {clause}")
    if clause not in rt_deps:
        rt_deps.append(clause)

if not rt_deps:
    raise SystemExit("ERROR: Empty runtime Depends after dpkg-shlibdeps")

dev_extra: list[str] = []
for clause in parse_shlibs(dev_path):
    atoms = pkg_atoms(clause)
    if atoms == ["xgc-qt515-runtime"]:
        continue
    for a in atoms:
        if FORBIDDEN_COMMON.match(a):
            raise SystemExit(f"ERROR: Forbidden system Qt/ROS dependency in dev Depends: {clause}")
    if clause not in dev_extra:
        dev_extra.append(clause)

minimal_gl = "libgl-dev | libgl1-mesa-dev"
if minimal_gl not in dev_extra:
    dev_extra.append(minimal_gl)

print(", ".join(rt_deps))
print(", ".join(dev_extra))
DEPS_PY
)
RUNTIME_DEPENDS="${COMPUTED_DEPS[0]}"
DEV_DEPENDS="${COMPUTED_DEPS[1]}"

# 5. Embed Self-Contained Standalone CCS (REAL relative directory layout, ZERO XGC noncommercial files!)
CCS_DST="${DEV_ROOT}${CCS_INSTALL_DIR}"
if [[ "${SYNTHETIC_CCS_PLACEHOLDERS}" -eq 0 ]]; then
  (cd "${TARBALLS_DIR}" && sha256sum --strict --check "${CHECKSUMS_FILE}")
  cp -a "${TARBALLS_DIR}/qtbase-everywhere-opensource-src-${QT_VERSION}.tar.xz" "${CCS_DST}/sources/"
  cp -a "${TARBALLS_DIR}/qtsvg-everywhere-opensource-src-${QT_VERSION}.tar.xz" "${CCS_DST}/sources/"
else
  cat > "${CCS_DST}/sources/qtbase-everywhere-opensource-src-${QT_VERSION}.tar.xz.SYNTHETIC_PLACEHOLDER" <<'PH_EOF'
SYNTHETIC_OFFLINE_VM_PLACEHOLDER: Real CI packaging embeds SHA-256-verified qtbase-everywhere-opensource-src-5.15.19.tar.xz (51588440 bytes, 51e91c73abacab81e64efd01bf95794e79c0e605ad80947a024769f0dd620a32).
PH_EOF
  cat > "${CCS_DST}/sources/qtsvg-everywhere-opensource-src-${QT_VERSION}.tar.xz.SYNTHETIC_PLACEHOLDER" <<'PH_EOF'
SYNTHETIC_OFFLINE_VM_PLACEHOLDER: Real CI packaging embeds SHA-256-verified qtsvg-everywhere-opensource-src-5.15.19.tar.xz (1867700 bytes, cabc95fc12fa84c92e95f08660742a0ce297e6db3deadbefbe7fbec4769b8c13).
PH_EOF
fi

for sfile in checksums.sha256 fetch-sources.sh build-qt515.sh package-debs.sh build-debs-in-docker.sh collect-qt-third-party-notices.py; do
  cp -a "${SCRIPT_DIR}/${sfile}" "${CCS_DST}/packaging/${sfile}"
done
for dfile in xgc-qt515-runtime.control.in xgc-qt515-dev.control.in copyright.in; do
  cp -a "${SCRIPT_DIR}/debian/${dfile}" "${CCS_DST}/packaging/debian/${dfile}"
done
cp -a "${REPO_ROOT}/ci/Dockerfile" "${CCS_DST}/ci/Dockerfile"
for hostf in "${REPO_ROOT}/ci/apt-host-"*.txt; do
  [[ -f "${hostf}" ]] && cp -a "${hostf}" "${CCS_DST}/ci/"
done
cp -a "${LGPL_FILE}" "${CCS_DST}/licenses/COPYING.LGPL3"
cp -a "${GPL_FILE}" "${CCS_DST}/licenses/COPYING.GPL3"
cp -a "${QT_EX_FILE}" "${CCS_DST}/licenses/Qt-GPL-exception-1.0.txt"
cp -a "${CONFIG_SUMMARY}" "${CCS_DST}/config.summary"

cat > "${CCS_DST}/BUILD_FROM_CCS.md" <<CCS_README
<!-- SPDX-License-Identifier: LGPL-3.0-only OR GPL-3.0-only WITH Qt-GPL-exception-1.0 -->
# Rebuilding Qt ${QT_VERSION} Standalone From Complete Corresponding Source (CCS)

This directory is self-contained under LGPL-3.0-only / GPL-3.0-only WITH Qt-GPL-exception-1.0
(zero noncommercial files required).

1. Verify integrity:
   \`sha256sum --strict --check CCS_SHA256SUMS\`
2. Install build dependencies listed in \`ci/apt-host-${DISTRO}.txt\` (or build \`ci/Dockerfile\`).
3. Compile unmodified upstream Qt ${QT_VERSION} (\`qtbase\` + \`qtsvg\`):
   \`WORK_DIR=/tmp/qt-build TARBALLS_DIR=\$PWD/sources QT_PREFIX=/opt/xgc/toolchains/qt/${QT_VERSION} bash packaging/build-qt515.sh\`
4. Package \`xgc-qt515-runtime\` + \`xgc-qt515-dev\` standalone:
   \`bash packaging/package-debs.sh --staged-qt /opt/xgc/toolchains/qt/${QT_VERSION} --config-summary /tmp/qt-build/config.summary --tarballs-dir \$PWD/sources --qt-src-dir /tmp/qt-build/src --output-dir /tmp/qt-debs --distro ${DISTRO} --arch ${ARCH} --version ${VERSION} --base-version ${BASE_VERSION}\`
CCS_README

(
  cd "${CCS_DST}"
  find . -type f ! -name 'CCS_SHA256SUMS' | sed 's|^\./||' | LC_ALL=C sort | xargs sha256sum > CCS_SHA256SUMS
  sha256sum --strict --check CCS_SHA256SUMS >/dev/null
)

# 5b. Fail-closed 1-to-1 parity check: EVERY Qt5*_*Plugin.cmake in -dev MUST reference an existing ELF .so in -runtime
python3 - "${DEV_ROOT}${UNIFIED_PREFIX}/lib/cmake" "${RT_ROOT}${UNIFIED_PREFIX}/plugins" <<'PLUGIN_PARITY_PY'
import re, sys
from pathlib import Path

cmake_dir, plugins_dir = Path(sys.argv[1]), Path(sys.argv[2])
pat = re.compile(r'_populate_[A-Za-z0-9_]+_plugin_properties\s*\(\s*\S+\s+\S+\s+"([^"]+\.so)"')
forbid = re.compile(r'(wayland|libqgtk3|printsupport|cupsprintersupport)', re.I)

plugin_cmakes = sorted(cmake_dir.glob("Qt5*/Qt5*_*Plugin.cmake"))
missing = []
checked = 0
for pf in plugin_cmakes:
    text = pf.read_text(encoding="utf-8", errors="replace")
    refs = pat.findall(text)
    if not refs:
        raise SystemExit(f"ERROR: Could not parse plugin .so target in {pf}")
    for rel in refs:
        checked += 1
        if forbid.search(rel):
            raise SystemExit(f"ERROR: Forbidden plugin target '{rel}' referenced by {pf}")
        target = plugins_dir / rel
        if not target.is_file():
            missing.append(f"{pf.name} -> {rel}")

if missing:
    raise SystemExit("ERROR: Dangling Qt5*_*Plugin.cmake without matching runtime .so: " + ", ".join(missing))
print(f"[package-debs] 1-to-1 CMake plugin parity verified ({checked} plugin targets across {len(plugin_cmakes)} files)")
PLUGIN_PARITY_PY

# 6. Enforce ZERO forbidden GPLv3-only & Wayland artifacts across both packages
for pkg_dir in "${RT_ROOT}" "${DEV_ROOT}"; do
  bad="$(find "${pkg_dir}" -iregex '.*\(Qt5Charts\|Qt5DataVisualization\|Qt5NetworkAuth\|Qt5VirtualKeyboard\|Qt5WebGL\|Qt5Quick3D\|Qt5Wayland\|libqwayland\).*' 2>/dev/null || true)"
  if [[ -n "${bad}" ]]; then
    echo "ERROR: Forbidden GPLv3-only or Wayland artifacts found under ${pkg_dir}:" >&2
    printf '%s\n' "${bad}" >&2
    exit 1
  fi
done

# 7. Render Debian control files (using '#' delimiter because Depends contains '|')
sed \
  -e "s#@VERSION@#${VERSION}#g" \
  -e "s#@ARCH@#${ARCH}#g" \
  -e "s#@RUNTIME_DEPENDS@#${RUNTIME_DEPENDS}#g" \
  "${SCRIPT_DIR}/debian/xgc-qt515-runtime.control.in" > "${RT_ROOT}/DEBIAN/control"

sed \
  -e "s#@VERSION@#${VERSION}#g" \
  -e "s#@ARCH@#${ARCH}#g" \
  -e "s#@DEV_DEPENDS@#${DEV_DEPENDS}#g" \
  "${SCRIPT_DIR}/debian/xgc-qt515-dev.control.in" > "${DEV_ROOT}/DEBIAN/control"

# 8. Install compliance, CCS, and verbatim license texts (runtime + dev)
render_copyright() {
  local dst="$1"
  local pkg_role="$2"
  python3 - "$SCRIPT_DIR/debian/copyright.in" "$dst" "$pkg_role" "$INCLUDE_XGC_GUARD" \
    "$VERSION" "$ARCH" "$DISTRO" "$BASE_VERSION" "$CCS_MIRROR_URL" \
    "$LGPL_FILE" "$GPL_FILE" "$QT_EX_FILE" "$NC_LIC_FILE" <<'RENDER_PY'
import sys
from pathlib import Path

(tpl_path, dst_path, pkg_role, inc_guard, version, arch, distro,
 base_version, mirror_url, lgpl, gpl, qt_ex, nc_lic) = sys.argv[1:14]
tpl = Path(tpl_path).read_text(encoding="utf-8")
include_guard = (inc_guard == "1")

if pkg_role == "dev" and include_guard:
    guard_stanza = """
Files: opt/xgc/toolchains/qt/5.15.19/lib/cmake/XgcQt515/XgcQt515Guard.cmake
Copyright: 2026 XGroundControl Maintainers
License: LicenseRef-XGC-NonCommercial-1.0
Comment:
 Separate aggregate independent CMake helper file installed in xgc-qt515-dev.
 Not linked into Qt and not required to build or install Qt. Full license text
 is appended below.
"""
else:
    guard_stanza = """
Comment:
 This package contains zero LicenseRef-XGC-NonCommercial-1.0 files; all
 installed binaries, libraries, and CCS build recipes are upstream Qt 5.15.19
 under LGPL-3.0-only / GPL-3.0-only with Qt-GPL-exception-1.0.
"""

out = (
    tpl.replace("@DEV_GUARD_STANZA@", guard_stanza)
       .replace("@VERSION@", version)
       .replace("@ARCH@", arch)
       .replace("@DISTRO@", distro)
       .replace("@BASE_VERSION@", base_version)
       .replace("@CCS_MIRROR_URL@", mirror_url)
)

parts = [
    out.rstrip(),
    "\n\n--- Verbatim GNU Lesser General Public License v3.0 (COPYING.LGPL3) ---\n",
    Path(lgpl).read_text(encoding="utf-8").rstrip(),
    "\n\n--- Verbatim GNU General Public License v3.0 (COPYING.GPL3) ---\n",
    Path(gpl).read_text(encoding="utf-8").rstrip(),
    "\n\n--- Verbatim The Qt Company GPL Exception 1.0 (Qt-GPL-exception-1.0) ---\n",
    Path(qt_ex).read_text(encoding="utf-8").rstrip(),
]
if pkg_role == "dev" and include_guard:
    parts.extend([
        "\n\n--- Verbatim LicenseRef-XGC-NonCommercial-1.0 (for separate aggregate XgcQt515Guard.cmake ONLY) ---\n",
        Path(nc_lic).read_text(encoding="utf-8").rstrip(),
    ])
parts.append("\n")
Path(dst_path).write_text("".join(parts), encoding="utf-8")
RENDER_PY
}

render_copyright "${RT_ROOT}/usr/share/doc/xgc-qt515-runtime/copyright" "runtime"
render_copyright "${DEV_ROOT}/usr/share/doc/xgc-qt515-dev/copyright" "dev"

for doc_dir in "${RT_ROOT}/usr/share/doc/xgc-qt515-runtime" "${DEV_ROOT}/usr/share/doc/xgc-qt515-dev"; do
  cp -a "${THIRD_PARTY_TXT}" "${doc_dir}/THIRD_PARTY_NOTICES.txt"
  cp -a "${CCS_MANIFEST}" "${doc_dir}/CCS_MANIFEST.txt"
  cp -a "${CHECKSUMS_FILE}" "${doc_dir}/checksums.sha256"
  cp -a "${CONFIG_SUMMARY}" "${doc_dir}/config.summary"
done

# 9. Build .deb archives with deterministic root ownership and xz compression
mkdir -p "${OUTPUT_DIR}"
RT_DEB="${OUTPUT_DIR}/xgc-qt515-runtime_${VERSION}_${ARCH}.deb"
DEV_DEB="${OUTPUT_DIR}/xgc-qt515-dev_${VERSION}_${ARCH}.deb"

dpkg-deb --root-owner-group -Zxz --build "${RT_ROOT}" "${RT_DEB}" >/dev/null
dpkg-deb --root-owner-group -Zxz --build "${DEV_ROOT}" "${DEV_DEB}" >/dev/null

printf '[package-debs] Built: %s (Depends: %s) + %s (guard=%d)\n' \
  "$(basename "${RT_DEB}")" "${RUNTIME_DEPENDS}" "$(basename "${DEV_DEB}")" "${INCLUDE_XGC_GUARD}"
