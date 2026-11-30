"""
run.py -- generate scenarios, run the RTL (Verilator), score the results.

  python3 run.py <build dir> <settings name> [scenario ...]
"""
import json, os, subprocess, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen

RT = os.path.dirname(os.path.abspath(__file__))
FULL_AREA = np.pi * gen.BALL_R ** 2          # ~163 px

# ----------------------------------------------------------------------------- scenarios
def kicks_many(n_run, seed=3, white_only=False):
    """Players on several rods kicking now and then (feet out past the masks)."""
    rng = np.random.default_rng(seed)
    ks = []
    for start in range(10, n_run - 20, 9):
        rod = int(rng.integers(0, 8))
        ks.append({'rod': rod, 'y': float(rng.uniform(90, 300)), 'side': int(rng.choice([-1, 1])),
                   'white': bool(white_only or rng.random() < 0.5), 'start': start, 'len': int(rng.integers(6, 14))})
    return ks

SCEN = {
    # speed sweep, LED off
    'slow_off':    {'bg': 'off', 'n_run': 220, 'start': (140, 110), 'vel': (2.5, 1.2)},
    'medium_off':  {'bg': 'off', 'n_run': 220, 'start': (130, 120), 'vel': (7.0, 3.1)},
    'fast_off':    {'bg': 'off', 'n_run': 200, 'start': (130, 140), 'vel': (14.0, 5.5)},
    'vfast_off':   {'bg': 'off', 'n_run': 160, 'start': (130, 100), 'vel': (24.0, 9.0)},
    # LED on
    'medium_on':   {'bg': 'on', 'n_run': 220, 'start': (130, 120), 'vel': (7.0, 3.1)},
    'fast_on':     {'bg': 'on', 'n_run': 200, 'start': (130, 140), 'vel': (14.0, 5.5)},
    'wall_on':     {'bg': 'on', 'n_run': 220, 'start': (120, 74), 'vel': (4.0, 0.25)},   # along the top wall
    'wall_off':    {'bg': 'off', 'n_run': 220, 'start': (120, 74), 'vel': (4.0, 0.25)},
    # washed-out (low contrast) version of the LED-off scene
    'medium_lo':   {'bg': 'off_lo', 'n_run': 220, 'start': (130, 120), 'vel': (7.0, 3.1)},
    # ball rolls, slows down and stops, sits still
    'stop_off':    {'bg': 'off', 'n_run': 240, 'start': (150, 200), 'vel': (6.0, -2.0), 'decel': 0.06},
    # moving players
    'kicks_off':   {'bg': 'off', 'n_run': 240, 'start': (130, 120), 'vel': (7.0, 3.1),
                    'events': {'kicks': kicks_many(240)}},
    'kicks_on':    {'bg': 'on', 'n_run': 240, 'start': (130, 120), 'vel': (7.0, 3.1),
                    'events': {'kicks': kicks_many(240, seed=5)}},
    # wires shift when rods move
    'wires_off':   {'bg': 'off', 'n_run': 220, 'start': (130, 120), 'vel': (7.0, 3.1),
                    'events': {'wire_moves': [{'start': s, 'len': 12, 'dx': 2, 'dy': -2} for s in range(20, 200, 40)]}},
    # camera mount wobble after hits
    'shake_off':   {'bg': 'off', 'n_run': 220, 'start': (130, 120), 'vel': (7.0, 3.1),
                    'shakes': [{'start': s, 'len': 15, 'amp': 1.5} for s in (40, 110, 170)]},
    # LEDs switched on after the background was learned with them off
    'light_change':{'bg': 'off', 'n_run': 200, 'start': (130, 120), 'vel': (7.0, 3.1), 'switch_bg': (60, 'on')},
    # a real game: ALL rods sliding up and down, the ball hit back and forth
    'game2_off':   {'bg': 'off', 'n_run': 300, 'start': (300, 150), 'vel': (8.0, 3.0),
                    'hits': [(40, (-12.0, 4.0)), (95, (18.0, -6.0)), (150, (-6.0, -7.0)), (210, (22.0, 5.0)), (250, (-9.0, 2.0))],
                    'events': {'slides': {'amp': [14, 10, 12, 9, 13, 11, 8, 15], 'period': [37, 53, 41, 61, 47, 59, 43, 31],
                                          'phase': [0, 1, 2, 3, 4, 5, 0.5, 1.5]},
                               'kicks': kicks_many(300, seed=11)}},
    'game2_on':    {'bg': 'on', 'n_run': 300, 'start': (300, 150), 'vel': (8.0, 3.0),
                    'hits': [(40, (-12.0, 4.0)), (95, (18.0, -6.0)), (150, (-6.0, -7.0)), (210, (22.0, 5.0)), (250, (-9.0, 2.0))],
                    'events': {'slides': {'amp': [14, 10, 12, 9, 13, 11, 8, 15], 'period': [37, 53, 41, 61, 47, 59, 43, 31],
                                          'phase': [0, 1, 2, 3, 4, 5, 0.5, 1.5]},
                               'kicks': kicks_many(300, seed=12)}},
    # same fast shot with a short exposure (1/3 of the frame instead of 95 %)
    'fast_off_shortexp':  {'bg': 'off', 'n_run': 200, 'start': (130, 140), 'vel': (14.0, 5.5), 'exposure': 0.33},
    'vfast_off_shortexp': {'bg': 'off', 'n_run': 160, 'start': (130, 100), 'vel': (24.0, 9.0), 'exposure': 0.33},
    # ball appears late (dropped in), noise higher (more gain)
    'drop_noisy':  {'bg': 'off', 'n_run': 200, 'start': (330, 240), 'vel': (-6.0, -4.0), 'ball_from': 40, 'noise': 4.0},
}

# ---- game-like play (play.py): players hit the ball AT THE RODS (under the masks),
#      pin-and-shoot from the 3-bar, goalie / defence blocks, goals and re-serves.
#      These are the tracker tests: lots of shots at the right goalie (rod 8).
SLIDES = {'amp': [10, 8, 9, 7, 10, 8, 6, 12], 'period': [37, 53, 41, 61, 47, 59, 43, 31],
          'phase': [0, 1, 2, 3, 4, 5, 0.5, 1.5]}
DRILL = {'white_scale': 0.3, 'pin_p': 0.6, 'shoot_p': 0.35, 'pass_p': 0.05, 'block_p': 0.0,
         'touch_p': 0.9, 'gone_len': (15, 30)}
SLOW = dict(DRILL, shot_v=(5.0, 10.0))
for _name, _bg, _seed, _pl in [('drill_off_a', 'off', 41, DRILL), ('drill_on_a', 'on', 43, DRILL),
                               ('drill_off_b', 'off', 47, DRILL), ('drill_on_b', 'on', 42, DRILL),
                               ('slowshot_off', 'off', 44, SLOW), ('slowshot_on', 'on', 45, SLOW)]:
    SCEN[_name] = {'bg': _bg, 'n_run': 400, 'start': (380, 150), 'vel': (4.0, 1.0), 'seed': _seed,
                   'play': _pl, 'events': {'slides': SLIDES, 'kicks': kicks_many(400, seed=_seed)}}
for _name, _bg in [('rally_off', 'off'), ('rally_on', 'on')]:
    SCEN[_name] = {'bg': _bg, 'n_run': 400, 'start': (342, 120), 'vel': (6.0, 2.0), 'seed': 22,
                   'play': {}, 'events': {'slides': SLIDES, 'kicks': kicks_many(400, seed=9)}}
TRACKER_SCENS = ['drill_off_a', 'drill_on_a', 'drill_off_b', 'drill_on_b', 'slowshot_off', 'slowshot_on',
                 'rally_off', 'rally_on']

# ----------------------------------------------------------------------------- settings
def base_settings(**kw):
    s = {'thresh': 25, 'area': 64, 'min': 12, 'max': 400,
         'crop': list(gen.CROP), 'walls': [int(gen.Y_LO), int(gen.Y_HI)], 'rod': gen.ROD_X,
         'alpha': 128, 'beta': 32, 'hit': 6, 'win': 24, 'coast': 40,
         'masks': gen.mask_strips(13)}
    s.update(kw)
    return s

SETTINGS = {
    'v3_defaults': base_settings(),                          # what's in the bitstream now
}

# ----------------------------------------------------------------------------- run + score
def run(build, sname, scen, settings=None, extra_regs=()):
    cfg = SCEN[scen]
    d = os.path.join(RT, 'scen2', scen)
    if not os.path.exists(os.path.join(d, 'frames.bin')):
        gen.build(scen, cfg)
    tr = json.load(open(os.path.join(d, 'truth.json')))
    s = settings or SETTINGS[sname]
    w, ctrl = gen.regs(s)
    lines = [f'-1 {a:x} {v:x}' for a, v in w]
    lines.append(f'-1 0 {ctrl | (1 << 16):x}')                    # learn
    for f, a, v in extra_regs:
        lines.append(f'{f} {a:x} {v:x}')
    rdir = os.path.join(RT, 'res', os.path.basename(build), sname)
    os.makedirs(rdir, exist_ok=True)
    rf = os.path.join(rdir, f'{scen}.regs'); open(rf, 'w').write('\n'.join(lines) + '\n')
    out = os.path.join(rdir, f'{scen}.csv')
    n = tr['n_learn'] + tr['n_run']
    subprocess.run([os.path.join(build, 'harness'), os.path.join(d, 'frames.bin'), str(n), rf, out],
                   check=True, capture_output=True)
    return score(tr, out)

def score(tr, csv):
    rows = np.genfromtxt(csv, delimiter=',', names=True)
    truth = tr['truth']
    vis_f, det_err, false_det, lock_ok, false_lock, pred_err = [], [], 0, 0, 0, []
    tracked, n_ball = 0, 0
    first_vis = first_lock = None
    det_ok = 0
    n_vis = 0
    for r in rows:
        f = int(r['frame'])
        t = truth[f]
        has = t.get('x') is not None
        vis = has and t['vis'] >= 0.5 * FULL_AREA
        if f < tr['n_learn']:
            continue
        if vis:
            n_vis += 1
            if first_vis is None:
                first_vis = f
        if r['found']:
            if not has:
                false_det += 1
            else:
                e = np.hypot(r['mx'] - t['x'], r['my'] - t['y'])
                if e > 10:
                    false_det += 1
                else:
                    det_err.append(e)
                    if vis and e < 3:
                        det_ok += 1
        if has:
            n_ball += 1
            if r['state'] in (1, 2) and np.hypot(r['tx'] - t['x'], r['ty'] - t['y']) < 6:
                tracked += 1
        if r['state'] in (1, 2):
            if has:
                e = np.hypot(r['tx'] - t['x'], r['ty'] - t['y'])
                if e > 15:
                    false_lock += 1
                if r['state'] == 1 and e < 5 and vis:
                    lock_ok += 1
                    if first_lock is None:
                        first_lock = f
                if (r['state'] == 1 and r['pred_ok'] and t.get('cross') is not None
                        and 3 <= t['cross_in'] <= 60 and e < 5):
                    pred_err.append(abs(r['pred_y'] - t['cross']))
            else:
                false_lock += 1
    # ---- goalie-prediction metrics, NOT filtered by whether the tracker is right ----
    #   frames where the ball will cross the goalie rod in 2..40 frames, with no
    #   player touch before it (a crossing the tracker could know about)
    pg = pb = pn = 0
    perr = []
    appr = {}                     # crossing -> (lead, err) of the last prediction >= 3 frames ahead
    pfalse = pvalid = 0
    for r in rows:
        f = int(r['frame'])
        if f < tr['n_learn']:
            continue
        t = truth[f]
        if r['pred_ok']:
            pvalid += 1
        if t.get('x') is not None and t.get('cross') is not None and 2 <= t['cross_in'] <= 40:
            pn += 1
            key = (round(t['cross'], 2), round(f + t['cross_in'], 2))
            appr.setdefault(key, None)
            if r['pred_ok']:
                e = abs(r['pred_y'] - t['cross'])
                perr.append(e)
                pg += e <= 8
                pb += e > 20
                if t['cross_in'] >= 3:
                    appr[key] = e
        elif r['pred_ok'] and (t.get('x') is None or t['vx'] <= 0):
            pfalse += 1           # predicting a shot while the ball is gone or going away
    m_pred = {
        'p_n': pn,
        'p_good%': 100.0 * pg / max(1, pn),
        'p_bad%': 100.0 * pb / max(1, pn),
        'p_med': float(np.median(perr)) if perr else None,
        'n_appr': len(appr),
        'save%': 100.0 * sum(1 for v in appr.values() if v is not None and v <= 10) / max(1, len(appr)),
        'p_false%': 100.0 * pfalse / max(1, pvalid),
    }
    m = {
        'acq': (first_lock - first_vis) if (first_lock is not None and first_vis is not None) else None,
        'det%': 100.0 * det_ok / max(1, n_vis),
        'err_med': float(np.median(det_err)) if det_err else None,
        'err_p95': float(np.percentile(det_err, 95)) if det_err else None,
        'lock%': 100.0 * lock_ok / max(1, n_vis),
        'false_det': false_det,
        'false_lock': false_lock,
        'pred_med': float(np.median(pred_err)) if pred_err else None,
        'pred_p90': float(np.percentile(pred_err, 90)) if pred_err else None,
        'n_vis': n_vis,
        'track%': 100.0 * tracked / max(1, n_ball),
    }
    m.update(m_pred)
    return m

def fmt(m):
    f = lambda v, p='%.1f': ('-' if v is None else p % v)
    return (f"track {m['track%']:5.1f}%  acq {f(m['acq'], '%d'):>3}  det {m['det%']:5.1f}%  err {f(m['err_med'], '%.2f')}/{f(m['err_p95'], '%.2f')}"
            f"  lock {m['lock%']:5.1f}%  falseDet {m['false_det']:3d}  falseLock {m['false_lock']:3d}"
            f"  pred {f(m['pred_med'])}/{f(m['pred_p90'])}  (vis {m['n_vis']})")

def fmt_pred(m):
    f = lambda v, p='%.1f': ('-' if v is None else p % v)
    if not m.get('n_appr'):
        return f"track {m['track%']:5.1f}%  (no goalie approaches)  falsePred {m['p_false%']:4.1f}%"
    return (f"track {m['track%']:5.1f}%  shots {m['n_appr']:2d}  save-able {m['save%']:5.1f}%  "
            f"predGood {m['p_good%']:5.1f}%  predBad {m['p_bad%']:4.1f}%  predErr {f(m['p_med'])}  "
            f"falsePred {m['p_false%']:4.1f}%  falseLock {m['false_lock']:3d}")

if __name__ == '__main__':
    build, sname = sys.argv[1], sys.argv[2]
    scens = sys.argv[3:] or list(SCEN)
    for sc in scens:
        m = run(build, sname, sc)
        print(f'{sc:13s} {fmt(m)}', flush=True)
