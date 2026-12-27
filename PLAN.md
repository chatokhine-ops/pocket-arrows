# Next: two cameras (decided 2026-12-25)

After 1.4.0 is checked on the camera.

- iPhone: the camera in control fills the screen; the other one is a small live window (drag, hide).
  Tap it or swipe to swap. Camera 1's window is always left, camera 2's always right.
- No colored frame. Big number and name (chosen by the user); keys and arrows in the camera's color:
  1 blue, 2 orange. One vibration for camera 1, two for camera 2. Red dot while the other records.
- Everything (arrows, zoom, positions, exposure, record) works per camera; the other stays linked.
- iPad: both side by side, with an optional shared mode for zoom, exposure and record.
- MATCH: one key. Camera 1 is always the reference. Copies its color profile, white balance (K) and
  tint to camera 2 and turns auto white balance off on both. Usable mid-concert. Brightness is not
  copied; that is a separate key.
- Both cameras must be on one shared network. Not tested: there is no second Pocket 3 yet.

## Usability for concerts (2026-12-25)

- Positions carry a small picture of the shot, not only a number and name; two rows, no scrolling.
- One key per scene moves both cameras to their positions with zoom ("solo", "whole band").
- PREPARE on the window: the camera not in use moves to its next shot while the other one is watched.
- Battery, free card time and link of every camera always visible; warning at 20 % and 10 minutes.
- START ALL / STOP ALL; stopping needs a hold. Lock against stray touches while recording.
- Other bodies: Pocket 4 and 4 Pro, Nano, Action 6 (fixed: no arrows, only picture, exposure, record).
  Upstream recorded Pocket 4 Pro, Pocket 3 and Nano together; Action 6 is unchecked on hardware.

Layout for the iPhone held upright: drawn on 2026-12-26, waiting for remarks.
The other camera's window sits under the picture, never on it: camera 2 at the right, camera 1 at the left.

Power off from the phone (wanted 2026-12-26, waits for the command):
- Holding the record key keeps opening the shooting modes; after 5 s in all it asks "Turn the camera off?".
- Never while recording. No power command for the Pocket 3 is known; capture it from Mimo if Mimo has
  such a key. Never guess one.

Camera sounds from the phone (wanted 2026-12-26, waits for the command):
- One "Camera sounds" switch in the camera settings. No command is known for the Pocket 3; capture it
  from Mimo together with power off, if Mimo has them.

## Findings of the 1.5.1 test on the camera (26 Dec 2026), all taken into 1.5.2

Confirmed on the camera: positions, tools not overlapping upright, zoom hold and double tap, Manual exposure with the sun, double tap on an arrow, Resume Frame.

1. Waking the phone: the link survives the sleep (packets and status fresh at wake, three times out of three). iOS drops the decoder (-12903), the camera leaves two keyframe requests unanswered (4 s), then the endpoint is rebuilt; the picture is back 9 to 15 s after waking. Go to the endpoint rebuild at once on waking, and find out why it takes 5 to 10 s itself.
2. Resume Frame moved a camera the operator had carried elsewhere: offer the old framing only when the camera comes back centred, as after a restart.
3. SOUND: the camera answers 20 of the parameters 0 to 0xFF and none of them follows Sounds (Low / Mute / Low). Remove the row.
4. White balance (agreed with the operator). Auto shows the Kelvin the camera chose. AWB Lock stays and must hold exactly the colour of Auto. Custom opens with the values in force, automatic or locked, so the picture does not jump.
   Measured on the camera, same light: the lock set 4000 K and the white turned blue; 4500 K was still blue; 5000 K looked like Auto. So the Kelvin read from Auto (byte @5 of `cam_image_effect`) is about 1000 K low here. Tint is live in Auto (+9, later +8, untouched) and is carried over. One light only, by eye: log the raw bytes, and let the lock compare the picture's red to blue before and after and correct the Kelvin.
   How 1.5.2 does it: the Pocket 3 sends one keyframe per session, about 4 s after a new handshake that itself takes about 4 s. Off the screen the app renews the session out of sight, keeps the compressed pictures since that keyframe (95 s, then a new session), and replays them on the way back.
5. The wake-up fault (1) also happens after a visit to another app.
6. AUDIO: Spatial shows only when the connected camera can record it (agreed with the operator): not on the Pocket 3; keep it for the Pocket 4 family and any other model that has it.
7. AUDIO: neither Off nor On is lit for WIND. The camera's byte @2 of the audio settings is a value the app does not know, and it then shows nothing. All known On values carry bit 0x02 and Off (18) does not: read that bit, log the raw byte. Write only values seen from a camera.
8. AUDIO: VOCAL is a Pocket 4 and 4P function; the Pocket 3 does not answer parameter 0x4C. Show it, like Spatial, by camera model.
9. AUDIO: DIRECTION is not lit either, though the Pocket 3 has the function. Same source as WIND (7): either the answer to `0x02/0xA0` never arrives or its byte @2 is unknown. Log the answer first. Also, choosing a direction switches wind reduction on.
10. REC: a long press opens the same menu as the 4K 25P key. Take it off the REC key; the menu stays on the 4K 25P key (check first that MODE is reachable there). The long press stays free for the power-off question (5 s), once a command is found.
   For 7 and 9: after a tap WIND and DIRECTION do light up, so the exchange works; only the value the camera starts with is not understood.
   Power off, looked up again on 26 Dec 2026: the public Pocket 3 protocol notes (Kaze for DJI, Osmosis, lib-osmo-ble) list no power-off or sleep command. DJI's own `00/1A` sleep belongs to the Action cameras' R SDK, and the djibt study found the Pocket line outside it: do not send it. Agreed gesture: hold REC 5 s, then ask, never while recording. A sleeping camera, unlike one switched off, can be woken over Bluetooth (`00/2B`, `53/10`): check that the app does so.
   A real lead for power off: symbol names in DJI Mimo 2.12.1 (published by stagecam) call `53/10` UI_SERVICE_CONTROL with WAKE_UP=0, HIBERNATE=1, QUERY_STATE=2. This app already sends `53/10` with `00 00 00 00` (wake) to receiver 0x1C, so hibernate should read `01 00 00 00`. Nobody has reported it on a Pocket 3. The Action cameras' `00/1A` is another protocol: not that one. To be sent only if the operator agrees to THIS command: from the 5 s REC hold after the question, never while recording, once per yes, reply logged. Then check that the wake brings the camera back.
11. LOCK. It now blocks everything, arrows, zoom and positions included, and the sun looks live but does not react. Agreed: DISP stays usable under the lock; the sun moves under the lock only after a long press, and looks dimmed until then. Proposed: arrows, zoom, positions and REC stay usable too, only the settings are locked.
   Lock, still open: the operator has one camera on a fixed framing and one he zooms and turns. Offered: a full lock for the fixed one, a settings-only lock for the other. He has not decided.
12. The card display at the top left starts with the remaining recording TIME at every launch, not with the gigabytes. A tap still changes it for the session.
13. 4K 25P, NORMAL and VIDEO all open the same card. Only 4K 25P opens it, with everything in it (size, fps, colour, mode). NORMAL and VIDEO become plain small captions, not keys: on their side, one above the other to the right of 4K 25P, no taller than it; upright, both small under 4K 25P. They still show the colour and mode in force (Timelapse and so on).
   Lock for this build: it goes on blocking everything as the operator leaned to, apart from DISP and the sun after a long press.
14. PHOTO: with MODE on Photo the key takes no picture (reported by the operator). The code sends `0x02/0x01` `01` as intended for the Pocket 3; a log of one attempt is needed.
   Power off: on 26 Dec 2026 the operator agreed to a trial of the hibernate command `53/10` `01 00 00 00` on the terms above.
   A later log shows a photo taken (E1 05 acknowledged, then 02/01 01 acknowledged with 00): it works, but nothing on the screen said so. 1.5.2 says "Photo taken". The refusal below did not come again.
   The message was "camera rejected that value" (EE, bad parameter), not "wrong state" (D9): see from the log whether the mode SET (`E1 05`) or the shutter is refused.
15. REC feels slow: about 1 s to start, 1 to 3 s to stop. The command leaves when the finger lifts; the lamp changes only when the camera confirms. Show the press at once (lamp reacts and blinks until confirmed, never claims a recording that is not there), measure command to confirmation in the log, and remove what the app itself adds.
16. In Photo the key at the top right reads MODE. It must read PHOTO and still open the card (`MonitorOperatorVocabularySurface.status`, `LiveStatusChrome`: the `photo ? "MODE"` value). Photo at 14: the mode SET works on the camera, the shutter itself is refused.
   The same for every mode: after Hyperlapse, Low Light or Timelapse the operator upright sees only NORMAL (the colour) and takes it for the mode. The mode caption always shows the mode in force, first, in both orientations. Offered: show the colour only when it is not Normal.
17. The running time next to REC is there (seen by the operator), but small and uneven: seconds come late or in jumps and the digit flickers. Run it on the phone's own clock from the confirmed start, corrected to the camera's `recordElapsedSec` without jumping back, fixed-width digits. Make it the large figure of the status row and take the timecode (now the largest, 9:29:03) off the live screen; the camera's own timecode is untouched.
18. Media, Delete selected: the trash does nothing (reported by the operator). One selected file without a verified delete handle (`isDeletable`) disables the key for the whole selection, and the disabled key still looks red. Delete what can be deleted (`requestDelete(supportedSubset: true)`), say beforehand how many files stay and why, and dim the key when nothing can go. Never delete by an unverified handle. Confirm the cause on his card: does a single clip delete?

Still to check: the GIMBAL card, video export, the Hotspot set-up.

## Next build, from the 1.5.2 test on the camera (26 Dec 2026)

Confirmed on the camera: the picture is back at once after another app; the record key answers at once, the time runs large and even.

1. On its side: REC and the running time in the top middle of the screen, the figures as large as the time left on the card (16 pt). Written, in 1.5.6 yet.
2. White balance in a second light (Auto 2900 K, tint -2). The operator: AWB Lock gives the true color, keep it as it is; AUTO is the wrong one, it looks slightly pink. Checked 26 Dec 2026: Auto chosen on the camera's own screen is just as pink, so it is the camera's Auto and not our command. Nothing to change in Auto; AWB Lock is the way to the true color.
3. TINT does nothing on the Pocket 3: any choice, +40 too, returns to -2 and the picture does not change. The row is taken away for the Pocket 3 (written, not built yet).
4. Row names in the cards (CHANNEL, WIND, DIRECTION) had different sizes, the long ones were shrunk. Written, in 1.5.6 yet: one size for all.
5. Under the lock the sun did not answer to a long press: the screen refused every touch on the motion controls. Written, in 1.5.6 yet: each control keeps its own lock, the sun gets its long press.
6. The link (log of 26 Dec 2026, 14:04): the camera went on sending picture and telemetry but took none of our commands from 14:04:02, stopped the picture at 14:04:08, and the session renewed beside the old TCP 7001 was deaf from its first command; the next one, with a new TCP, worked. Probable cause: one command lost on the way, never sent again, holds up all later ones (group 2 of the telemetry is the camera's count of our commands; it never lags otherwise). 1.5.3: lost commands are sent again unchanged (`CommandResend`), TCP 7001 is renewed after a deaf session, log lines `link:` and `TCP 7001 ended`. To be proved by the next log.
7. After saving a file from Mimono the link dropped, and then it hung on Connecting. Not in that log; next log needed.
8. Joining the camera's Wi-Fi without Settings (1.5.4): a shortcut named like the network with "Join Wi-Fi" of the free app Actions, started by Mimono through `shortcuts://x-callback-url`, back through `mimono://`. iOS asks "Join?" each time. Apple's own way needs the paid account. To be proved on his phone.
   26 Dec 2026, 1.5.4 on his phone: the shortcut works, "Actions wants to join" appears, Join connects.
9. No tap on Connect either (1.5.5): the camera used last connects by itself on opening Mimono, once per opening.
10. After Save to Photos and a visit to Photos the link showed Reconnecting, "Waiting for a new live picture" (1.5.4). In the code: leaving the app from Media kept no picture and renewed nothing. 1.5.5: it does, unless a list is read or a file copied. His case not proved by a log yet.
11. Upright, the time left on the card did not fit beside the Wi-Fi signal pill (icon and bars; he took it for Wi-Fi and Bluetooth). 1.5.5, as he asked: one sign, four rising white steps, the missing ones dim.
12. EXPOSURE card: with Angle chosen no angle was lit, and "Speed 1/50" beside SHUTTER 1/50 only confused. Written, in 1.5.6 (after 1.5.5): the SHOW row and the angle are gone, SHUTTER 1/N stays.
13. The sun in Manual: he agreed. Written, in 1.5.6 (after 1.5.5): the scale is the ISO, the sun moves only under his finger, a small arrow beside the scale is the camera's meter (the ISO at which it would read 0), its number under the scale. He wants it ergonomic and well designed: look at it on the phone with him.
14. Power off from the phone: tried once with his yes on 26 Dec 2026 (`53/10` `01 00 00 00` over Bluetooth): the Pocket 3 stayed on. No public source knows a working command. Written, in 1.5.6 (after 1.5.5): the command and the 5 s hold are removed. Nothing more is to be tried without a proven command. If one is found: a hold of 3 s, not 5 (his wish).
15. A key that turns the camera's own screen off (his wish, 26 Dec 2026): no proven command for the Pocket 3 (stagecam issue 79). Meanwhile the camera's own setting "Scrn Off When Rec" 3 s. Add the key once a command is proven.
16. 1.5.4, 26 Dec 2026 18:35: Mimono drops again when he goes to another app. Suspects, in this order, to be read from the next log: the phone leaves the camera's Wi-Fi for the home one (it was seen on the home network once that day; a network joined by Actions may also end with Actions), or the silent sound that keeps the app awake is stopped by another app's sound. Written, in 1.5.6: the sound is watched every second and restarted, with `background:` log lines.
17. AWB Lock on a white sheet: pink for a moment, then a little cooler than Auto (1.5.4, 27 Dec 2026). The log of 26 Dec shows why: one ratio for all lights started with a wrong Kelvin, and an error of 1.5 codes made a jump of 400 K. 1.5.6: a start per light (`AutoKelvinTable`), steps by mireds, the closest setting stays, five pictures averaged. The camera's step of 100 K and the missing tint leave a small rest; `pink=` in the log shows it.
18. The camera's screen stays on with Mimono connected and nothing recorded (two minutes, 27 Dec 2026). A user on the DJI forum reports the same with Mimo, so it is the camera's way with a phone connected.
19. Log of 1.5.6 (27 Dec 2026, 16:53-16:58): connects by itself; lost commands were sent again twice and taken; AWB Lock ends within 0.1-2.5 codes on blue against red. What is left is pink: Auto is 5.5-6.5 codes pinker than any Custom, the camera has no setting for it, and he finds the locked color the right one. AWB Lock stays as it is.
20. The drop in other apps, found in the same log: he left after 190 s, the kept pictures were already dropped (limit 95 s), and the session renewed out of sight got parameter sets but no keyframe in 12 s. He saw it again on the way back from Photos. Waiting for the camera's keyframe was the wrong place. 1.5.7 needs none: the last decoded picture is written as a raw H.264 keyframe (`AvcPictureSeed`), the camera's pictures are counted from it, and those that came while the app was away (up to four minutes) follow. Checked on eight kinds of stream: seven bit for bit the same, only a stream with several reference pictures differs. Later than four minutes the session is renewed after 10 s of silence. Log lines: `decoder: goes on from its last picture`, `decoder: picture ... sps= pps=`, `decoder: keyframe`. To be proved on his camera.
21. The sun did not answer under the lock: `readOnly` is the session's own lock, so the motion controls took no touch at all. 1.5.7.
22. Clips over 4 GB showed no size: the camera gives 0 in the short field and the size in a 64-bit one. 1.5.7.
23. Every card's name is larger (14 pt) than the names of its rows (9 pt). His wish, 1.5.7.
24. Confirmed by him on 1.5.6: the sun stands still in Manual and the arrow moves, time left fits, one white link sign with four steps, REC top middle in landscape, one SHUTTER row with 1/50 lit, no TINT row, row names of one size.
25. Settings, Link: "Connected via" says Camera Wi-Fi, Shared Wi-Fi or iPhone Hotspot in large type, with the network's name; the panel on every settings tab says it too. His wish, 1.5.7. His rule: the link must not drop with either, in another app, with the window closed or the phone asleep.
26. The iPhone Hotspot setup connected his camera for the first time (1.5.6), after Maximize Compatibility; a short exit from Mimono still ends in reconnecting there.
27. The real cause of most "reconnecting" (log of 1.5.6, 27 Dec, 17:13:20 and 17:13:41, iPhone Hotspot): one picture lost on the way. The app then threw away every following picture and waited for a keyframe, which the camera does not send on request; the packets kept coming all the time (25 pictures a second received, 25 dropped). 1.5.7: an H.264 picture goes on after a loss (`AvcNumbering`), on the screen, off it and in the replay. Checked on seven kinds of stream with five lost pictures each: no decoder error. A trace of the loss may stay until the picture there changes; to be judged on his camera. Log line: `decoder: a lost picture, goes on`.
28. STANDING RULE from him (27 Dec): the app stays light. At every version remove code left over from earlier ones that no longer does anything, and commands to the camera that are not needed. First list, once 1.5.7 is proved on his camera: the keyframe list kept on the screen (up to 64 MB, doubled by the last picture), the renewal off the screen with its 10 s of silence, the once-a-second flip question (`0x02/0x8E`), log lines every second, screens of other camera brands that this app never opens.
From now on collect changes and build when he says so.
Export to Photos works: confirmed 26 Dec 2026.
WIND and DIRECTION lit at once: confirmed 26 Dec 2026.
Photo confirmed ("Photo taken").
