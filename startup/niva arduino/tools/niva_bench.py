#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "pyserial"]
# ///
"""Niva insole bench tool: check the insole, record one-leg stands, train a
steady / wobbling model, and show it live. Needs the niva_hardware sketch
(20 frames a second as JSON over USB serial).

  uv run niva_bench.py check                       guided test of all five sensors
  uv run niva_bench.py record --trials 5           5 steady and 5 wobble, taking turns; run it twice or more
  uv run niva_bench.py train                       cross-validated by trial and by session
  uv run niva_bench.py live                        the trained model on the live insole

This is a prototype measurement, not a medical or fall-risk assessment.
Recordings are personal data: they are kept outside the repository.
"""
import argparse, csv, json, re, sys, time
from pathlib import Path

import numpy as np

HOME = Path.home() / "Documents" / "niva-recordings"
FIELDS = ["deviceTimestampMs", "heel", "inner", "outer", "toe", "piezo", "pitch", "roll", "accZ"]
SENSORS = FIELDS[1:5]
LABELS = ["steady", "wobble"]
USB_UART = {0x10C4, 0x1A86, 0x0403}   # CP210x, CH340, FTDI: what ESP32 DevKits use. Never a phone or tablet.
PRESS_MIN = 1000      # firm thumb press above the tare (step 0 of the build note; worked out, not measured)
RELEASE_MAX = 150     # design choice
OTHERS_MAX = 300      # design choice: a pressed sensor must not drag its neighbours up (bridged wires)
TAP_MIN = 100         # design choice
TAPS = 3
LOADED_MIN = 300      # design choice: summed load above this means the foot is on the insole
WIN, HOP = 40, 10     # 2 s windows, one every 0.5 s, at 20 frames a second
MAX_GAP_MS = 150      # a window with a longer hole in it is thrown away
TRIM = 20             # frames dropped at each end of a trial: stepping on and off
MIN_TRIALS = 5
SAFETY = """Before you stand on it:
  - tape the cable along your leg so you cannot step on it or trip
  - the insole must lie flat inside a shoe, not loose on the floor
  - stand between a wall and a chair, with someone beside you
  - do not do this if you are dizzy, injured, or have a balance or foot problem"""


# ---------------------------------------------------------------- insole ---
def find_port():
    from serial.tools import list_ports
    ports = [p for p in list_ports.comports() if p.vid in USB_UART]
    if len(ports) != 1:
        sys.exit(f"Found {len(ports)} ESP32 USB ports, need exactly 1. Plug in the insole, or pass --port.")
    return ports[0].device


class Insole:
    def __init__(self, port):
        import serial
        self.s = serial.Serial(port or find_port(), 115200, timeout=0.2)
        self.buf = b""

    def send(self, cmd):
        self.s.write((cmd + "\n").encode())

    def lines(self, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            self.buf += self.s.read(self.s.in_waiting or 1)
            while b"\n" in self.buf:
                raw, self.buf = self.buf.split(b"\n", 1)
                yield raw.decode("utf-8", "replace").strip()

    def frames(self, seconds):
        for line in self.lines(seconds):
            f = parse_frame(line)
            if f:
                yield f

    def flush(self):
        self.s.reset_input_buffer()
        self.buf = b""

    def wait_ready(self):
        """Opening the port can reset the board, and joining Wi-Fi can take 12 s."""
        for line in self.lines(25):
            if line.startswith("{") and line.endswith("}"):
                return
        sys.exit("No data from the insole. Is the niva_hardware sketch flashed?")

    def tare(self):
        self.wait_ready()
        print("Tare: nothing on the insole for 3 seconds...")
        self.flush()
        self.send("tare")
        for line in self.lines(6):
            if line.startswith("[TARE] Complete"):
                return
        sys.exit("The insole did not finish its tare. Is the niva_hardware sketch flashed?")

    def counters(self):
        self.send("status")
        for line in self.lines(3):
            if line.startswith("[RATE]"):
                return {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", line)}
        sys.exit("No reply to 'status'. Is the niva_hardware sketch flashed?")


def parse_frame(line):
    """A valid telemetry frame as a dict of floats, else None."""
    if not line.startswith("{"):
        return None
    try:
        d = json.loads(line)
        if d.get("validity") != "valid":
            return None
        return {k: float(d[k]) for k in FIELDS}
    except (ValueError, KeyError, TypeError):
        return None   # a line cut in half when the port opened


# ----------------------------------------------------------------- check ---
def check(a):
    dev = Insole(a.port)
    dev.tare()
    results = {}

    print("Measuring the sample rates for 10 seconds...")
    c0 = dev.counters()
    list(dev.lines(10))
    c1 = dev.counters()
    dt = (c1["ms"] - c0["ms"]) / 1000
    for key, want in (("fsrSamples", 100), ("imuReads", 100), ("piezoSamples", 900)):
        hz = (c1[key] - c0[key]) / dt
        # Piezo: 500 a second from the 2 ms tick, plus 4 inside each of the 100 FSR bursts.
        ok = hz >= 0.95 * want
        results[key] = {"hz": round(hz, 1), "ok": ok}

    for name in SENSORS:
        input(f"Press Enter, then press {name.upper()} firmly with your thumb and let go. ")
        dev.flush()
        fr = list(dev.frames(6))
        results[name] = judge_press(fr, name)
        print("  ", results[name])
    input("Press Enter, then tap the PIEZO disc under the heel three times. ")
    dev.flush()
    fr = list(dev.frames(6))
    results["piezo"] = judge_taps(fr)

    a.out.mkdir(parents=True, exist_ok=True)
    path = a.out / time.strftime("check-%Y%m%d-%H%M%S.json")
    path.write_text(json.dumps(results, indent=1))
    print()
    for k, r in results.items():
        print(f"  {'PASS' if r['ok'] else 'FAIL'}  {k:13s} " + "  ".join(f"{x}={y}" for x, y in r.items() if x != "ok"))
    print(f"\nSaved {path}")
    return all(r["ok"] for r in results.values())


def judge_press(frames, name):
    if not frames:
        return {"peak": 0, "released_to": 0, "others": 0, "ok": False}
    v = np.array([f[name] for f in frames])
    end = float(np.median(v[-10:]))
    others = max(f[s] for f in frames for s in SENSORS if s != name)
    return {"peak": round(float(v.max())), "released_to": round(end), "others": round(others),
            "ok": bool(v.max() >= PRESS_MIN and end <= RELEASE_MAX and others <= OTHERS_MAX)}


def judge_taps(frames):
    v = np.array([f["piezo"] for f in frames] or [0.0])
    rest = float(np.median(v))
    high = v - rest >= TAP_MIN
    taps = int(np.sum(high[1:] & ~high[:-1]))
    return {"peak": round(float(v.max())), "rest": round(rest), "taps": taps, "ok": taps >= TAPS}


# ---------------------------------------------------------------- record ---
def record(a):
    dev = Insole(a.port)
    a.out.mkdir(parents=True, exist_ok=True)
    print(SAFETY)
    print("Steady: stand on one leg as still as you can. Wobble: sway on purpose, keeping that foot down.")
    input("Take your foot off the insole and press Enter to tare. ")
    dev.tare()
    # Both labels are recorded in turn under one tare. Otherwise the model could
    # learn which session a trial came from instead of how the person stood.
    session = time.strftime("%Y%m%d%H%M%S")
    done = 0
    while done < 2 * a.trials:
        label = LABELS[done % 2]
        input(f"\n{label.upper()} {done // 2 + 1}/{a.trials}: press Enter, then stand on the insole leg. ")
        for n in (5, 4, 3, 2, 1):
            print(n, end=" ", flush=True)
            time.sleep(1)
        print("GO")
        dev.flush()
        rows = list(dev.frames(a.seconds))
        problem = trial_problem(rows, a.seconds)
        if problem:
            print(f"  Not saved: {problem}. Repeat this one.")
            continue
        path = a.out / f"{label}-{session}-{done // 2 + 1:02d}.csv"
        with open(path, "w", newline="") as fh:
            w = csv.DictWriter(fh, FIELDS)
            w.writeheader()
            w.writerows(rows)
        done += 1
        print(f"  Saved {path.name}, {len(rows)} frames. Rest.")


def trial_problem(rows, seconds):
    if len(rows) < 0.9 * 20 * seconds:
        return f"only {len(rows)} frames arrived, expected about {20 * seconds:.0f}"
    load = np.array([sum(r[s] for s in SENSORS) for r in rows])
    if np.mean(load < LOADED_MIN) > 0.1:
        return "the foot was off the insole for more than a tenth of the time"
    return None


# ----------------------------------------------------------------- model ---
FEATURES = ["load_cv", "fore_aft_sd", "fore_aft_speed", "side_sd", "side_speed",
            "pitch_sd", "pitch_speed", "roll_sd", "roll_speed"]


def features(x):
    """x: frames by FIELDS. Only variation relative to the load is used, so body
    weight cancels. A bad tare does not: it shifts every ratio a little, which
    is why both labels are recorded under the same tare."""
    heel, inner, outer, toe = (x[:, i] for i in range(1, 5))
    load = np.maximum(heel + inner + outer + toe, 1.0)
    fore = (toe - heel) / load
    side = (inner - outer) / load
    pitch, roll = x[:, 6], np.rad2deg(np.unwrap(np.deg2rad(x[:, 7])))
    out = [load.std() / load.mean()]
    for v in (fore, side, pitch, roll):
        out += [v.std(), np.abs(np.diff(v)).mean()]
    return np.array(out)


def window_ok(x):
    """No missing frames, and the foot on the insole throughout: near zero load the ratios explode."""
    dt = np.diff(x[:, 0])
    return dt.max() <= MAX_GAP_MS and dt.min() > 0 and x[:, 1:5].sum(1).min() >= LOADED_MIN


def load_trials(folder):
    X, y, g, names = [], [], [], []
    for path in sorted(p for lab in LABELS for p in folder.glob(f"{lab}-*.csv")):
        d = np.genfromtxt(path, delimiter=",", skip_header=1, ndmin=2)[TRIM:-TRIM]
        rows = [features(d[i:i + WIN]) for i in range(0, len(d) - WIN + 1, HOP) if window_ok(d[i:i + WIN])]
        if not rows:
            print(f"  skipped {path.name}: no usable window")
            continue
        X += rows
        y += [LABELS.index(path.name.split("-")[0])] * len(rows)
        g += [len(names)] * len(rows)
        names.append(path.name)
    return np.array(X), np.array(y), np.array(g), names


def fit(X, y, l2=1.0, steps=30):
    """Logistic regression by Newton's method, classes weighted equally."""
    mu, sd = X.mean(0), X.std(0) + 1e-9
    Z = np.c_[np.ones(len(X)), (X - mu) / sd]
    cw = np.where(y == 1, 0.5 / max(y.mean(), 1e-9), 0.5 / max(1 - y.mean(), 1e-9))
    w, reg = np.zeros(Z.shape[1]), np.r_[0, np.full(X.shape[1], l2)]
    for _ in range(steps):
        p = sigmoid(Z @ w)
        H = (Z * (cw * p * (1 - p))[:, None]).T @ Z + np.diag(reg + 1e-9)
        w -= np.linalg.solve(H, Z.T @ (cw * (p - y)) + reg * w)
    return {"mean": mu.tolist(), "sd": sd.tolist(), "w": w.tolist()}


def sigmoid(t):
    return 1 / (1 + np.exp(-np.clip(t, -30, 30)))


def predict(m, X):
    return sigmoid(m["w"][0] + ((np.atleast_2d(X) - m["mean"]) / m["sd"]) @ np.array(m["w"][1:]))


def cross_validate(X, y, g, cols=None, fold=None):
    """Leave one group out: no window of the tested group is ever trained on."""
    X = X if cols is None else X[:, cols]
    probs, truth = [], []
    fold = g if fold is None else fold
    where = []
    for t in np.unique(fold):
        test = fold == t
        p = predict(fit(X[~test], y[~test]), X[test])
        for trial in np.unique(g[test]):   # one averaged probability per trial
            probs.append(float(p[g[test] == trial].mean()))
            truth.append(int(y[g == trial][0]))
            where.append(trial)
    order = np.argsort(where)
    return np.array(probs)[order], np.array(truth)[order]


def train(a):
    X, y, g, names = load_trials(a.out)
    counts = [sum(n.startswith(l) for n in names) for l in LABELS]
    if min(counts) < MIN_TRIALS:
        sys.exit(f"Have {counts[0]} steady and {counts[1]} wobble trials. Need at least {MIN_TRIALS} of each.")
    p, truth = cross_validate(X, y, g)
    sessions = np.array([n.split("-")[1] for n in names])
    n_sessions = len(set(sessions))
    by_session = "not tested: record on at least 2 occasions"
    if n_sessions >= 2:
        ps, ts = cross_validate(X, y, g, fold=sessions[g])
        by_session = f"{int(((ps >= 0.5) == ts).sum())}/{len(ts)}"
    base = cross_validate(X, y, g, [FEATURES.index("roll_sd")])[0]
    hit = (p >= 0.5) == truth
    report = {
        "trials": dict(zip(LABELS, counts)), "windows": len(y),
        "sessions": n_sessions,
        "right_on_an_unseen_session": by_session,
        "steady_right": f"{int(hit[truth == 0].sum())}/{counts[0]}",
        "wobble_right": f"{int(hit[truth == 1].sum())}/{counts[1]}",
        "one_feature_baseline_right": f"{int(((base >= 0.5) == truth).sum())}/{len(truth)}",
        "wrong_trials": [n for n, h in zip(names, hit) if not h],
        "limits": "Acted wobbles by the people recorded. Quote right_on_an_unseen_session. Says nothing about other people or real falls.",
    }
    model = fit(X, y) | {"features": FEATURES, "report": report}
    (a.out / "model.json").write_text(json.dumps(model, indent=1))
    print(json.dumps(report, indent=1))
    print(f"\nSaved {a.out / 'model.json'}")
    return report


def live(a):
    path = a.out / "model.json"
    if not path.exists():
        sys.exit("No model yet. Record trials, then run: train")
    m = json.loads(path.read_text())
    dev = Insole(a.port)
    print(SAFETY)
    input("Take your foot off the insole and press Enter to tare. ")
    dev.tare()
    print("Stand on the insole. Ctrl+C stops. This shows likeness to the recorded wobbles, not fall risk.")
    buf, n = [], 0
    try:
        for f in dev.frames(a.seconds):
            buf = (buf + [[f[k] for k in FIELDS]])[-WIN:]
            n += 1
            if n % 5:
                continue
            x = np.array(buf)
            if x[-5:, 1:5].sum(1).mean() < LOADED_MIN:
                text = "NO FOOT"
            elif len(buf) < WIN or not window_ok(x):
                text = "..."
            else:
                prob = float(predict(m, features(x))[0])
                text = f"{'WOBBLING' if prob >= 0.5 else 'STEADY'}  {prob:4.0%} " + "#" * round(prob * 30)
            print("\r" + text.ljust(60), end="", flush=True)
    except KeyboardInterrupt:
        pass
    print()


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["check", "record", "train", "live"])
    p.add_argument("--port")
    p.add_argument("--out", type=Path, default=HOME)
    p.add_argument("--trials", type=int, default=5)
    p.add_argument("--seconds", type=float)
    a = p.parse_args(argv)
    if a.seconds is None:
        a.seconds = 20 if a.command == "record" else 86400
    return globals()[a.command](a)


if __name__ == "__main__":
    sys.exit(1 if main() is False else 0)
