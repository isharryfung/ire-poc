#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: bash %s [--all] INPUT.csv UAT_DIRECTORY\n' "$0"
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    usage
    exit 0
fi
mode=sample
if [[ ${1:-} == --all ]]; then
    mode=all
    shift
fi
if [[ $# -ne 2 ]]; then
    usage >&2
    exit 2
fi

umask 077
repo_root=$(git -C "$(dirname -- "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)
python - "$1" "$2" "$repo_root" "$mode" <<'PY'
import csv
import sys
from io import StringIO
from itertools import islice
from pathlib import Path
from tempfile import mkdtemp


def main():
    source, uat_dir, repo = (Path(arg).resolve() for arg in sys.argv[1:4])
    full_export = sys.argv[4] == "all"
    if source.is_relative_to(repo) or uat_dir.is_relative_to(repo):
        raise ValueError("Keep both the input and UAT directory outside the IRE repository.")

    mapping = {"first_name": "First Name", "gender": "Gender", "phone": "Contact Number"}
    required = {"Student ID", *mapping.values()}
    address_parts = [f"Mailing Address {number}" for number in range(1, 5)]
    ire_fields = ["source_system", "source_pk", "student_id", *mapping]
    records = []
    keys = set()
    # Preserve UTF-8 exports as-is; the legacy ADMS export uses Windows-1252.
    content = source.read_bytes()
    try:
        text = content.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = content.decode("cp1252")

    rows = csv.DictReader(StringIO(text, newline=""), strict=True)
    headers = rows.fieldnames or []
    missing = required.difference(headers)
    if missing:
        raise ValueError(f"Missing required columns: {', '.join(sorted(missing))}.")
    if len(headers) != len(set(headers)):
        raise ValueError("CSV contains duplicate column headers.")
    # Keep extra ADMS fields in the source payload, separate from IRE identity fields.
    source_fields = [field for field in headers if field not in required and field not in address_parts]
    collisions = set(source_fields) & {*ire_fields, "Mailing Address"}
    if collisions:
        raise ValueError(f"CSV contains reserved output columns: {', '.join(sorted(collisions))}.")
    for row in rows if full_export else islice(rows, 100):
        if None in row or any(value is None for value in row.values()):
            raise ValueError(f"CSV line {rows.line_num} does not match the header width.")
        key = row["Student ID"].strip()
        if not key or key in keys:
            raise ValueError(f"CSV line {rows.line_num} has a missing or repeated Student ID.")
        keys.add(key)
        address = ", ".join(part for field in address_parts if (part := row.get(field, "").strip()))
        records.append([
            "ALUMNI", key, key, *(row[field].strip() for field in mapping.values()),
            *(row[field] for field in source_fields), address,
        ])
    if not records:
        raise ValueError("CSV contains no data rows.")

    uat_dir.mkdir(parents=True, exist_ok=True)
    run_dir = Path(mkdtemp(prefix="run.", dir=uat_dir))
    output = run_dir / ("alumni-all.csv" if full_export else "alumni-100.csv")
    with output.open("x", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow([*ire_fields, *source_fields, "Mailing Address"])
        writer.writerows(records)
    print(f"IRE input file ({len(records)} records): {output}")
    print(f"Pass this directory to IRE's --root: {run_dir / 'storage'}")


try:
    main()
except UnicodeDecodeError:
    sys.exit("Unable to prepare UAT CSV: expected UTF-8 or Windows-1252 input.")
except (csv.Error, OSError, ValueError) as exc:
    sys.exit(f"Unable to prepare UAT CSV: {exc}")
PY
