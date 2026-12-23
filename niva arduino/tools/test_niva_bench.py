"""Off-target tests for niva_bench.py: a fake insole on a pseudo-terminal, a
frame printed by the real firmware header, and synthetic trials. They test the
software only; synthetic scores say nothing about people.
Run: uv run --with numpy --with pyserial python test_niva_bench.py"""
import builtins, os, pty, subprocess, tempfile, threading, time
from pathlib import Path

import numpy as np
import niva_bench as nb

HERE = Path(__file__).resolve().parent
FRAME = ('{"deviceTimestampMs":%d,"heel":%.2f,"inner":%.2f,"outer":%.2f,"toe":%.2f,"piezo":%.2f,"impact":%.2f,'
         '"pitch":%.2f,"roll":%.2f,"accZ":%.2f,"validity":"%s","sampleHz":100,"imuClipped":false,"contact":0,'
         '"events":[],"eventsDropped":0}\r\n')


class FakeInsole(threading.Thread):
    """Answers tare and status, streams 20 frames a second. `loads(t)` gives heel, inner, outer, toe, piezo."""
    def __init__(self, loads, fsr_hz=100):
        super().__init__(daemon=True)
        self.master, slave = pty.openpty()
        import tty
        tty.setraw(slave)
        self.port, self.loads, self.fsr_hz, self.valid = os.ttyname(slave), loads, fsr_hz, False
        self.t0 = time.monotonic()
        os.set_blocking(self.master, False)
        self.start()

    def run(self):
        out = lambda s: os.write(self.master, s.encode())
        while True:
            t = time.monotonic() - self.t0
            try:
                cmd = os.read(self.master, 100).decode()
            except OSError:
                cmd = ""
            try:
                if "tare" in cmd:
                    out("[TARE] Keep the insole unloaded until tare completes.\r\n")
                    self.valid = True
                    out("[TARE] Complete. Frames are now eligible for recording.\r\n")
                if "status" in cmd:
                    out("[RATE] ms=%d piezoSamples=%d fsrSamples=%d imuReads=%d imuFailures=0 overruns=0 burstUsLast=1 burstUsMax=1\r\n"
                        % (t * 1000, t * 700, t * self.fsr_hz, t * 100))
                h, i, o, toe, pz = self.loads(t)
                out(FRAME % (t * 1000, h, i, o, toe, pz, pz, 1, 2, 9.8, "valid" if self.valid else "uncalibrated"))
            except BlockingIOError:
                pass   # nobody is reading
            time.sleep(0.05)


def synth(rng, wobble, seconds=20):
    n, amp = int(seconds * 20), 1.0 if wobble else 0.25
    t = np.arange(n) * 50.0
    sway = lambda: amp * np.convolve(rng.normal(size=n + 9), np.ones(10) / 10, "valid")
    a, b, c = sway(), sway(), sway()
    load = 4000 * rng.uniform(0.6, 1.4)
    return np.c_[t + 1000, load * (.3 - .1 * a), load * (.2 + .1 * b), load * (.2 - .1 * b), load * (.3 + .1 * a),
                 np.zeros(n), 5 * a, 5 * c, 9.8 + 0 * t]


def write(folder, label, i, x):
    np.savetxt(folder / f"{label}-20270101-0000{i:02d}.csv", x, delimiter=",", header=",".join(nb.FIELDS), comments="")


def test_firmware_frame():
    """The parser reads what niva_frame.h really prints, and rejects an untared frame."""
    fw = HERE.parent
    src = ('#include "niva_frame.h"\nint main(){NivaFrameData d{};d.timestampMs=1234;d.valid=true;d.validityText="uncalibrated";'
           'd.fsr[0]=1.5f;d.fsr[3]=2000;d.piezo=7;d.pitch=-3;d.roll=4;d.accZ=9.8f;NivaContactQueue q;char b[1024];'
           'nivaBuildFrame(b,sizeof b,d,q);puts(b);d.valid=false;nivaBuildFrame(b,sizeof b,d,q);puts(b);}')
    with tempfile.TemporaryDirectory() as t:
        (Path(t) / "f.cpp").write_text(src)
        subprocess.run(["g++", "-std=gnu++17", f"-I{fw}/tests/stub", f"-I{fw}/niva_protected_steps", f"{t}/f.cpp", "-o", f"{t}/f"], check=True)
        good, bad = subprocess.run([f"{t}/f"], capture_output=True, text=True, check=True).stdout.splitlines()
    f = nb.parse_frame(good)
    assert f["deviceTimestampMs"] == 1234 and f["heel"] == 1.5 and f["toe"] == 2000 and f["roll"] == 4, f
    assert nb.parse_frame(bad) is None
    assert nb.parse_frame(good[:80]) is None and nb.parse_frame("[TARE] Complete") is None


def test_press_judgement():
    fr = lambda vals: [{"heel": float(v)} for v in vals]
    assert nb.judge_press(fr([0] * 20 + [2500] * 40 + [10] * 20), "heel")["ok"]
    assert not nb.judge_press(fr([0] * 20 + [400] * 40 + [10] * 20), "heel")["ok"]    # weak or dead
    assert not nb.judge_press(fr([0] * 20 + [2500] * 60), "heel")["ok"]              # stuck on
    assert not nb.judge_press([], "heel")["ok"]


def test_model():
    rng = np.random.default_rng(1)
    with tempfile.TemporaryDirectory() as t:
        t = Path(t)
        for i in range(8):
            write(t, "steady", i, synth(rng, False))
            write(t, "wobble", i, synth(rng, True))
        r = nb.main(["train", "--out", str(t)])
        assert r["steady_right"] == "8/8" and r["wobble_right"] == "8/8", r
        X, y, g, _ = nb.load_trials(t)
        assert len(np.unique(g)) == 16
        # Shuffled trial labels must fall to about chance; a leak between trials would not.
        acc = []
        for k in range(20):
            lab = rng.permutation([0, 1] * 8)
            p, truth = nb.cross_validate(X, lab[g], g)
            acc.append(((p >= .5) == truth).mean())
        assert np.mean(acc) < 0.6, np.mean(acc)
        # The load level must not matter: twice the weight, same features.
        x = synth(rng, True)[:nb.WIN]
        heavy = x.copy()
        heavy[:, 1:5] *= 2
        assert np.allclose(nb.features(x), nb.features(heavy))
        gap = x.copy()
        gap[20:, 0] += 500
        assert nb.window_ok(x) and not nb.window_ok(gap)
        (t / "few").mkdir()
        write(t / "few", "steady", 0, x)
        try:
            nb.main(["train", "--out", str(t / "few")])
            raise AssertionError("trained on one trial")
        except SystemExit as e:
            assert "Need at least" in str(e)


def test_check_and_record():
    """The whole guided check and one recording against the fake insole."""
    state = {"press": None, "t": 0}
    def loads(_t):
        v = dict.fromkeys(nb.SENSORS + ["piezo"], 5.0)
        if state["press"] and 1 < time.monotonic() - state["t"] < 3:
            for s in state["press"]:
                v[s] = 2000.0
        return [v[s] for s in nb.SENSORS + ["piezo"]]
    def fake_input(prompt=""):
        state["press"] = [s for s in nb.SENSORS + ["piezo"] if s.upper() in prompt and s != state.get("dead")]
        state["t"] = time.monotonic()
        return ""
    real, builtins.input = builtins.input, fake_input
    try:
        with tempfile.TemporaryDirectory() as t:
            assert nb.main(["check", "--port", FakeInsole(loads).port, "--out", t]) is True
            on = FakeInsole(lambda _t: (900, 500, 500, 900, 5))
            nb.main(["record", "steady", "--port", on.port, "--out", t, "--trials", "1", "--seconds", "4"])
            files = list(Path(t).glob("steady-*.csv"))
            assert len(files) == 1 and len(files[0].read_text().splitlines()) > 70
            assert "not loaded" in nb.trial_problem([dict.fromkeys(nb.FIELDS, 1.0)] * 400, 20)
            assert "frames arrived" in nb.trial_problem([], 20)
    finally:
        builtins.input = real


if __name__ == "__main__":
    import sys
    tests = [v for k, v in list(globals().items()) if k.startswith("test_") and (len(sys.argv) < 2 or sys.argv[1] in k)]
    for fn in tests:
        fn()
        print("ok", fn.__name__)
