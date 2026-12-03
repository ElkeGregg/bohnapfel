"""Export a .knxproj to JSON and a compact Markdown overview using xknxproject.

Usage:
    pip install xknxproject
    python export_knxproj.py [project.knxproj] [--password PW] [--language de-DE]

Writes <project>.json (full parse result) and <project>.md (compact overview)
next to the project file.
"""

import argparse
import json
from pathlib import Path

from xknxproject import XKNXProj

HERE = Path(__file__).parent


def room_map(spaces, path=()):
    """Map device address -> 'Building / Floor / Room' from the location tree."""
    result = {}
    for name, space in spaces.items():
        current = path + (name,)
        for dev in space.get("devices", []):
            result[dev] = " / ".join(current)
        result.update(room_map(space.get("spaces", {}), current))
    return result


def cell(text):
    return str(text or "").replace("|", "\\|").replace("\n", " ")


def dpt_str(dpt):
    if not dpt:
        return ""
    return f"{dpt['main']}.{dpt['sub']:03d}" if dpt.get("sub") is not None else str(dpt["main"])


def build_markdown(p):
    info = p["info"]
    rooms = room_map(p["locations"])
    devices = p["devices"]
    cos = p["communication_objects"]

    lines = [
        f"# KNX-Projekt {info['name']}",
        "",
        f"ETS {info['tool_version']}, Schema {info['schema_version']}, "
        f"GA-Stil {info['group_address_style']}, Stand {info['last_modified']}",
        "",
        "## Geräte",
        "",
        "| Adresse | Name | Hersteller | Bestellnr. | Raum | Beschreibung |",
        "|---|---|---|---|---|---|",
    ]
    for addr, d in devices.items():
        lines.append(
            f"| {addr} | {cell(d['name'])} | {cell(d['manufacturer_name'])} | "
            f"{cell(d['order_number'])} | {cell(rooms.get(addr))} | {cell(d['description'])} |"
        )

    lines += [
        "",
        "## Gruppenadressen",
        "",
        "| GA | Name | DPT | Kommentar | Verknüpfte Objekte (Gerät: Objekt) |",
        "|---|---|---|---|---|",
    ]
    for ga, g in p["group_addresses"].items():
        links = []
        for co_id in g["communication_object_ids"]:
            co = cos.get(co_id)
            if not co:
                continue
            dev = devices.get(co["device_address"], {})
            links.append(f"{co['device_address']} {dev.get('name', '')}: {co['name']}")
        lines.append(
            f"| {ga} | {cell(g['name'])} | {dpt_str(g['dpt'])} | "
            f"{cell(g['comment'] or g['description'])} | {cell('; '.join(links))} |"
        )
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("project", nargs="?", default=str(HERE / "Bohnapfelweg.knxproj"))
    parser.add_argument("--password", default=None)
    parser.add_argument("--language", default="de-DE")
    args = parser.parse_args()

    project = Path(args.project)
    parsed = XKNXProj(project, password=args.password, language=args.language).parse()

    json_path = project.with_suffix(".json")
    md_path = project.with_suffix(".md")
    json_path.write_text(json.dumps(parsed, indent=2, ensure_ascii=False), encoding="utf-8")
    md_path.write_text(build_markdown(parsed), encoding="utf-8")
    print(f"Wrote {json_path} and {md_path}")


if __name__ == "__main__":
    main()
