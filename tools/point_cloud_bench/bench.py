#!/usr/bin/env python3
"""Tree geometry acceptance: synthetic points only, meters, after a 5 mm voxel pass."""
from pathlib import Path
import argparse, subprocess, json, hashlib, statistics
import numpy as np
from scipy.spatial import cKDTree

CLASSES = ("canopy", "sparse", "branch", "isolated", "pack", "streak")
CAL = [(94, .020, 0.), (95, .020, 0.)]
CHECK = [(876, .017, .41), (877, .017, .41), (3107, .023, -.68), (3108, .023, -.68)]

NEGATIVE = [(8111, .020, .3, False), (8112, .020, .3, False)]

def scene(seed, pitch, angle, branch=True):
    rng = np.random.default_rng(seed)
    parts = []
    def add(label, xyz, jitter=.00065):
        a = np.array(xyz, dtype=float)
        parts.append((a + rng.normal(0, jitter, a.shape), np.full(len(a), label)))
    # An undulating 40 x 40 cm canopy patch, sparsely seen on the left.
    add("canopy", [(x*.010, y*.010, .007*np.sin(.35*x)*np.cos(.2*y))
                    for x in range(-20,21) for y in range(-20,21)])
    add("sparse", [(-.2-x*.025, y*.025, .009*np.sin(.3*x+.2*y))
                   for x in range(1,11) for y in range(-8,9)])
    # Branch joins the right edge, with curvature in two axes.
    if branch:
        add("branch", [(.20+t, .06*np.sin(6*t), .035*np.sin(9*t))
                   for t in pitch*np.arange(1,25)], .00085)
    # Far detached streak with branch-like pitch, but no genuine anchor.
    add("streak", [(.20+t, -.12, .28) for t in pitch*np.arange(1,19)], .0007)
    # 5-point packs: tight members do not imply reliable support.
    add("pack", [(x+u,y+v,.22) for x,y in [(-.32,.08),(-.10,-.07),(.08,.13)]
                 for u,v in [(0,0),(.009,0),(-.009,0),(0,.009),(0,-.009)]])
    add("isolated", [(x,y,-.19) for x in [-.33,-.11,.11,.33] for y in [-.12,.12]])
    xyz = np.vstack([p for p,_ in parts])
    labels = np.concatenate([l for _,l in parts])
    c,s = np.cos(angle), np.sin(angle)
    xyz = (xyz @ [[c,0,s],[0,1,0],[-s,0,c]] + [.013,1.15,-1.35]).astype(np.float32)
    _, first = np.unique(np.floor(xyz*np.float32(200)), axis=0, return_index=True)
    idx = rng.permutation(first)
    return xyz[idx], labels[idx]

def reference(xyz):
    # Independent proxy for the original k=12, multiplier=1.5 global SOR.
    # Floating point accumulation and kNN tie order can differ from Swift.
    distances, _ = cKDTree(xyz).query(xyz, k=13)
    mean = distances[:,1:].astype(np.float32).mean(axis=1, dtype=np.float32)
    mu = mean.mean(dtype=np.float64).astype(np.float32)
    sd = np.sqrt(np.mean((mean - mu).astype(np.float64)**2)).astype(np.float32)
    return mean <= mu + np.float32(1.5)*sd

def metrics(mask, labels):
    return {label: [int(np.count_nonzero(mask & (labels==label))), int(np.count_nonzero(labels==label))]
            for label in CLASSES}

def run_swift(binary, xyz, repeats=1, tail=0, level=2):
    buf = np.asarray(xyz, dtype="<f4",order="C").tobytes()
    proc = subprocess.run([str(Path(binary).resolve()),str(repeats),str(tail),str(level)],input=buf,
                          capture_output=True,timeout=180,check=True)
    try:
        out = json.loads(proc.stdout)
    except ValueError as exc:
        raise ValueError(proc.stderr.decode(errors="replace")[:800]) from exc
    idx = np.asarray(out["kept"], dtype=int)
    if len(idx) != len(set(idx)) or np.any(idx<0) or np.any(idx>=len(xyz)):
        raise ValueError("invalid retained identities")
    mask = np.zeros(len(xyz), dtype=bool)
    mask[idx]=True
    return mask, {k:v for k,v in out.items() if k!="kept"}

def ratio(row, key):
    kept, n = row[key]
    return kept/n

def quality_gate(base, candidate):
    bad = []
    for key in ("canopy", "sparse"):
        if ratio(candidate,key) < ratio(base,key)-.005:
            bad.append(key+" regression")
    if candidate["branch"][1] and ratio(candidate,"branch") < max(.75, ratio(base,"branch")):
        bad.append("branch retention")
    for key in ("isolated","streak","pack"):
        if candidate[key][0] > base[key][0]:
            bad.append(key+" false recovery")
    return bad

def ghost(seed=11913):
    # A depth streak touching canopy: potentially indistinguishable from a twig.
    xyz, _ = scene(seed,.020,0.,False)
    tail = np.array([[.213+.02*i,1.15,-1.35] for i in range(1,19)],dtype=np.float32)
    return np.vstack([xyz,tail]), len(tail)

def sampling(binary):
    return json.loads(subprocess.check_output([str(Path(binary).resolve()), "sample"],timeout=90))

def fixture_fingerprint(xyz,labels):
    return hashlib.sha256(xyz.astype("<f4").tobytes()+",".join(labels).encode()).hexdigest()

def stress(n=120000):
    # Multiple translated tiles, no duplicate coordinates, fixed 120k analysis budget.
    base,_ = scene(*CAL[0])
    return np.vstack([base + np.array([2*(i%8),2*(i//8),0],dtype=np.float32)
                      for i in range((n+len(base)-1)//len(base))])[:n]

def compare(base, candidate, include_perf=False):
    bad = []
    result = {"scenes":[],"sampling":{},"attached_ghost":{}, "failures":bad}
    for tag,binary in (("baseline",base), ("candidate",candidate)):
        checks = sampling(binary)
        result["sampling"][tag] = checks
        if tag == "candidate":
            for size, row in checks.items():
                if row["count"] != row["budget"] or not row["stable"] or row["prefix_error"]>1:
                    bad.append("sampling "+size)
                if "even" in row and not .4 <= row["even"]/row["budget"] <= .6:
                    bad.append("sampling parity "+size)
    for config in CAL + CHECK + NEGATIVE:
        xyz, labels = scene(*config)
        m0,_ = run_swift(base,xyz)
        m1,_ = run_swift(candidate,xyz)
        row0,row1 = metrics(m0,labels),metrics(m1,labels)
        mismatch = int(np.count_nonzero(m0!=reference(xyz)))
        perm = np.random.default_rng(config[0]+1).permutation(len(xyz))
        shuffled,_ = run_swift(candidate,xyz[perm])
        if np.any(m1[perm]!=shuffled):
            bad.append(str(config[0])+" order dependence")
        bad.extend(str(config[0])+" "+reason for reason in quality_gate(row0,row1))
        result["scenes"].append({"seed":config[0],"input_sha256":fixture_fingerprint(xyz,labels),
                                "baseline":row0,"candidate":row1,"proxy_mismatches":mismatch})
    for i in (0,2,4):
        counts = [row["candidate"]["branch"][0] for row in result["scenes"][i:i+2]]
        if abs(counts[0]-counts[1])>2:
            bad.append("paired branch instability "+str(i))
    xyz,n = ghost()
    for level in (0,1,2):
        pair = [int(run_swift(b,xyz,1,n,level)[0][-n:].sum()) for b in (base,candidate)]
        result["attached_ghost"][str(level)] = pair
        if level < 2 and pair[1] > pair[0]:
            bad.append("attached ghost at confidence "+str(level))
    # Same geometry, lower confidence on a real branch: report the cost of prudence.
    positive,lbl = scene(*CAL[0])
    true_tail = np.vstack((positive[lbl!="branch"],positive[lbl=="branch"]))
    m = int(np.count_nonzero(lbl=="branch"))
    result["medium_true_branch"] = [int(run_swift(b,true_tail,1,m,1)[0][-m:].sum())
                                    for b in (base,candidate)]
    # A dense floating cluster can fool even original SOR. Distinguish from small packs.
    dense = np.array([[.85+.009*i,1+.009*j,-1.] for i in range(4) for j in range(4)],dtype=np.float32)
    cloud = np.vstack([positive,dense])
    false_counts = [int(run_swift(b,cloud)[0][-len(dense):].sum()) for b in (base,candidate)]
    result["floating_dense_16"] = false_counts
    if false_counts[1] > false_counts[0]:
        bad.append("floating cluster inflation")
    # High-confidence geometric twins cannot be disambiguated from position alone.
    result["field_review_required"] = True
    if include_perf:
        xyz = stress()
        perf = {}
        for tag,binary in (("baseline",base),("candidate",candidate)):
            _, meta = run_swift(binary,xyz,repeats=5)
            meta["median_ms"] = statistics.median(meta["ms"])
            perf[tag] = meta
        result["stress_120k"] = perf
        result["boundary_probe"] = {}
        for budget in (120000,240000):
            pair = {}
            for tag,binary in (("baseline",base),("candidate",candidate)):
                timing = json.loads(subprocess.check_output(
                    [str(Path(binary).resolve()),"edge",str(budget)],timeout=180))
                timing["median_ms"] = statistics.median(timing["ms"])
                pair[tag] = timing
            result["boundary_probe"][str(budget)] = pair
        if perf["candidate"]["median_ms"] > 1.30*perf["baseline"]["median_ms"]:
            bad.append("time regression >30%")
        if perf["candidate"]["peak_process_bytes"] > perf["baseline"]["peak_process_bytes"]+16*1024**2:
            bad.append("process high-water regression >16 MiB")
    return result

if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline",type=Path)
    parser.add_argument("--candidate",type=Path)
    parser.add_argument("--stress",action="store_true")
    args=parser.parse_args()
    if not args.baseline and not args.candidate and not args.stress:
        for config in CAL+CHECK+NEGATIVE:
            xyz,labels = scene(*config)
            print(json.dumps({"proxy_seed":config[0],"metrics":metrics(reference(xyz),labels)}))
    else:
        if not args.baseline or not args.candidate:
            parser.error("Native comparison needs --baseline and --candidate")
        result=compare(args.baseline,args.candidate,args.stress)
        print(json.dumps(result,indent=2,sort_keys=True))
        raise SystemExit(bool(result["failures"]))
