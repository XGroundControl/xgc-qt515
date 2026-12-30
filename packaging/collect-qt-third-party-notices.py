#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-3.0-only OR GPL-3.0-only WITH Qt-GPL-exception-1.0
"""Inspect config.summary and upstream Qt 5.15.19 qt_attribution.json files
to emit a verified, itemized THIRD_PARTY_NOTICES.txt separating:
  - Compiled/bundled third-party components inside binaries (fail-closed)
  - System-linked external libraries (NOT bundled in binaries)
  - Uncompiled source-only third-party trees present only in upstream CCS tarballs

Strict JSON parsing is enforced by default. An audited SHA-256 allowlist covers
ONLY the 19 known upstream Qt 5.15.19 qt_attribution.json files containing raw
LF characters inside upstream Copyright/QtUsage/Description strings, preserving
exact original upstream copyright bytes. Any unallowlisted non-strict JSON fails closed."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

# Audited upstream Qt 5.15.19 qt_attribution.json files containing raw LF inside
# upstream Copyright/QtUsage/Description strings (verified read-only against official
# qtbase-everywhere-opensource-src-5.15.19.tar.xz SHA-256 51e91c73...).
AUDITED_QT51519_MULTILINE_JSON_SHA256: dict[str, str] = {
    "src/3rdparty/forkfd/qt_attribution.json": "ef8712b7bcc60b99b7de14754e023053ab9820a053b3f3b5d24b0e80a971d87b",
    "src/3rdparty/freebsd/qt_attribution.json": "49ab2d008b0f1c9ce762611bd043c951f8b9499487d772c4ddc2e003bc9bfa3c",
    "src/3rdparty/freetype/qt_attribution.json": "fcfe62c1da38e7fad98ee203d9a45b8294706b51011bba02af151805d3c905c2",
    "src/3rdparty/harfbuzz-ng/qt_attribution.json": "e2aadd276024fd63b529cef5826d84be78468d5ec2887d36f0d06af41000907c",
    "src/3rdparty/harfbuzz/qt_attribution.json": "a5a14caf3f79ed780941d2de5a583b6d0e0052bb0ac754cc65b75f801d59bc9e",
    "src/3rdparty/iaccessible2/qt_attribution.json": "ec98fa966c4955a1fad114f9b27555d9d8763d1fa50a4cee9d6dd87510c53b7a",
    "src/3rdparty/libjpeg/qt_attribution.json": "6a6c137f849fa6ba83749150c4834efe0fb7e1ba836bfe1509bd5a1ad9ad4ce5",
    "src/3rdparty/md5/qt_attribution.json": "99d59714bacbaa0cff17ed821ae65832a7ba9129420d9c49049d19d3594bf007",
    "src/3rdparty/pcre2/qt_attribution.json": "2a623fc27125fef80cbbce19caf02612366befe6feac5c8ad48efe77e0f791ba",
    "src/3rdparty/sha1/qt_attribution.json": "6dac3a89f50e6680063d171dfed9bd65ca19f2230c93385ee2a6c7a8c82e8eac",
    "src/3rdparty/sha3/qt_attribution.json": "06163014f337ea4fbdbbc6bdb1a7612a36abd1bec4030e53e737e095cd6883eb",
    "src/3rdparty/wasm/qt_attribution.json": "394bd3a281a972ec417c9ecf6991d854cec61030ff4554d2e8d0552f2e9314ae",
    "src/3rdparty/xcb/qt_attribution.json": "d63656d5c61932c0fa4d7b4f92179a22572140eb5f706437d1e4a7e45cd06611",
    "src/corelib/codecs/qt_attribution.json": "371bf15da433ca3df6efa3964d57a8a0dab0a5e6150f33984c39836a51aa2774",
    "src/corelib/io/qt_attribution.json": "d1dc0b07b14b07b5c0af80c06141fc1d18407a585829bdd4da43e46bfd03f36d",
    "src/corelib/text/qt_attribution.json": "f69041f78e6523ac2c4ce2463411a0b9ab668f79581e3c47738ca73ea7f87177",
    "src/dbus/qt_attribution.json": "b558937668edfbde8d743e74142951d7ec160ecaa2344c65f3a0ffd568da3087",
    "src/gui/painting/qt_attribution.json": "bc7c5e2020d0d25d3be6578fcb53b61c602841200fec30a63d2b107046085d8e",
    "src/testlib/3rdparty/qt_attribution.json": "237e6a902a6a595de110d54e210d97935719cc95c026266123b181fe84f2f08c",
}

# Always-compiled bundled 3rdparty components in Linux qtbase + qtsvg builds
ALWAYS_COMPILED_BUNDLED: list[tuple[str, tuple[str, ...]]] = [
    ("easing", ("easing",)),
    ("forkfd", ("forkfd",)),
    ("freebsd", ("freebsd",)),
    ("md4", ("md4",)),
    ("md5", ("md5",)),
    ("sha1", ("sha1",)),
    ("sha3", ("sha3", "keccak")),
    ("rfc6234", ("rfc6234", "sha2")),
    ("tinycbor", ("tinycbor",)),
    ("xsvg", ("xsvg",)),
]

# Conditional components determined strictly from real config.summary lines:
# (canonical_name, aliases, summary_system_regex, human_system_label)
# Match group(1) == 'no' -> BUNDLED/COMPILED-IN; 'yes' -> SYSTEM-LINKED (NOT bundled in binaries)
CONDITIONAL_SYSTEM_OR_BUNDLED: list[tuple[str, tuple[str, ...], re.Pattern[str], str]] = [
    ("bundled-xcb-xinput", ("xcb-xinput", "xcb_xinput", "bundled-xcb-xinput"),
     re.compile(r"Using system-provided xcb-xinput\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "xcb-xinput (system libxcb-xinput)"),
    ("md4c", ("md4c",),
     re.compile(r"Using system libmd4c\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "libmd4c (system MarkdownReader)"),
    ("double-conversion", ("double-conversion", "doubleconversion"),
     re.compile(r"Using system DoubleConversion\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "DoubleConversion (system libdouble-conversion)"),
    ("harfbuzz", ("harfbuzz", "harfbuzz-ng"),
     re.compile(r"Using system HarfBuzz\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "HarfBuzz (-system-harfbuzz)"),
    ("freetype", ("freetype",),
     re.compile(r"Using system FreeType\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "FreeType (-system-freetype)"),
    ("zlib", ("zlib",),
     re.compile(r"Using system zlib\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "zlib (-system-zlib)"),
    ("libpng", ("libpng",),
     re.compile(r"Using system libpng\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "libpng (-system-libpng)"),
    ("libjpeg", ("libjpeg",),
     re.compile(r"Using system libjpeg\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "libjpeg-turbo (-system-libjpeg)"),
    ("pcre2", ("pcre2",),
     re.compile(r"Using system PCRE2\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "PCRE2 (-system-pcre)"),
    ("sqlite", ("sqlite",),
     re.compile(r"Using system[- ]provided SQLite\s*\.+\s*(yes|no)\b", re.IGNORECASE),
     "SQLite3 (-system-sqlite)"),
]

# Non-Linux / non-built source-only paths inside upstream Qt tarballs
SOURCE_ONLY_PATH_MARKERS = (
    "src/3rdparty/android",
    "src/3rdparty/angle",
    "src/3rdparty/gradle",
    "src/3rdparty/iaccessible2",
    "src/3rdparty/pixman",
    "src/3rdparty/vulkanmemoryallocator",
    "src/3rdparty/wasm",
    "src/3rdparty/wintab",
    "plugins/platforms/cocoa",
    "src/testlib/3rdparty",
)

GPL_ONLY_HOST_TOOLS: tuple[str, ...] = (
    "qmake",
    "moc",
    "uic",
    "rcc",
    "qlalr",
    "qvkgen",
    "syncqt.pl",
)

EXTERNAL_ONLY_SYSTEM_LIBS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"Qt directly linked to OpenSSL\s*\.+\s*yes\b", re.I), "OpenSSL (-openssl-linked: OpenSSL 1.1 on Focal, OpenSSL 3.0 on Noble)"),
    (re.compile(r"Qt D-Bus directly linked to libdbus\s*\.+\s*yes\b", re.I), "D-Bus (-dbus-linked)"),
    (re.compile(r"\bICU\s*\.+\s*yes\b", re.I), "ICU (-icu)"),
    (re.compile(r"\bxkbcommon\s*\.+\s*yes\b", re.I), "XKBCommon (system libxkbcommon + libxkbcommon-x11)"),
    (re.compile(r"Zstandard support\s*\.+\s*yes\b", re.I), "Zstandard (system libzstd)"),
    (re.compile(r"\bFontconfig\s*\.+\s*yes\b", re.I), "Fontconfig (system libfontconfig)"),
    (re.compile(r"\bGLib\s*\.+\s*yes\b", re.I), "GLib (system libglib2.0)"),
]


def _audited_suffix(rel_posix: str) -> str | None:
    for suffix in AUDITED_QT51519_MULTILINE_JSON_SHA256:
        if rel_posix == suffix or rel_posix.endswith("/" + suffix):
            return suffix
    return None


def parse_attribution_json(json_path: Path, rel_posix: str) -> tuple[Any, bool]:
    raw_bytes = json_path.read_bytes()
    text = raw_bytes.decode("utf-8")
    try:
        return json.loads(text, strict=True), False
    except json.JSONDecodeError as exc:
        suffix = _audited_suffix(rel_posix)
        digest = hashlib.sha256(raw_bytes).hexdigest()
        if suffix is not None and AUDITED_QT51519_MULTILINE_JSON_SHA256[suffix] == digest:
            return json.loads(text, strict=False), True
        raise json.JSONDecodeError(
            f"{exc.msg} (unallowlisted non-strict JSON: path={rel_posix}, sha256={digest})",
            exc.doc,
            exc.pos,
        ) from exc


def load_attributions(qt_src_dir: Path) -> tuple[list[dict[str, Any]], int, int]:
    records: list[dict[str, Any]] = []
    file_count = 0
    adapted_count = 0
    for json_path in sorted(qt_src_dir.rglob("qt_attribution.json")):
        file_count += 1
        rel_posix = json_path.relative_to(qt_src_dir).as_posix()
        rel_dir = json_path.parent.relative_to(qt_src_dir).as_posix()
        raw, adapted = parse_attribution_json(json_path, rel_posix)
        if adapted:
            adapted_count += 1
        items = raw if isinstance(raw, list) else [raw]
        for item in items:
            if not isinstance(item, dict):
                continue
            raw_copyright = item.get("Copyright", "")
            copyright_str = raw_copyright if isinstance(raw_copyright, str) else str(raw_copyright)
            rec = {
                "id": str(item.get("Id", "")).strip(),
                "name": str(item.get("Name", "")).strip(),
                "license": str(item.get("License", "")).strip(),
                "license_id": str(item.get("LicenseId", "")).strip(),
                "copyright": copyright_str,
                "version": str(item.get("Version", "")).strip(),
                "qdoc_module": str(item.get("QDocModule", "")).strip(),
                "rel_path": rel_dir,
            }
            if not rec["id"] and not rec["name"]:
                continue
            records.append(rec)
    return records, file_count, adapted_count


def record_matches(rec: dict[str, Any], canonical: str, aliases: tuple[str, ...]) -> bool:
    haystack = " ".join([rec["id"].lower(), rec["name"].lower(), rec["rel_path"].lower()])
    tokens = set(re.split(r"[^a-z0-9_]+", haystack))
    for alias in aliases:
        al = alias.lower()
        if canonical == "md4":
            if "md4" in tokens or re.search(r"(^|/)md4(/|$)", rec["rel_path"].lower()):
                return True
            continue
        if canonical == "zlib":
            if rec["id"].lower() == "zlib" or re.search(r"(^|/)3rdparty/zlib(/|$)", rec["rel_path"].lower()):
                return True
            continue
        if al in tokens or al in haystack:
            return True
    return False


def format_copyright_lines(indent: str, copyright_str: str) -> list[str]:
    if not copyright_str:
        return []
    raw_lines = copyright_str.splitlines()
    out = [f"{indent}Copyright: {raw_lines[0]}"]
    cont_indent = " " * (len(indent) + len("Copyright: "))
    for extra in raw_lines[1:]:
        out.append(f"{cont_indent}{extra}")
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qt-src-dir", type=Path, required=True, help="Unpacked Qt 5.15.19 source root")
    parser.add_argument("--config-summary", type=Path, required=True, help="Qt configure config.summary")
    parser.add_argument("--out", type=Path, required=True, help="Output THIRD_PARTY_NOTICES.txt path")
    parser.add_argument("--qt-version", default="5.15.19", help="Qt version string")
    args = parser.parse_args()

    if not args.qt_src_dir.is_dir():
        print(f"ERROR: Qt source directory not found: {args.qt_src_dir}", file=sys.stderr)
        return 1
    if not args.config_summary.is_file():
        print(f"ERROR: config.summary not found: {args.config_summary}", file=sys.stderr)
        return 1

    summary_text = args.config_summary.read_text(encoding="utf-8", errors="replace")
    records, file_count, adapted_count = load_attributions(args.qt_src_dir)
    if not records:
        print(f"ERROR: Zero qt_attribution.json entries found under {args.qt_src_dir}", file=sys.stderr)
        return 1

    # Classify conditional components strictly from config.summary
    required_compiled: list[tuple[str, tuple[str, ...]]] = list(ALWAYS_COMPILED_BUNDLED)
    system_linked_labels: list[str] = []
    system_linked_canonicals: list[tuple[str, tuple[str, ...]]] = []

    for canonical, aliases, pat, sys_label in CONDITIONAL_SYSTEM_OR_BUNDLED:
        m = pat.search(summary_text)
        if m is None:
            # Conservative fail-closed default for xcb-xinput / md4c if omitted in minimal synthetic summary
            if canonical in ("bundled-xcb-xinput", "md4c"):
                required_compiled.append((canonical, aliases))
            continue
        if m.group(1).lower() == "yes":
            system_linked_labels.append(sys_label)
            system_linked_canonicals.append((canonical, aliases))
        else:
            required_compiled.append((canonical, aliases))

    if re.search(r"Built-in copy of the MIME database\s*\.+\s*yes\b", summary_text, re.I):
        required_compiled.append(("tika-mimetypes", ("tika-mimetypes",)))

    for pat, label in EXTERNAL_ONLY_SYSTEM_LIBS:
        if pat.search(summary_text):
            system_linked_labels.append(label)

    # Verify all required compiled/bundled components exist in qt_attribution.json (fail closed)
    matched_compiled: list[tuple[str, list[dict[str, Any]]]] = []
    missing: list[str] = []
    compiled_keys: set[tuple[str, str]] = set()
    for canonical, aliases in required_compiled:
        hits = [r for r in records if record_matches(r, canonical, aliases)]
        if not hits:
            missing.append(canonical)
        else:
            matched_compiled.append((canonical, hits))
            for h in hits:
                compiled_keys.add((h["rel_path"], h["id"] or h["name"]))

    if missing:
        print(
            "ERROR: Required compiled/bundled Qt attribution(s) missing from qt_attribution.json: "
            + ", ".join(missing),
            file=sys.stderr,
        )
        return 1

    # Partition remaining attribution records into:
    #   - source_only: system-linked upstream copies OR non-Linux/unbuilt platform trees
    #   - other_compiled: remaining Linux core/gui/network/svg compiled attributions (e.g. Unicode, CLDR, sRGB, codecs)
    sys_keys: set[tuple[str, str]] = set()
    for canonical, aliases in system_linked_canonicals:
        for r in records:
            if record_matches(r, canonical, aliases):
                sys_keys.add((r["rel_path"], r["id"] or r["name"]))

    other_compiled: list[dict[str, Any]] = []
    source_only: list[dict[str, Any]] = []
    for r in records:
        key = (r["rel_path"], r["id"] or r["name"])
        if key in compiled_keys:
            continue
        low_path = r["rel_path"].lower()
        if key in sys_keys or any(m in low_path for m in SOURCE_ONLY_PATH_MARKERS):
            source_only.append(r)
        else:
            other_compiled.append(r)

    lines: list[str] = [
        f"XGC Qt {args.qt_version} Toolchain - Verified Third-Party Notices",
        "=============================================================",
        "",
        f"Generated at package time from config.summary + {file_count} upstream",
        f"qt_attribution.json files ({adapted_count} SHA-256-audited upstream multiline",
        f"files, {len(records)} total attribution items; fail-closed verification).",
        "",
        "1. Upstream Qt 5.15.19 Runtime Libraries & Plugins (qtbase + qtsvg only)",
        "   - Upstream: The Qt Company Ltd. and contributors",
        "   - License: LGPL-3.0-only OR GPL-3.0-only",
        "   - Source Archive: https://download.qt.io/archive/qt/5.15/5.15.19/submodules/",
        "   - Obligations: https://www.qt.io/development/open-source-lgpl-obligations",
        "   - Excluded: Zero GPLv3-only runtime modules (QtCharts, QtDataVisualization,",
        "     QtNetworkAuth, QtVirtualKeyboard, QtWebGL, QtQuick3D) and zero QtWayland.",
        "",
        "2. Itemized GPL-3.0-only Host Build Tools (xgc-qt515-dev ONLY)",
        "   License: GPL-3.0-only WITH Qt-GPL-exception-1.0",
        "   Verbatim texts: COPYING.GPL3 and Qt-GPL-exception-1.0 (embedded in copyright)",
        "   Installed under /opt/xgc/toolchains/qt/5.15.19/bin/:",
    ]
    for tool in GPL_ONLY_HOST_TOOLS:
        lines.append(f"     - {tool}")

    lines.extend([
        "",
        "3. Compiled / Bundled Third-Party Components Inside Binaries",
        "   (Verified fail-closed against config.summary + upstream qt_attribution.json)",
    ])
    for canonical, hits in matched_compiled:
        lines.append(f"   [{canonical}]")
        for h in hits:
            lic = h["license_id"] or h["license"] or "See upstream source"
            lines.append(
                f"     - Name: {h['name'] or h['id']} (Id: {h['id'] or 'n/a'})"
                f" | Path: {h['rel_path']} | License: {lic}"
            )
            lines.extend(format_copyright_lines("       ", h["copyright"]))

    if other_compiled:
        lines.extend([
            "",
            "   Additional Compiled Linux Core/GUI/Network/SVG Attributions:",
        ])
        for h in other_compiled:
            lic = h["license_id"] or h["license"] or "See upstream source"
            lines.append(
                f"     - {h['name'] or h['id']} (Id: {h['id'] or 'n/a'}, Path: {h['rel_path']})"
                f" | License: {lic}"
            )
            lines.extend(format_copyright_lines("       ", h["copyright"]))

    lines.extend([
        "",
        "4. System-Linked External Libraries (NOT Bundled in Binaries)",
        "   (Determined directly from config.summary; linked dynamically against Ubuntu packages)",
    ])
    for lib in sorted(set(system_linked_labels)):
        lines.append(f"   - {lib}")

    if source_only:
        lines.extend([
            "",
            "5. Uncompiled Source-Only 3rd-Party Trees (Present ONLY in Upstream CCS Tarballs)",
            "   (Not compiled into xgc-qt515 binaries; retained unmodified inside CCS .tar.xz archives)",
        ])
        for h in source_only:
            lic = h["license_id"] or h["license"] or "See upstream source"
            lines.append(
                f"   - {h['name'] or h['id']} (Id: {h['id'] or 'n/a'}, Path: {h['rel_path']})"
                f" | License: {lic}"
            )

    lines.extend([
        "",
        "6. Complete Corresponding Source (CCS)",
        "   See CCS_MANIFEST.txt alongside this file and /usr/share/xgc-qt515/corresponding-source/",
        "   inside the matching xgc-qt515-dev package on https://apt.xgroundcontrol.com.",
        "",
    ])

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(lines), encoding="utf-8")
    print(
        f"[collect-notices] files={file_count} adapted_multiline={adapted_count} records={len(records)} "
        f"compiled_required={len(matched_compiled)} other_compiled={len(other_compiled)} "
        f"system_linked={len(set(system_linked_labels))} source_only={len(source_only)} -> {args.out}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
