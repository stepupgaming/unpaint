"""Draws every PNG in a folder through Unpaint and names the bad ones: `judge.py unpaint.exe PICTURES OUT_DIR [--against] [--also=TOOL=DIR] [names]`. `--against` also scores VTracer, and each `--also` the SVGs another tool wrote to a folder."""
import json
import pathlib
import re
import subprocess
import sys
import time
from concurrent.futures import ProcessPoolExecutor

import cv2
import numpy as np
import resvg_py

cv2.setNumThreads(1)


def lab(a):
    return cv2.cvtColor(a.astype(np.float32) / 255, cv2.COLOR_BGR2LAB)


def draw(svg, w, h):
    big = cv2.imdecode(np.frombuffer(bytes(resvg_py.svg_to_bytes(svg_string=svg, width=w * 3)), np.uint8), 1)
    return cv2.resize(big, (w, h), interpolation=cv2.INTER_AREA)


def subject(real):
    far = np.linalg.norm(real - real[4, 4], axis=2) > 5
    far = cv2.morphologyEx(far.astype(np.uint8), cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    rings, _ = cv2.findContours(far, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
    mask = np.zeros(far.shape, np.uint8)
    cv2.drawContours(mask, rings, -1, 1, -1)
    return mask


def score(picture, real, mask):
    far = np.linalg.norm(lab(picture) - real, axis=2)
    wrong = ((far > 10) & (mask > 0)).astype(np.uint8)
    spots = cv2.connectedComponentsWithStats(cv2.erode(wrong, np.ones((3, 3), np.uint8)))[2][1:, 4]
    dark = (real[..., 0] - lab(picture)[..., 0] > 18) & (mask > 0) & (cv2.erode(real[..., 0], np.ones((3, 3), np.uint8)) > lab(picture)[..., 0] + 12)
    slip = cv2.morphologyEx(((subject(lab(picture)) != mask) & (far > 10)).astype(np.uint8), cv2.MORPH_OPEN, np.ones((5, 5), np.uint8))
    return {"off": wrong.sum() / mask.sum() * 100, "mean": float(far[mask > 0].mean()), "spot": int(spots.max(initial=0)), "outline": int(slip.sum()), "nicks": cv2.connectedComponents(dark.astype(np.uint8))[0] - 1}


def lids(src, text):
    """An eyelid must cover its eye point and stay far smaller than the head."""
    notes = src.with_suffix(".txt")
    eyes = [p for l in notes.read_text(encoding="utf8").splitlines() if l.startswith("eye ") for p in l.split()[1:] if p != "wide"] if notes.exists() else []
    rings = [np.array([[float(v) for v in d.rstrip("!").split(",")] for d in l.split(":")[1].split()], np.float32) for l in text.splitlines() if re.match(r"one lid\d+ ", l)]
    if len(rings) != len(eyes):
        return f"{len(rings)} lids for {len(eyes)} eyes"
    for r in rings:
        if cv2.contourArea(r) / 4 > 0.03:
            return "a lid is too large"
    return ""


def one(job):
    exe, folder, out, name, against, also = job
    src = pathlib.Path(folder) / f"{name}.png"
    img = cv2.imread(str(src))
    h, w = img.shape[:2]
    real = lab(img)
    mask = subject(real)
    began = time.perf_counter()
    run = subprocess.run([exe, str(src), f"{out}/{name}.txt", f"{out}/{name}.svg"], capture_output=True, text=True)
    row = {"name": name, "ms": int((time.perf_counter() - began) * 1000)}
    if run.returncode:
        return row | {"fault": (run.stdout + run.stderr)[:200]}
    text = pathlib.Path(f"{out}/{name}.txt").read_text(encoding="utf8")
    row |= {"shapes": text.count("\none "), "dots": text.count(","), "lid": lids(src, text)}
    row["unpaint"] = score(draw(pathlib.Path(f"{out}/{name}.svg").read_text(encoding="utf8"), w, h), real, mask)
    if against:
        import vtracer
        tries = [vtracer.Config(filter_speckle=2, color_precision=8, layer_difference=8), vtracer.Config(clustering="watershed", filter_speckle=2, watershed_detail=192)]
        for k, config in enumerate(tries):
            began = time.perf_counter()
            vtracer.convert_file(str(src), f"{out}/{name}-vt{k}.svg", config)
            took = int((time.perf_counter() - began) * 1000)
            svg = pathlib.Path(f"{out}/{name}-vt{k}.svg").read_text(encoding="utf8")
            if "viewBox" not in svg:
                svg = svg.replace("<svg ", f'<svg viewBox="0 0 {w} {h}" ', 1)
            got = score(draw(svg, w, h), real, mask) | {"ms": took, "shapes": svg.count("<path"), "way": k}
            if "vtracer" not in row or got["off"] < row["vtracer"]["off"]:
                row["vtracer"] = got
    for tool, where in also:
        ready = pathlib.Path(where) / f"{name}.svg"
        if ready.exists():
            svg = ready.read_text(encoding="utf8")
            got = score(draw(svg, w, h), real, mask) | {"shapes": svg.count("<path")}
            if tool not in row or got["off"] < row[tool]["off"]:
                row[tool] = got
    return row


if __name__ == "__main__":
    exe, folder, out = sys.argv[1:4]
    exe = str(pathlib.Path(exe).resolve())
    names = [a for a in sys.argv[4:] if not a.startswith("--")] or [p.stem for p in sorted(pathlib.Path(folder).glob("*.png"))]
    also = [tuple(a[7:].split("=", 1)) for a in sys.argv if a.startswith("--also=")]
    others = ["vtracer", *dict(also)]
    pathlib.Path(out).mkdir(parents=True, exist_ok=True)
    began = time.time()
    with ProcessPoolExecutor(10) as pool:
        rows = list(pool.map(one, [(exe, folder, out, n, "--against" in sys.argv, also) for n in names], chunksize=4))
    pathlib.Path(f"{out}/judge.json").write_text(json.dumps(rows))
    print(f"{len(rows)} paintings in {time.time() - began:.0f} s")
    for r in rows:
        if "fault" in r:
            print("FAILED", r["name"], r["fault"])
    good = [r for r in rows if "unpaint" in r]
    for who in ["unpaint", *others]:
        s = [r[who] for r in good if who in r]
        if s:
            q = lambda k: np.array([v[k] for v in s])
            print(f"{who:9} {len(s)}: off median {np.median(q('off')):.2f}% mean {q('off').mean():.2f}% worst tenth {np.percentile(q('off'), 90):.2f}%, colour distance {q('mean').mean():.2f}, largest spot median {np.median(q('spot')):.0f} px, outline slips on {(q('outline') > 60).sum()}, dark nicks {q('nicks').mean():.1f} each")
    for who in others:
        s = [r for r in good if who in r]
        if s:
            print(f"closer than {who} on {sum(r['unpaint']['off'] < r[who]['off'] for r in s)} of {len(s)}")
    print("shapes median", np.median([r["shapes"] for r in good]), "dots median", np.median([r["dots"] for r in good]))
    flagged = [r for r in good if r["lid"] or r["unpaint"]["outline"] > 60 or r["unpaint"]["spot"] > 150 or r["unpaint"]["off"] > 8]
    print(len(flagged), "flagged")
    for r in sorted(flagged, key=lambda r: -r["unpaint"]["off"])[:40]:
        u = r["unpaint"]
        print(f"  {r['name']:20} off {u['off']:.1f}% spot {u['spot']} outline {u['outline']} {r['lid']}")
