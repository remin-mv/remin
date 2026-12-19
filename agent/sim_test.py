#!/usr/bin/env python3
"""Simulation test for remin_agent.py - no real GPU needed.  python3 sim_test.py"""
import remin_agent as ra

class SimHW:
    """One fake GPU. temp settles at ambient + power * c_per_watt; fan follows temp."""
    def __init__(self, name, default, minimum, c_per_watt, ambient=24, broken=False):
        self.g = dict(index=0, name=name, default=default, min=minimum, max=default, limit=default)
        self.k, self.amb, self.temp, self.act, self.broken = c_per_watt, ambient, ambient + 10.0, 'mining', broken
        self.mining_on, self.sets = True, 0
    def read(self):
        draw = self.g['limit'] * 0.97 if (self.act != 'idle') else 30
        self.temp += (self.amb + draw * self.k - self.temp) * 0.35          # thermal lag
        fan = max(30, min(100, (self.temp - 40) * 2.6))
        g = dict(self.g, temp=None if self.broken else round(self.temp, 1), fan=round(fan), power=round(draw), util=99)
        return [g]
    def set_limit(self, i, w): self.g['limit'] = w; self.sets += 1; return True
    def activity(self, conf): return self.act
    def mining(self, conf, start): self.mining_on = start; self.act = 'mining' if start else 'idle'; return True

def run(hw, mode, minutes, control=True, clock=None):
    conf = dict(ra.DEFAULTS, token='t', control_enabled=control, mode=mode)
    t = [0.0]
    a = ra.Agent(hw, conf, clock=lambda: t[0])
    for _ in range(int(minutes * 60 / ra.TICK)):
        a.step(); t[0] += ra.TICK
    return a

ok = True
def check(label, cond, detail):
    global ok; ok &= bool(cond); print(('PASS ' if cond else 'FAIL ') + label + ' - ' + detail)

for name, default, minimum, k in [('RTX 4090 good cooling', 450, 150, 0.090), ('RTX 4090 poor cooling', 450, 150, 0.135),
                                  ('RTX 3090 blower', 350, 100, 0.150), ('RTX 3060', 170, 100, 0.220)]:
    for mode in ('silent', 'medium', 'high'):
        hw = SimHW(name, default, minimum, k); a = run(hw, mode, 40)
        g = a.gpus[0]; t = ra.MODES[mode]
        check(f'{name} / {mode}', g['temp'] <= t['temp'] + 2 and g['limit'] <= default * t['cap'] + 1 and g['limit'] >= minimum,
              f"{g['limit']:.0f} W of {default} W, {g['temp']:.0f} C (target {t['temp']}), fan {g['fan']:.0f}%")

hw = SimHW('RTX 4090', 450, 150, 0.09); a = run(hw, 'high', 20, control=False)
check('control off -> never touches power', hw.sets == 0, f'{hw.sets} changes')
hw = SimHW('GPU without readings', 300, 100, 0.1, broken=True); a = run(hw, 'high', 20)
check('missing temperature -> watch only', hw.sets == 0 and a.gpus[0]['control'] == 'watch only', a.gpus[0]['control'])
hw = SimHW('RTX 4090', 450, 150, 0.09); hw.g['limit'] = 280; hw.act = 'rented'; a = run(hw, 'silent', 5)
check('rented -> full power', hw.g['limit'] == 450, f"{hw.g['limit']} W")
hw = SimHW('RTX 3090', 350, 100, 0.12); hw.g['limit'] = 250; hw.act = 'unknown'; a = run(hw, 'high', 10)
check('Docker unreadable -> never touches power', hw.sets == 0 and len(a.alerts) == 1, f"{hw.sets} changes, {len(a.alerts)} alert")
hw = SimHW('oven', 350, 100, 0.40); a = run(hw, 'silent', 30)
check('too hot at minimum -> mining off + alert', a.conf['mode'] == 'off' and not hw.mining_on, f"mode {a.conf['mode']}, alerts {len(a.log)} log lines")
hw = SimHW('RTX 3090', 350, 100, 0.12); a = run(hw, 'medium', 10); a.set_mode('off')
check('Off button stops mining', not hw.mining_on, 'mining_on ' + str(hw.mining_on))
a.set_mode('silent'); check('leaving Off restarts mining', hw.mining_on, 'mining_on ' + str(hw.mining_on))
print('\nALL PASS' if ok else '\nSOME FAILED')
