"""mktable.py old.json new.json -> markdown results table (tracked %, shot metrics)"""
import json, sys
a = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))
NAMES = {
 'slow_off': 'Slow roll', 'medium_off': 'Medium shot, LED off', 'medium_on': 'Medium shot, LED on',
 'fast_off': 'Hard shot (7 m/s), LED off', 'fast_on': 'Hard shot, LED on', 'vfast_off': 'Very hard shot (12 m/s)',
 'fast_off_shortexp': 'Hard shot, short exposure', 'vfast_off_shortexp': 'Very hard shot, short exposure',
 'wall_off': 'Along the wall, LED off', 'wall_on': 'Along the wall, LED on', 'medium_lo': 'Washed-out picture',
 'stop_off': 'Ball slows and stops', 'kicks_off': 'Players kicking, LED off', 'kicks_on': 'Players kicking, LED on',
 'wires_off': 'Wires moving', 'shake_off': 'Camera wobble', 'light_change': 'Lights switched on after learning',
 'drop_noisy': 'Noisy picture, ball dropped in', 'game2_off': 'Old full game (hits at random spots), LED off',
 'game2_on': 'Old full game, LED on',
 'drill_off_a': 'Shooting drill A, LED off', 'drill_on_a': 'Shooting drill A, LED on',
 'drill_off_b': 'Shooting drill B, LED off', 'drill_on_b': 'Shooting drill B, LED on',
 'slowshot_off': 'Slow-shot drill, LED off', 'slowshot_on': 'Slow-shot drill, LED on',
 'rally_off': 'Rally (hits at the rods), LED off', 'rally_on': 'Rally, LED on',
}
f = lambda v: '-' if v is None else f'{v:.0f}'
print('| Scenario | Tracked v4 | Tracked **v5** | Shots | Good shot predictions v4 | **v5** |')
print('|---|---|---|---|---|---|')
for k in NAMES:
    if k not in a or k not in b: continue
    x, y = a[k], b[k]
    if y.get('n_appr') and y['n_appr'] >= 2:
        sh = f"{y['n_appr']}"; s1 = f"{x['save%']:.0f} %"; s2 = f"**{y['save%']:.0f} %**"
    else:
        sh = s1 = s2 = ''
    print(f"| {NAMES[k]} | {x['track%']:.0f} % | **{y['track%']:.0f} %** | {sh} | {s1} | {s2} |")
import numpy as np
def tot(r):
    sh = [m for m in r.values() if m.get('n_appr')]
    return (np.mean([m['track%'] for m in r.values()]),
            sum(m['save%'] * m['n_appr'] for m in sh) / max(1, sum(m['n_appr'] for m in sh)),
            sum(m['n_appr'] for m in sh),
            np.mean([m['p_good%'] for m in sh]), np.mean([m['p_bad%'] for m in sh]),
            np.mean([m['false_lock'] for m in r.values()]))
ta, tb = tot(a), tot(b)
print(f"| **All {len(b)} scenarios** | {ta[0]:.0f} % | **{tb[0]:.0f} %** | {tb[2]} | {ta[1]:.0f} % | **{tb[1]:.0f} %** |")
print()
print(f"Prediction within 8 px (frames 2..40 before the crossing): v4 {ta[3]:.0f} % -> v5 {tb[3]:.0f} %;"
      f" more than 20 px off: v4 {ta[4]:.1f} % -> v5 {tb[4]:.1f} %; frames locked on the wrong thing per scenario: v4 {ta[5]:.0f} -> v5 {tb[5]:.0f}")
