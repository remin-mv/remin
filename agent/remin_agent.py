#!/usr/bin/env python3
"""Remin host agent - runs on the host PC of any Vast.ai machine (17 Dec 2026).

What it does
  * Reads every NVIDIA GPU: temperature, fan, power and the limits the card itself declares.
  * Knows if the machine is rented, mining or idle (from the running containers / processes).
  * Mining modes are TEMPERATURE targets, not fixed watts:  off | silent | medium | high.
    While mining it raises power slowly until the GPU reaches the mode's target, and lowers it
    when the GPU or the fans go above it. Every machine finds its own level.
  * Rented: always the card's full default power. The agent never slows a client down.

Honest defaults
  * Control is OFF after install: the agent only watches until the host switches control on.
  * A GPU whose readings are missing is never touched ("watch only").
  * It never goes above the power limit the card declares, never below its declared minimum.
  * If a GPU stays too hot even at minimum power, mining is switched off and an alert is raised.
  * Listens only on the Tailscale address (or localhost). Changes need the pairing token.

Several PCs: install with the same pairing code (--join) and they find each other on the home network.
API (JSON)   GET /api/state     POST /api/mode/<off|silent|medium|high>     POST /api/control/<on|off>
Use at your own risk: no warranty of any kind (see LICENSE).
"""
import hashlib, hmac, json, os, secrets, select, socket, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = '0.4'
CONF_DIR = os.path.expanduser(os.environ.get('REMIN_HOME', '~/.config/remin'))
CONF = f'{CONF_DIR}/agent.json'
PORT = int(os.environ.get('REMIN_PORT', 8790))
DISCOVERY_PORT = int(os.environ.get('REMIN_DISCOVERY_PORT', 8789))   # UDP, home network only
TICK = 15                       # seconds between control steps

# Targets per mode. temp = GPU core C, fan = fan %, cap = share of the card's default power.
MODES = {
    'silent': dict(temp=62, fan=55, cap=0.65),
    'medium': dict(temp=68, fan=75, cap=0.80),
    'high':   dict(temp=74, fan=100, cap=1.00),
}
FLOOR_SHARE = 0.45              # never ask for less than 45% of default power (or the card's minimum)
STEP_UP, STEP_DOWN = 0.025, 0.05   # share of default power per step: up slowly, down fast
HOT_MARGIN, GIVE_UP_S = 5, 300     # still >target+5 C at the floor for 5 min -> mining off
HARD_LIMIT = 85                    # alert at any time, in any state

DEFAULTS = dict(
    control_enabled=False, mode='off', token='',
    mining_images=['cloreai/mining', 'nicehash', 'miner'],
    mining_processes=['t-rex', 'lolminer', 'gminer', 'miner', 'nbminer', 'xmrig', 'rigel', 'bzminer', 'teamredminer'],
    mining_stop_cmd='', mining_start_cmd='', bind='', port=0,
)


def load_conf():
    c = dict(DEFAULTS)
    try:
        c.update(json.load(open(CONF)))
    except Exception:
        pass
    if not c['token']:
        c['token'] = secrets.token_urlsafe(12)
        save_conf(c)
    return c


def save_conf(c):
    os.makedirs(CONF_DIR, exist_ok=True)
    tmp = CONF + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(c, f, indent=1)
    os.chmod(tmp, 0o600)
    os.replace(tmp, CONF)


def sh(args, timeout=20):
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout, shell=isinstance(args, str))
        return r.returncode, r.stdout
    except Exception as e:
        return 1, str(e)


def num(x):
    try:
        return float(x)
    except Exception:
        return None          # "[N/A]", "[Not Supported]" ...


class Nvidia:
    """Real hardware through nvidia-smi."""
    Q = 'index,name,temperature.gpu,fan.speed,power.draw,power.limit,power.min_limit,power.default_limit,power.max_limit,utilization.gpu'

    def read(self):
        code, out = sh(['nvidia-smi', f'--query-gpu={self.Q}', '--format=csv,noheader,nounits'])
        gpus = []
        if code:
            return gpus
        for line in out.strip().splitlines():
            p = [x.strip() for x in line.split(',')]
            if len(p) < 10:
                continue
            gpus.append(dict(index=int(p[0]), name=p[1], temp=num(p[2]), fan=num(p[3]), power=num(p[4]), limit=num(p[5]),
                             min=num(p[6]), default=num(p[7]), max=num(p[8]), util=num(p[9])))
        return gpus

    def set_limit(self, index, watts):
        code, _ = sh(['sudo', '-n', 'nvidia-smi', '-i', str(index), '-pl', str(int(watts))])
        return code == 0

    def docker(self, *args, timeout=20):
        """docker, then sudo -n docker. Returns (code, output); code != 0 means Docker cannot be read."""
        code, out = sh(['docker', *args], timeout=timeout)
        if code:
            code, out = sh(['sudo', '-n', 'docker', *args], timeout=timeout)
        return code, out

    def activity(self, conf):
        """'rented' | 'mining' | 'idle' | 'unknown' from the containers on this PC.
        'unknown' = Docker cannot be read, so a client may be there: the agent then changes nothing."""
        code, out = self.docker('ps', '--format', '{{.Names}}\t{{.Image}}')
        if code:
            return 'unknown'
        mining = rented = False
        for line in out.strip().splitlines():
            name, _, image = line.partition('\t')
            if not name.startswith('C.'):          # Vast names its containers C.<instance id>
                continue
            if any(k in image.lower() for k in conf['mining_images']):
                mining = True
            else:
                rented = True
        if not rented and not mining:              # a miner started by the host outside Vast
            code, out = sh(['nvidia-smi', '--query-compute-apps=process_name', '--format=csv,noheader'])
            if not code and any(k in out.lower() for k in conf['mining_processes']):
                mining = True
        return 'rented' if rented else ('mining' if mining else 'idle')

    def mining(self, conf, start):
        cmd = conf['mining_start_cmd' if start else 'mining_stop_cmd']
        if cmd:
            return sh(cmd, timeout=90)[0] == 0
        flag = [] if start else ['--filter', 'status=running']
        code, out = self.docker('ps', '-a', *flag, '--format', '{{.Names}}\t{{.Image}}')
        ok = False
        for line in out.strip().splitlines() if not code else []:
            name, _, image = line.partition('\t')
            if name.startswith('C.') and any(k in image.lower() for k in conf['mining_images']):
                ok = self.docker('start' if start else 'stop', name, timeout=90)[0] == 0 or ok
        return ok


class Agent:
    def __init__(self, hw, conf=None, clock=time.time):
        self.hw, self.conf, self.clock = hw, conf or load_conf(), clock
        self.lock = threading.Lock()
        self.gpus, self.activity, self.alerts, self.log = [], 'idle', [], []
        self.want = {}            # gpu index -> watts the governor wants
        self.hot_since = {}       # gpu index -> time it has been too hot at the floor
        self.persist = conf is None
        self.peers = None

    # ---- helpers ----
    def note(self, text):
        self.log = ([dict(t=int(self.clock()), text=text)] + self.log)[:30]

    def controllable(self, g):
        return all(g.get(k) is not None for k in ('temp', 'limit', 'default')) and g['default'] > 0

    def bounds(self, g, mode):
        lo = max(g['min'] or 0, FLOOR_SHARE * g['default'])
        hi = min(g['max'] or g['default'], g['default'], MODES[mode]['cap'] * g['default'])
        return lo, max(lo, hi)

    def apply(self, g, watts):
        watts = int(round(watts))
        if g['limit'] is not None and abs(g['limit'] - watts) < 1:
            return
        if self.hw.set_limit(g['index'], watts):
            g['limit'] = watts
        else:
            self.alert(g, 'cannot set the power limit (missing permission)')

    def alert(self, g, text):
        a = f"GPU {g['index']} {g['name']}: {text}"
        if a not in self.alerts:
            self.alerts.append(a); self.note(a)

    def set_mode(self, mode):
        with self.lock:
            old = self.conf['mode']
            self.conf['mode'] = mode
            if self.persist: save_conf(self.conf)
            if self.conf['control_enabled']:
                if mode == 'off' and old != 'off':
                    self.hw.mining(self.conf, False); self.note('mining switched off')
                if mode != 'off' and old == 'off':
                    self.hw.mining(self.conf, True); self.note('mining switched on')
            self.want.clear(); self.hot_since.clear()
            self.note(f'mode {old} -> {mode}')

    def set_control(self, on):
        with self.lock:
            self.conf['control_enabled'] = bool(on)
            if self.persist: save_conf(self.conf)
            self.want.clear()
            self.note('control switched ' + ('on' if on else 'off - watching only'))

    # ---- one control step ----
    def step(self):
        with self.lock:
            self.gpus = self.hw.read()
            self.activity = self.hw.activity(self.conf)
            self.alerts = []
            if self.activity == 'unknown':
                self.alerts.append('Cannot read Docker on this PC, so Remin cannot tell if it is rented. Nothing will be changed.')
            mode, now = self.conf['mode'], self.clock()
            for g in self.gpus:
                g['control'] = 'watch only'
                if g['temp'] is not None and g['temp'] >= HARD_LIMIT:
                    self.alert(g, f"{g['temp']:.0f} C - too hot")
                if not self.controllable(g):
                    continue
                if not self.conf['control_enabled']:
                    g['control'] = 'off'
                    continue
                if self.activity == 'unknown':                      # cannot see the containers -> hands off
                    g['control'] = 'cannot read Docker - not changing anything'
                    continue
                if self.activity == 'rented':                       # a client always gets full power
                    g['control'] = 'rented - full power'
                    self.apply(g, min(g['default'], g['max'] or g['default']))
                    self.want.pop(g['index'], None)
                    continue
                if mode == 'off' or self.activity != 'mining':
                    g['control'] = 'idle' if mode != 'off' else 'mining off'
                    continue
                t, (lo, hi) = MODES[mode], self.bounds(g, mode)
                w = self.want.get(g['index'], lo)                   # start from the bottom
                fan = g['fan'] if g['fan'] is not None else 0
                up, down = STEP_UP * g['default'], STEP_DOWN * g['default']
                if g['temp'] > t['temp'] + 1 or fan > t['fan'] + 5:
                    w -= down
                elif g['temp'] < t['temp'] - 3 and fan <= t['fan']:
                    w += up
                w = min(hi, max(lo, w))
                self.want[g['index']] = w
                g['control'] = f"{mode} - target {t['temp']} C"
                g['target'] = t['temp']
                self.apply(g, w)
                if w <= lo and g['temp'] > t['temp'] + HOT_MARGIN:   # too hot even at the minimum
                    self.hot_since.setdefault(g['index'], now)
                    if now - self.hot_since[g['index']] >= GIVE_UP_S:
                        self.alert(g, f"still {g['temp']:.0f} C at minimum power - mining switched off")
                        self.conf['mode'] = 'off'
                        if self.persist: save_conf(self.conf)
                        self.hw.mining(self.conf, False)
                        self.hot_since.clear(); self.want.clear()
                        break
                else:
                    self.hot_since.pop(g['index'], None)

    def state(self):
        with self.lock:
            return dict(agent='remin', version=VERSION, hostname=socket.gethostname(), t=int(self.clock()), activity=self.activity,
                        mode=self.conf['mode'], control_enabled=self.conf['control_enabled'],
                        modes={k: dict(v) for k, v in MODES.items()}, gpus=self.gpus, alerts=self.alerts, log=self.log[:10],
                        peers=self.peers.list() if self.peers else [])


def make_handler(agent):
    class H(BaseHTTPRequestHandler):
        def send(self, code, obj):
            body = json.dumps(obj).encode()
            self.send_response(code); self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

        def authed(self):
            return secrets.compare_digest(self.headers.get('X-Remin-Token', ''), agent.conf['token'])

        def do_GET(self):
            if self.path.split('?')[0] != '/api/state': return self.send(404, dict(error='not found'))
            if not self.authed(): return self.send(401, dict(error='pairing token needed'))
            self.send(200, agent.state())

        def do_POST(self):
            if not self.authed(): return self.send(401, dict(error='pairing token needed'))
            p = self.path.strip('/').split('/')
            if len(p) == 3 and p[:2] == ['api', 'mode'] and p[2] in ('off', *MODES):
                agent.set_mode(p[2])
            elif len(p) == 3 and p[:2] == ['api', 'control'] and p[2] in ('on', 'off'):
                agent.set_control(p[2] == 'on')
            else:
                return self.send(404, dict(error='not found'))
            self.send(200, agent.state())

        def log_message(self, *a):
            pass
    return H


SKIP_IFACES = ('lo', 'docker', 'br-', 'veth', 'virbr', 'cni', 'flannel')


def private_ifaces():
    """[(ip, broadcast or None)] for the home network and Tailscale. Never a public address,
    never Docker's networks (client containers must not reach the agent)."""
    import ipaddress
    found = []
    code, out = sh(['ip', '-4', '-o', 'addr', 'show'])
    for line in out.splitlines() if not code else []:
        p = line.split()
        if len(p) < 4 or p[1].startswith(SKIP_IFACES):
            continue
        try:
            ip = ipaddress.ip_address(p[3].split('/')[0])
        except ValueError:
            continue
        tailscale = ip in ipaddress.ip_network('100.64.0.0/10')
        if ip.is_private or tailscale:
            net = ipaddress.ip_interface(p[3]).network
            brd = None if tailscale or net.prefixlen > 30 else str(net.broadcast_address)
            found.append((str(ip), brd))
    found.sort(key=lambda x: not x[0].startswith('100.'))     # Tailscale first: it works away from home too
    return found


def bind_addresses(conf):
    if conf['bind']:
        return [conf['bind']]
    return [ip for ip, _ in private_ifaces()] + ['127.0.0.1']


class Peers:
    """Agents of the same owner find each other on the home network (UDP broadcast).
    Same pairing token = same owner: every announcement is signed with the token, so a
    neighbour's PC is ignored. The app then adds the other PCs by itself - one QR code for all."""
    EVERY, KEEP = 20, 90

    def __init__(self, agent, port, reach):
        self.agent, self.port, self.reach = agent, port, reach
        self.me = secrets.token_hex(6)
        self.seen = {}

    def sign(self, ident, name, port, ts):
        msg = f'{ident}|{name}|{port}|{ts}'.encode()
        return hmac.new(self.agent.conf['token'].encode(), msg, hashlib.sha256).hexdigest()[:32]

    def packet(self):
        ts, name = int(time.time()), socket.gethostname()
        return json.dumps(dict(remin=1, i=self.me, n=name, p=self.port, a=self.reach, ts=ts,
                               h=self.sign(self.me, name, self.port, ts))).encode()

    def accept(self, data, src):
        try:
            m = json.loads(data)
            if m.get('remin') != 1 or m['i'] == self.me or abs(time.time() - m['ts']) > 600:
                return
            if not hmac.compare_digest(m['h'], self.sign(m['i'], m['n'], m['p'], m['ts'])):
                return                                   # another owner's PC (or a forgery): ignore
            addrs = [f"{src}:{int(m['p'])}"] + [f"{x}:{int(m['p'])}" for x in m.get('a', []) if isinstance(x, str)]
            addrs = sorted(dict.fromkeys(addrs), key=lambda x: not x.startswith('100.'))
            self.seen[m['i']] = dict(name=str(m['n'])[:60], address=','.join(addrs[:4]), t=time.time())
        except Exception:
            pass

    def list(self):
        now = time.time()
        fresh = sorted((v for v in self.seen.values() if now - v['t'] < self.KEEP), key=lambda v: -v['t'])
        out = {}
        for v in fresh:                      # a restarted agent announces under a new id: keep one entry per address
            out.setdefault(v['address'], dict(name=v['name'], address=v['address']))
        return list(out.values())

    def run(self):
        last = 0
        rx, tx = [], []
        while True:
            try:
                if time.time() - last >= self.EVERY:
                    for sck in rx + tx:
                        sck.close()
                    rx, tx = [], []
                    for ip, brd in private_ifaces():
                        if not brd:                      # Tailscale has no broadcast
                            continue
                        r = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                        r.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                        if hasattr(socket, 'SO_REUSEPORT'):
                            r.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
                        r.bind((brd, DISCOVERY_PORT)); rx.append(r)
                        t = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                        t.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                        t.bind((ip, 0)); t.sendto(self.packet(), (brd, DISCOVERY_PORT)); tx.append(t)
                    last = time.time()
                ready = select.select(rx, [], [], 2)[0] if rx else (time.sleep(2) or [])
                for r in ready:
                    data, (src, _) = r.recvfrom(2048)
                    self.accept(data, src)
            except Exception:
                time.sleep(5)


def main():
    if '--once' in sys.argv:        # read-only check: one reading, no config file, no server, nothing changed
        agent = Agent(Nvidia(), dict(DEFAULTS, token='-'))
        agent.step()
        st = agent.state()
        print(f"activity: {st['activity']}")
        for g in st['gpus']:
            print(f"GPU {g['index']} {g['name']}: {g['temp']} C, fan {g['fan']}%, {g['power']} W now, limit {g['limit']} W "
                  f"(card allows {g['min']}-{g['max']} W, default {g['default']} W) -> {g['control']}")
        if not st['gpus']: print('no NVIDIA GPU readings')
        return
    agent = Agent(Nvidia())
    if '--port' in sys.argv:                       # remembered in the config
        agent.conf['port'] = int(sys.argv[sys.argv.index('--port') + 1]); save_conf(agent.conf)
    if '--join' in sys.argv:                       # same token as your first PC: the app then finds this one by itself
        code = sys.argv[sys.argv.index('--join') + 1]
        token = code.split('&t=')[1].split('&')[0] if '&t=' in code else code
        if len(token) < 8:
            print('That does not look like a pairing code.'); sys.exit(1)
        agent.conf['token'] = token; save_conf(agent.conf)
        print('Joined: this PC now uses the same pairing code as your other PC.')
    if '--port' in sys.argv or '--join' in sys.argv:
        if '--pair' not in sys.argv:
            return
    global PORT
    PORT = agent.conf.get('port') or PORT
    addrs = bind_addresses(agent.conf)
    reach = [x for x in addrs if x != '127.0.0.1'] or addrs
    if '--pair' in sys.argv:
        link = 'remin://pair?h=' + ','.join(f'{x}:{PORT}' for x in reach) + '&t=' + agent.conf['token'] + '&n=' + socket.gethostname()
        print('Open Remin on your iPhone, tap "Scan the code" and point it here:\n')
        code, qr = sh(['qrencode', '-t', 'ANSIUTF8', '-m', '2', link])
        print(qr if code == 0 else '(install "qrencode" to see a QR code here:  sudo apt install qrencode)\n')
        print(f'Or open this link on the iPhone (or paste it in the app):\n{link}')
        if not any(x.startswith('100.') for x in reach):
            print('\nNo Tailscale found: the app will reach this PC only on the same Wi-Fi / home network.')
        return
    handler = make_handler(agent)
    for x in addrs:
        try:
            srv = ThreadingHTTPServer((x, PORT), handler)
            threading.Thread(target=srv.serve_forever, daemon=True).start()
        except OSError as e:
            print(f'cannot listen on {x}:{PORT} - {e}', flush=True)
    agent.peers = Peers(agent, PORT, [x for x in reach if x != '127.0.0.1'])
    threading.Thread(target=agent.peers.run, daemon=True).start()
    addr = ', '.join(reach)
    print(f'Remin agent {VERSION} on {addr}:{PORT} - control ' + ('on' if agent.conf['control_enabled'] else 'off (watching only)'), flush=True)
    while True:
        try:
            agent.step()
        except Exception as e:
            agent.note(f'error: {e}')
        time.sleep(TICK)


if __name__ == '__main__':
    main()
