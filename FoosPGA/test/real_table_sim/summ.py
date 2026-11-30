import json, sys, numpy as np
for f in sys.argv[1:]:
    r = json.load(open(f))
    tr = np.mean([m['track%'] for m in r.values()])
    sh = [m for m in r.values() if m.get('n_appr')]
    sv = sum(m['save%'] * m['n_appr'] for m in sh) / max(1, sum(m['n_appr'] for m in sh))
    pg = np.mean([m['p_good%'] for m in sh]) if sh else 0
    pb = np.mean([m['p_bad%'] for m in sh]) if sh else 0
    pf = np.mean([m['p_false%'] for m in r.values()])
    fl = np.mean([m['false_lock'] for m in r.values()])
    print(f"{f.split('__')[-1][:-5]:12s} n={len(r):2d} track {tr:5.1f}%  save-able {sv:5.1f}% ({sum(m['n_appr'] for m in sh)} shots)  predGood {pg:5.1f}%  predBad {pb:4.1f}%  falsePred {pf:4.1f}%  falseLock {fl:5.1f}")
