# Review: narrated cut (3 Dec 2026)

**Check:** `npx hyperframes check --json` → ok (rerun after the X-ray fix and the bed change). Audio section 0 findings. Two warnings kept on purpose: the 3D canvas is full-bleed (`canvas_content_at_edge`) and the captions file holds all 21 captions (`timeline_track_too_dense`).

**Frames looked at** (`.hyperframes/artifacts/snapshots/68f4be6f…/contact-sheet.jpg`): 2, 5.5, 18.5, 47.5, 76.5, 88.9, 103.2, 111, 113.65 s.
- Title sits under the boards, no overlap; cap-01 waits until the title is gone (3.8 s).
- 18.5 s: pod underside with the spring pins while the voice says "four spring pins".
- 88.9 s: pod seated on the cradle 0.1 s after the spoken "clicks" (88.8 s); the click sound sits at 88.82 s.
- 103.2 s: cartridge seated in the X-ray dock, amber light on; voice "It clicks in" at 102.9 s.
- End card clear of the dock, holds 6 s.

**Captions vs voice:** captions carry the part numbers and dimensions; the voice says what each step does. They agree on every step; no caption contradicts its line.

**Found in the render, not in snapshots:** the first MP4 showed the X-ray shells (pod 74.7 s, dock 101.7 s) solid, hiding the boards. three.js r170 bakes `transparent` into the shader (`#define OPAQUE`) and does not recompile when it flips; snapshot loads each frame fresh, while a render worker plays the opaque steps first. Fix in `stage.html`: set `needsUpdate` when a shell's `transparent` flips. Re-rendered and checked frames 76.5 and 103.2 from the MP4 itself.

**Sound (measured):** render came out at −19.6 LUFS integrated; two-pass `loudnorm` to −16 LUFS, true peak −1.5 dB, picture copied untouched. The pod click is the strongest onset near 88.8 s (strength 0.97).
Voice vs music: with the bed at 0.16 the voice cleared it by only ~8 dB after the swell (music gaps −26.5 dB, speech windows −19 dB). Bed lowered to 0.11: gaps now −29.8 to −31.0 dB against −19.5 dB speech, 10 to 11 dB apart. Shells return to solid after X-ray (frames 82.5 and 111 s from the MP4).

**Not checked by eye:** the sound itself. The mix is measured (loudness, clip placement), not heard.

# Review: vertical cut for Instagram (3 Dec 2026)

**Check:** `npx hyperframes check --json` → ok on both projects after the last framing edits. The vertical cut adds one `outside_safe_zone` warning, and it is for TikTok's side margins only. The Instagram Reels clear band from the same check is y 269 to 1248 and x 65 to 1015. Captions sit at bottom 690 and left 72, and the camera view offset of 360 keeps the subject near y 600.

**Frames looked at, from the mail MP4 itself:** 0, 6, 12, 39, 77, 98.5 and 111 s. The first pass showed the 6 s overview and the 39 s dock board running under their caption boxes. Fixed with vertical-only camera changes: the overview target moved to y -8 with `dv 1.12`, and the dock-board view got `dv 1.3`. Both are now clear. At 39 s a strip edge shows at the bottom, below the captions, in the area Reels covers with its own UI.

**Snapshot-only glitch:** cap-20 was missing at 98.5 s in a snapshot but is present in the rendered MP4.

**Sound (measured):** −16.0 LUFS, peak −1.4 dBFS on both the master and the mail copy. Same mix as the landscape cut.

**Caption:** the first caption said "bare boards from PCBWay", which read as if the boards were already in hand. On 16 Dec it was corrected again: the boards were ordered and paid on 3 Dec (PCBWay), so the caption now says they are ordered and will be soldered by hand. ig-human: 78.4, PASS. The on-screen line "Three bare boards, hand-soldered from each BOM" stays: it is the assembly step, the same words as `PCBWAY-ORDER-2026-11.md`.
