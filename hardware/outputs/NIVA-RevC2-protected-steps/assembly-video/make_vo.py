# Narration: one ElevenLabs request per line ("River" voice), saved to assets/vo/<id>.mp3, durations to vo_lines.json.
import json, os, subprocess, urllib.request
VOICE, MODEL = "SAz9YHcvj6GT2YYXdXww", "eleven_multilingual_v2"
LINES = json.load(open("vo_request.json"))["lines"]
FIX = {"revision C point two": "Rev C point two", "E S P thirty-two C three": "ESP32-C3", "A D C": "ADC", "U S B C": "USB-C"}
out = []
for ln in LINES:
    text = ln["text"]
    for a, b in FIX.items(): text = text.replace(a, b)
    path = f"assets/vo/{ln['id']}.mp3"
    if not os.path.exists(path):
        req = urllib.request.Request(f"https://api.elevenlabs.io/v1/text-to-speech/{VOICE}?output_format=mp3_44100_128",
            data=json.dumps({"text": text, "model_id": MODEL, "voice_settings": {"stability": 0.55, "similarity_boost": 0.75}}).encode(),
            headers={"xi-api-key": os.environ["ELEVENLABS_API_KEY"], "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=60) as r: open(path, "wb").write(r.read())
    d = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path]))
    out.append({"id": ln["id"], "text": text, "path": path, "duration": round(d, 3)})
    print(ln["id"], round(d, 2), text[:60])
json.dump(out, open("vo_lines.json", "w"), indent=1)
print("total", round(sum(o["duration"] for o in out), 1))
