#!/usr/bin/env python3
"""
02-varonis-reconciliation.py
Cross-reference an SMB share inventory (from 01-inventory-shares.ps1) against a
Varonis stale-data export to decide which shares actually need to be migrated.

Logic:
  For every share in the inventory, look up its local path in the Varonis report.
    - If Varonis says the folder is stale   -> DO NOT MIGRATE
    - If Varonis says the folder is active  -> MIGRATE
    - If the path is NOT in the Varonis report at all
      -> MIGRATE (cannot prove staleness; safer to move it)

Path matching is case-insensitive and tolerant of trailing backslashes, since
Windows paths come out of Varonis and Get-SmbShare with inconsistent casing.

Usage:
    python 02-varonis-reconciliation.py \
        --inventory share-inventory.csv \
        --varonis   varonis-export.xlsx \
        --sheet     "Export" \
        --header-row 13 \
        --out       migration-candidates.csv

Varonis export layout (defaults match a typical IDU / DatAdvantage "stale data
by folder" report; override with CLI flags if your export differs):
    column 'path'          (index 2 by default)
    column 'stale'         (index 5 by default, values 'Yes' / 'No')
    column 'total_size_mb' (index 17 by default)

Author : Viktor Frigola Jacobik
License: MIT
"""

from __future__ import annotations
import argparse
import csv
import sys
from dataclasses import dataclass, asdict
from pathlib import Path

try:
    from openpyxl import load_workbook
except ImportError:
    sys.stderr.write("openpyxl is required: pip install openpyxl\n")
    sys.exit(1)


@dataclass
class VaronisRow:
    path: str
    stale: str
    size_mb: float


def normalize(p: str) -> str:
    return (p or "").strip().rstrip("\\").rstrip("/").lower()


def load_varonis(xlsx_path: Path, sheet: str, header_row: int,
                 path_idx: int, stale_idx: int, size_idx: int) -> dict[str, VaronisRow]:
    wb = load_workbook(filename=str(xlsx_path), read_only=True, data_only=True)
    ws = wb[sheet]
    out: dict[str, VaronisRow] = {}
    for i, row in enumerate(ws.iter_rows(values_only=True), start=1):
        if i < header_row:
            continue
        try:
            p  = row[path_idx]
            st = row[stale_idx]
            sz = row[size_idx]
        except IndexError:
            continue
        if not p:
            continue
        norm = normalize(str(p))
        try:
            size_mb = float(sz) if sz is not None else 0.0
        except (TypeError, ValueError):
            size_mb = 0.0
        out[norm] = VaronisRow(path=str(p), stale=str(st or ""), size_mb=size_mb)
    return out


def load_inventory(csv_path: Path) -> list[dict]:
    with csv_path.open(encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def decide(share_localpath: str, varonis: dict[str, VaronisRow]) -> tuple[str, VaronisRow | None]:
    key = normalize(share_localpath)
    match = varonis.get(key)
    if match is None:
        return "MIGRATE (not in Varonis)", None
    if str(match.stale).strip().lower() == "yes":
        return "SKIP (stale per Varonis)", match
    return "MIGRATE (active per Varonis)", match


def main() -> int:
    ap = argparse.ArgumentParser(description="Reconcile SMB share inventory against a Varonis stale-data export")
    ap.add_argument("--inventory", required=True, type=Path, help="CSV from 01-inventory-shares.ps1")
    ap.add_argument("--varonis",   required=True, type=Path, help="Varonis xlsx export")
    ap.add_argument("--sheet",     default="Export", help="Worksheet name in Varonis export (default: Export)")
    ap.add_argument("--header-row", type=int, default=13, help="1-based first data row (default: 13)")
    ap.add_argument("--path-idx",   type=int, default=2,  help="Column index for path (default: 2)")
    ap.add_argument("--stale-idx",  type=int, default=5,  help="Column index for stale flag (default: 5)")
    ap.add_argument("--size-idx",   type=int, default=17, help="Column index for size MB (default: 17)")
    ap.add_argument("--out", required=True, type=Path, help="Output CSV with decisions")
    args = ap.parse_args()

    print(f"Loading Varonis : {args.varonis}")
    varonis = load_varonis(args.varonis, args.sheet, args.header_row,
                           args.path_idx, args.stale_idx, args.size_idx)
    print(f"  {len(varonis)} Varonis rows loaded")

    print(f"Loading inventory: {args.inventory}")
    inventory = load_inventory(args.inventory)
    print(f"  {len(inventory)} shares loaded")

    migrate, skip, unknown = 0, 0, 0
    rows_out = []

    for share in inventory:
        local = share.get("LocalPath") or share.get("localpath") or ""
        decision, match = decide(local, varonis)

        if decision.startswith("MIGRATE"):
            migrate += 1
        else:
            skip += 1
        if match is None:
            unknown += 1

        rows_out.append({
            "Name":            share.get("Name", ""),
            "UNCPath":         share.get("UNCPath", ""),
            "LocalPath":       local,
            "Decision":        decision,
            "VaronisStale":    match.stale    if match else "",
            "VaronisSizeMB":   f"{match.size_mb:.1f}" if match else "",
            "InventorySizeMB": share.get("SizeMB", ""),
        })

    with args.out.open("w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows_out[0].keys()))
        writer.writeheader()
        writer.writerows(rows_out)

    print()
    print("=" * 60)
    print(f"  MIGRATE : {migrate}")
    print(f"  SKIP    : {skip}")
    print(f"  Unknown (not in Varonis report): {unknown}")
    print("=" * 60)
    print(f"Wrote {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
