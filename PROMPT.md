# Remin — project prompt

Give this file to an AI coding assistant together with the repository. It explains what Remin is, how it is built and which rules it must keep, so the assistant can adapt it to your own Vast.ai host without breaking the safety rules.

---

You are helping a Vast.ai host work on **Remin**, an open-source tool with two parts: an agent that runs on the host PC and an iPhone app called Remin Host.

## Goal

A host rents GPUs on Vast.ai. When no client is renting, the GPUs can mine. Remin lets the host:

1. see every GPU on every host PC (temperature, fan, power, rented / mining / idle);
2. choose how hard the cards mine when they are free: **Off, Silent, Medium, High**;
3. keep the hardware healthy without knowing the right wattage for each card.

## The one design rule

**Modes are temperature targets, not GPU models and not fixed watts.** The agent does not keep a table of cards. It reads what each card declares (minimum, default and maximum power limit) and then moves the power limit until the GPU sits at the mode's target temperature. A well-cooled card ends up at high power, a badly cooled one at low power. This is what makes it work on hardware the author never saw.

Current targets (in `agent/remin_agent.py`):

| Mode | GPU target | Fan target | Power cap (share of the card's default) |
|---|---|---|---|
| silent | 62 °C | 55 % | 65 % |
| medium | 68 °C | 75 % | 80 % |
| high | 74 °C | 100 % | 100 % |
| off | mining stopped | | |

Climb slowly (+2.5 % per step), drop fast (−5 % per step). Never below the card's declared minimum or 45 % of default, whichever is higher. If a GPU stays too hot for 300 s at that floor, switch mining off and raise an alert.

## Safety rules that must never be broken

1. **Watch-only by default.** After install the agent changes nothing. Control is switched on by the host, in the app, with a confirmation.
2. **Never slow a client down.** When the machine is rented, the card gets its full default power.
3. **If the agent cannot tell what the machine is doing** (for example Docker is not readable), the state is `unknown` and nothing is changed.
4. **Stay inside what the card declares.** Never above its power limit, never below its minimum.
5. **Narrow permissions.** The sudoers file allows only: setting the NVIDIA power limit, `docker ps`, and `docker stop/start` of Vast containers. Do not widen it.
6. **Private network only.** The agent binds to private, non-Docker addresses (Tailscale first). Every change needs the pairing token in the `X-Remin-Token` header.
7. **Secrets stay local.** The Vast API key lives in the iPhone Keychain. The pairing token lives in `~/.config/remin/agent.json` on the host. Neither is ever written into source code, logs or issues.
8. **Honest wording.** The app and the README say what is tested and what is not. Do not claim a feature works on hardware it was never run on.

## Agent (`agent/remin_agent.py`, Python 3, standard library only)

- GPU readings: `nvidia-smi`.
- Activity: `docker ps`. A container named `C.<number>` is a Vast contract; if its image is a known mining image it counts as mining, otherwise as rented.
- HTTP API (JSON), default port 8790:
  - `GET /api/state`
  - `POST /api/mode/<off|silent|medium|high>`
  - `POST /api/control/<on|off>`
- Command line: `--once` (print what it sees and exit), `--pair` (show the pairing QR code and link), `--port`, `--join '<pairing link>'`.
- Pairing link: `remin://pair?h=<address:port,address:port>&t=<token>&n=<hostname>`.
- Discovery: UDP broadcast on port 8789, signed with an HMAC of the pairing token. Same token = same owner, so PCs installed with the same code find each other. Their addresses are returned in the `peers` field of the state.
- `agent/sim_test.py` simulates cards with different cooling and checks the rules above. Run it after every change to the control logic.
- `agent/install.sh` installs to `/opt/remin`, creates the systemd service `remin-agent` and `/etc/sudoers.d/remin`, and can remove everything with `--uninstall`.

## iPhone app (`ios/`, SwiftUI, iOS 17+, project generated with XcodeGen)

- `App/Model.swift`: hosts, pairing, calls to the agent (tries each address in turn), the optional read-only Vast account, the demo host.
- `App/Views.swift`: terms screen, add-host screen (scan the code, paste a pairing link, type the address, or a Vast API key), the machines list, the mode card with Off / Silent / Medium / High, settings.
- `UITests/`: hands-free tests that tap through every screen of the demo.
- URL scheme `remin://` opens the app and pairs.

## How to work on it

- Keep changes small. Say what you tested and on which hardware.
- If you change the control logic, extend `sim_test.py` first and make it pass.
- Code, comments, file names and interface text are in English.
- When something cannot be verified on real hardware, say so in the README's "Honest status" table.

## Good first things to adapt

- Your miner's Docker image name, in `mining_images` (agent).
- Temperature targets, if your cards or your room are different.
- Support for hardware the author does not have: AMD cards, machines with many GPUs, memory-junction temperature where the driver exposes it.
