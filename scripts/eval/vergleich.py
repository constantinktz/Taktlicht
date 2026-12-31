#!/usr/bin/env python3
"""Vergleicht die Engine mit der Referenz: vergleich.py <taktlicht> <ordner mit wav und ref.json>"""
import json, subprocess, sys, pathlib
from concurrent.futures import ThreadPoolExecutor

TOL = 0.07

def near(a, ref):
    """Anteil von a, der näher als TOL an ref liegt"""
    if not a: return 0.0
    j = 0; ok = 0
    for x in a:
        while j + 1 < len(ref) and abs(ref[j + 1] - x) <= abs(ref[j] - x): j += 1
        ok += abs(ref[j] - x) <= TOL
    return ok / len(a)

def f1(found, ref, start):
    a = [x for x in found if x > start]; b = [x for x in ref if x > start]
    if not a or not b: return 0.0
    p, r = near(a, b), near(b, a)
    return 2 * p * r / (p + r) if p + r else 0.0

def variants(ref):
    mid = [(x + y) / 2 for x, y in zip(ref, ref[1:])]
    return {"gleich": ref, "doppelt": sorted(ref + mid), "halb": ref[::2], "halb+1": ref[1::2], "offbeat": mid}

def run(f):
    """Eine Zeile der Tabelle, None wenn die Referenz zu wenig Schläge hat (z. B. Stille)"""
    ref = json.loads(f.with_suffix(".ref.json").read_text())
    if len(ref["beats"]) < 2: return None
    p = subprocess.run([sys.argv[1], str(f), "--json"], capture_output=True, text=True)
    if p.returncode: sys.exit(f"{f.name}: {p.stderr.strip() or f'taktlicht endet mit {p.returncode}'}")
    e = json.loads(p.stdout)
    b = ref["beats"]; gaps = sorted(y - x for x, y in zip(b, b[1:]))
    best = max(((f1(e["beats"], v, 8), k) for k, v in variants(b).items()))
    return (f.stem, 60 / gaps[len(gaps) // 2], e["bpm"], f1(e["beats"], b, 8), best, f1(e["einsen"], ref["einsen"], 12),
            e["sicher_ab"], len(e["spruenge"]), len(e["kick"]) / len(b), len(e["snare"]) / len(b), e["sicherheit"], e["dauer"])

if len(sys.argv) != 3: sys.exit(__doc__)
files = sorted(p for p in pathlib.Path(sys.argv[2]).glob("*.wav") if p.with_suffix(".ref.json").exists())
if not files: sys.exit(f"In {sys.argv[2]} liegt keine wav mit ref.json. Erst referenz.py laufen lassen.")
print(f"{'Stück':22} {'Ref':>6} {'BPM':>6} {'Takt':>5} {'beste Lesart':>14} {'Eins':>5} {'sicher':>7} {'Spr.':>4} {'Kick/S':>6} {'Snr/S':>6} {'Conf':>5}")
with ThreadPoolExecutor(6) as pool:
    for f, r in zip(files, pool.map(run, files)):
        if r is None: print(f"{f.stem[:22]:22} zu wenig Schläge in der Referenz, übersprungen"); continue
        print(f"{r[0][:22]:22} {r[1]:6.1f} {r[2]:6.1f} {r[3]:5.2f} {r[4][0]:5.2f} {r[4][1]:>8} {r[5]:5.2f} {r[6]:6.1f}s {r[7]:4d} {r[8]:6.2f} {r[9]:6.2f} {r[10]:5.2f}")
