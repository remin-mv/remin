# Remin — open source · help me make it better

**Remin** (rent + mining) is a small tool for people who host GPUs on [Vast.ai](https://vast.ai).
It watches your host PC, keeps the cards healthy, and lets you choose how hard they mine when no client is renting — from your iPhone.

I am a small host (one RTX 4090 and two RTX 3090). I built this for my own machines and now I am opening it up.

**Remin is free.** No price, no in-app purchases, no donations, nothing to unlock.

## I need your help

This works on my machines. I do not know yet if it works on yours. So:

- **It does not work for you?** Tell me what happened. I will fix it, or we find out together.
- **You found a bug?** Open an issue. A copy of the agent's `--once` output is usually enough.
- **You have an idea?** Open an issue too. Small ideas are welcome.
- **You run different hardware** (other cards, many GPUs, a data-centre rack, AMD)? That is exactly what I cannot test. Your report is worth a lot.
- **You can code?** Pull requests are welcome. Keep them small and say what you tested.
- **Want to make it universal?** Change it. Today it is built around NVIDIA cards on Ubuntu and one mining image. If you can make it work for any host, any card and any miner, that is the best help of all.

Open an issue here: **Issues → New issue**. There is a short form for bugs and one for ideas.

## What is in this repository

| Folder | What it is |
|---|---|
| `agent/` | The agent that runs on the host PC (Python 3, no extra packages) and its installer. |
| `ios/` | The iPhone app, **Remin Host** (SwiftUI, iOS 17+). |
| `PROMPT.md` | A description of the whole project, written so you can give it to an AI assistant and adapt Remin to your own setup. |

## What it does today

**Agent (on the host PC)**
- Reads every NVIDIA GPU: temperature, fan, power, and the power limits the card itself declares.
- Knows if the machine is **rented**, **mining** or **idle** (from the running containers).
- Mining modes are **temperature targets**, not fixed watts: `off`, `silent`, `medium`, `high`. Each machine finds its own power level.
- Rented: always the card's full default power. It never slows a client down.
- **Watch-only after install.** It changes nothing until you switch control on.
- Several PCs with the same pairing code find each other on the home network.

**iPhone app**
- Pair by scanning a QR code, opening a link, or typing the address.
- Three ways to connect: Vast account only (read-only), agent on the home network, or over Tailscale.
- Shows every card, its state, and the mode buttons (Off / Silent / Medium / High).
- A demo mode, so you can look around without a host PC.

## Honest status

| | Status |
|---|---|
| Reading GPUs and activity | Tested on real hardware: 1× RTX 4090, 2× RTX 3090 (Ubuntu). |
| Pairing by QR / link, several PCs with one code | Tested on real hardware. |
| Temperature-driven modes and the Off button | Tested **in simulation only** (`agent/sim_test.py`, 19 checks). Not yet run on a real card while mining. |
| Reading a Vast account from the app (API key) | Written, **not tested live**. |
| The installer's optional Tailscale step | **Not tested.** |
| AMD cards, more than 2 GPUs per machine, non-Ubuntu systems | **Never tried.** |
| Automatic price tuning, earnings history, notifications, widget | Not in this repository yet. |

## Install the agent (host PC, Ubuntu / Debian)

```bash
git clone https://github.com/remin-mv/remin
cd remin/agent
bash install.sh
```

The installer tells you exactly what it changes: one file in `/opt/remin`, one systemd service, and one sudoers file that allows **only** setting the NVIDIA power limit and `docker ps / stop / start` of Vast containers. Remove everything with `bash install.sh --uninstall`.

Try it without installing anything: `python3 remin_agent.py --once` prints what the agent sees and exits.

## Build the app (Mac with Xcode)

```bash
brew install xcodegen
cd ios
TEAM=<your Apple team id> xcodegen generate
open ReminHost.xcodeproj
```

Change the bundle identifier (`com.example.reminhost`) to your own before you run it on a phone.

## Safety

- **You use this at your own risk.** It changes GPU power limits and can stop and start containers. There is no warranty of any kind (see `LICENSE`).
- The agent listens only on private addresses (Tailscale first) and every change needs the pairing token.
- Your Vast API key, if you enter one, stays in the iPhone Keychain. It is never sent anywhere except to Vast.
- **Never post your API key, pairing link or pairing token in an issue.** Anyone who has them can read or control your machine. If you posted one by mistake, create a new one.

## Licence

MIT. In plain words: you may use it, copy it, change it and share it, for free, including in your own projects. The only conditions are that you keep the licence text with it, and that it comes with no warranty.
