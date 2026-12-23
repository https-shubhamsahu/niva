"""Retime the film to the narration. Reads vo_lines.json (from make_vo.py) and rewrites, in place:
stage BEATS + DURATION, caption and title clip times, root/host durations, and the audio block in index.html.
Run after any change to the narration:  python3 make_vo.py && python3 build_timeline.py"""
import json, re

VO = {v["id"]: v for v in json.load(open("vo_lines.json"))}
LEAD, TAIL, MIN_SEG = 0.35, 0.45, 1.6
TR = 1.2  # stage transition seconds (stage.html TR)


def word_at(vid, word):
    """Rough time of `word` inside a line: its character position times the line's length."""
    v = VO[vid]; i = v["text"].find(word)
    return v["duration"] * i / len(v["text"])


# "clicks" measured with ffmpeg silencedetect: v18 "until it clicks." ends 0.85 s; v21 "It clicks in," runs 1.94-2.69 s
CLICK_WORD = {"v18": 0.55, "v21": 2.15}

# One segment per narration line: beats as (offset after the voice starts, beat), caption id, overrides.
SEGS = [
    ("v01", [(-0.8, dict(ch="boards", step=0, push=1.9))], "cap-01", dict(lead=0.8, cap_from=3.8)),  # caption waits for the title
    ("v02", [(0, dict(ch="boards", step=1))], "cap-02", {}),
    ("v03", [(0, dict(ch="boards", step=2))], "cap-03", {}),
    ("v04", [(0, dict(ch="boards", step=3))], "cap-04", {}),
    ("v05", [(0, dict(ch="boards", step=4))], "cap-05", {}),
    ("v06", [(0, dict(ch="boards", step=5))], "cap-06", {}),
    ("v07", [(-LEAD, dict(ch="cart", step=0))], "cap-07", {}),
    ("v08", [(0, dict(ch="cart", step=1))], "cap-08", {}),
    ("v09", [(0, dict(ch="cart", step=2))], "cap-09", {}),
    ("v10", [(0, dict(ch="cart", step=3))], "cap-10", {}),
    ("v11", [(0.3, dict(ch="cart", step=4))], "cap-11", {}),
    ("v12", [(-LEAD, dict(ch="pod", step=0))], "cap-12", {}),
    ("v13", [(0, dict(ch="pod", step=1))], "cap-13", {}),
    ("v14", [(0, dict(ch="pod", step=2)), (word_at("v14", "the light"), dict(ch="pod", step=3))], "cap-14", {}),
    ("v15", [(0, dict(ch="pod", step=4, xray=True))], "cap-15", {}),
    ("v16", [(0, dict(ch="pod", step=5))], "cap-16", {}),
    ("v17", [(0, dict(ch="pod", step=6))], "cap-17", dict(tail=0.2)),
    # the slide lands (TR later) on the word "clicks"
    ("v18", [(CLICK_WORD["v18"] - TR, dict(ch="pod", step=7, click="pod"))], "cap-18", dict(lead=0.15)),
    ("v19", [(-LEAD, dict(ch="dock", step=0))], "cap-19", {}),
    ("v20", [(0, dict(ch="dock", step=1)), (1.3, dict(ch="dock", step=2))], "cap-20", {}),
    ("v21", [(CLICK_WORD["v21"] - TR, dict(ch="dock", step=3, xray=True, led=True, click="dock"))], "cap-21", {}),
    ("v22", [(0, dict(ch="dock", step=3, led=True, v=dict(t=[32, 31, 40], vt=[32, 31, -4], d=250, dir=[0.75, 1, 0.95])))], "titles-end", dict(tail=2.2)),
]

t, beats, caps, vo_tags, clicks = 0.0, [], {}, [], {}
for vid, bl, cap, o in SEGS:
    lead, tail, dur = o.get("lead", LEAD), o.get("tail", TAIL), VO[vid]["duration"]
    seg = max(MIN_SEG, lead + dur + tail)
    vo_start = t + lead
    for off, b in bl:
        bt = round(max(0.0, vo_start + off), 2)  # may start in the previous line's tail
        if beats and bt <= beats[-1]["t"] + TR: bt = round(beats[-1]["t"] + TR + 0.05, 2)
        b = dict(b, t=bt)
        if "click" in b: clicks[b.pop("click")] = round(bt + TR + 0.02, 2)
        beats.append(b)
    cs = o.get("cap_from", t + 0.25)
    caps[cap] = (round(cs, 2), round(t + seg - 0.1 - cs, 2))
    vo_tags.append(f'      <audio id="vo-{vid}" src="{VO[vid]["path"]}" data-start="{vo_start:.2f}" data-duration="{dur:.2f}" data-volume="1" data-track-index="3"></audio>')
    t += seg
TOTAL = round(t, 2)
beats.append(dict(ch="dock", step=3, t=round(TOTAL + 1, 2)))
caps["titles-end"] = (caps["titles-end"][0], round(TOTAL - caps["titles-end"][0], 2))

# music: the bed's swell (60.0 s into bed.mp3) lands on the pod chapter cut
pod_cut = next(b["t"] for b in beats if b["ch"] == "pod")
bgm_start = round(max(0.0, pod_cut - 60.0), 2)
bgm_media = round(max(0.0, 60.0 - pod_cut), 2)
audio = [f'      <!-- music bed under the voice; its swell at 60.0 s lands on the pod chapter cut ({pod_cut} s) -->',
         f'      <audio id="bgm" src="assets/bgm/bed.mp3" data-start="{bgm_start}" data-duration="{round(TOTAL - bgm_start, 2)}" data-media-start="{bgm_media}" data-volume="0.11" data-fade-in="1.0" data-fade-out="3.0" data-track-index="5"></audio>',
         '      <!-- narration (ElevenLabs "River"), one clip per step -->', *vo_tags,
         '      <!-- latch clicks when the pod seats on the cradle and the cartridge seats in the dock -->',
         f'      <audio id="sfx-pod-latch" src="assets/sfx/click.mp3" data-start="{clicks["pod"]}" data-duration="0.36" data-volume="1.2" data-track-index="4"></audio>',
         f'      <audio id="sfx-dock-latch" src="assets/sfx/click-soft.mp3" data-start="{clicks["dock"]}" data-duration="0.36" data-volume="1.2" data-track-index="4"></audio>']


def sub(path, fn):
    s = open(path).read(); n = fn(s); open(path, "w").write(n)


js = lambda b: "{ " + ", ".join(f"{k}: {json.dumps(v)}" for k, v in b.items()) + " }"
sub("compositions/stage.html", lambda s: re.sub(r"/\*BEATS:BEGIN\*/.*?/\*BEATS:END\*/",
    "/*BEATS:BEGIN*/\n    const BEATS = [\n" + "".join(f"      {js(b)},\n" for b in beats) + "    ];\n    /*BEATS:END*/", s, flags=re.S))
sub("compositions/stage.html", lambda s: re.sub(r"const DURATION = [\d.]+; /\*DURATION\*/", f"const DURATION = {TOTAL}; /*DURATION*/", s))
for f in ("compositions/captions.html", "compositions/titles.html"):
    def fix(s):
        for cid, (st, du) in caps.items():
            s = re.sub(rf'(id="{cid}"[^>]*?data-start=")[\d.]+(" data-duration=")[\d.]+(")', rf"\g<1>{st}\g<2>{du}\g<3>", s)
        return s
    sub(f, fix)
sub("index.html", lambda s: re.sub(r'data-duration="[\d.]+"', f'data-duration="{TOTAL}"', s.split("<!--AUDIO:BEGIN-->")[0]) +
    "<!--AUDIO:BEGIN-->\n" + "\n".join(audio) + "\n      <!--AUDIO:END-->" + s.split("<!--AUDIO:END-->")[1])
# vertical cut: same root, 1080x1920, <html data-orient="v"> (compositions read it); shares compositions/assets/lib by symlink
import os
if os.path.isdir("../assembly-video-vertical"):
    # the renderer serves only real files inside a project: assets/ there is a hard-linked copy, refreshed here
    import shutil, subprocess
    va = "../assembly-video-vertical/assets"
    if os.path.islink(va): os.unlink(va)
    elif os.path.isdir(va): shutil.rmtree(va)
    subprocess.run(["cp", "-al", "assets", va], check=True)
    v = open("index.html").read()
    for x, y in [('<html lang="en">', '<html lang="en" data-orient="v">'), ("width=1920, height=1080", "width=1080, height=1920"),
                 ("width: 1920px; height: 1080px", "width: 1080px; height: 1920px"), ('data-width="1920" data-height="1080"', 'data-width="1080" data-height="1920"')]:
        assert x in v, x
        v = v.replace(x, y)
    open("../assembly-video-vertical/index.html", "w").write(v)
json.dump(dict(total=TOTAL, beats=beats, captions=caps, clicks=clicks, pod_cut=pod_cut), open("timeline.json", "w"), indent=1)
print(f"total {TOTAL}s · pod cut {pod_cut}s · clicks {clicks} · beats {len(beats)}")
