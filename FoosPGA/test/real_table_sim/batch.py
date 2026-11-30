"""batch.py <build> <label> <settings-json-or-name> [scen...]  -- runs scenarios 2 at a time"""
import json, sys, os
from concurrent.futures import ProcessPoolExecutor
sys.path.insert(0, '.')
import run, gen

def one(args):
    build, label, s, sc = args
    return sc, run.run(build, label, sc, settings=s)

if __name__ == '__main__':
    build, label, sj = sys.argv[1], sys.argv[2], sys.argv[3]
    s = json.loads(sj)
    base = run.base_settings()
    if 'masks' in s and isinstance(s['masks'], (int, float)):
        s['masks'] = gen.mask_strips(s['masks']) if s['masks'] >= 0 else []
    if 'slanted' in s:
        s['masks'] = gen.mask_slanted(s.pop('slanted'), s.pop('pad_black', None))
    base.update(s)
    scens = sys.argv[4:] or list(run.SCEN)
    # make sure the sequences exist (sequentially: generation is quick)
    for sc in scens:
        d = os.path.join(run.RT, 'scen2', sc)
        if not os.path.exists(os.path.join(d, 'frames.bin')):
            gen.build(sc, run.SCEN[sc])
    res = {}
    with ProcessPoolExecutor(2) as ex:
        for sc, m in ex.map(one, [(build, label, base, sc) for sc in scens]):
            res[sc] = m
            print(f'{sc:13s} {run.fmt_pred(m) if sc in run.TRACKER_SCENS else run.fmt(m)}', flush=True)
    os.makedirs('results', exist_ok=True)
    json.dump(res, open(f'results/{os.path.basename(build)}__{label}.json', 'w'), indent=1)
