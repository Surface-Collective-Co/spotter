# How it works (technical notes)

## Marshall cameras
- VISCA over IP: UDP 52381, Sony-style 8-byte header (type 0x0100 command, 0x0110 inquiry,
  0x0111 reply, 0x0200 control; 0x01 control payload resets the sequence). Address 0x81, replies 0x90.
  Pan/tilt speed 0x01–0x18. Pan ±0x6A40, tilt −0x12C0…0x3840 (160 units per degree), zoom 0…0x4000.
  Source: Marshall CV630-IP RS-232 command set (sections 16–17) and CV625 command set.
- Video, CV630-IP family: `rtsp://IP:8554/hevc` (4K H.265), `:8557/h264` (1080p), `:8556/h264`
  (360p). Default login admin / 9999, default IP 192.168.100.100.
- Video, CV605 family: `rtsp://IP:554/live/av0` and `/live/av1`. Default login admin / admin.
- Spotter prefers the 1080p H.264 stream: plenty for detection, cheap to decode.

## Other makes
`CameraMake` holds what differs: control port, message style, position units, video paths, factory
logins. Everything above the driver (saved shots, Moves, the room survey, the joystick check) works in
Marshall units: 160 per degree, zoom 0…0x4000. None of this has been tried on real hardware yet.

**AViPAS** (VISCA over IP; 14.4 position units per degree, so 170° = 0x0990)
- AV-2000 models (AV-2010, AV-2020): UDP 52381 with the Sony header. Video `rtsp://IP:554/stream/main`
  and `/stream/sub`. Login admin / admin. Their speed steps are spaced unlike a Marshall's, so Spotter
  picks the step that turns at the same real speed, from the table in the AV-2010 manual.
- AV-1000 models (AV-1080 to AV-1563): UDP 1259, bare VISCA. Video `rtsp://IP:554/live/av0` and
  `/live/av1`. Login admin / admin. Their speeds aren't published, so steps are sent as for a Marshall.
- Bare VISCA replies carry no number, so a reply only counts when it's the kind that was asked for:
  a late "done" from a move is never read as a position.

**Canon** CR-N and CR-X (XC protocol, document BPE-7216-005)
- `GET /-wvhttp-01-/control.cgi?c.1.pan=right&…` on port 80, with Digest or Basic login. Refusals come
  back as a normal page with a non-zero `livescope-status` header. One request at a time, 30 ms apart.
- Angles are hundredths of a degree and speeds hundredths of a degree per second, so Spotter asks for
  the Marshall's measured speeds directly (`speed.mode.dir=manual`; Canon's own default slows the head
  as it zooms in, which Spotter already does).
- Zoom is the width of the picture as an angle. It's turned into Spotter's zoom scale by magnification,
  and kept to the lens (`c.1.zoom.d`), never digital zoom. Zoom speeds in real units aren't published,
  so Moves correct them from the camera's position.
- Video: `rtsp://IP:554/rtpstream/config1` (1080p H.264) and `config2`.

**Blackmagic** studio, broadcast and cinema cameras (Blackmagic's Camera REST API)
- `http://IP/control/api/v1/…`, JSON, no login. A redirect means the camera only takes secure connections, or its web
  media manager is off; it isn't followed. Their recorders answer the same way, so a camera is told by `/lens/iris`.
- There's nothing to turn it with and no picture: `CameraMake.turns` and `sendsVideo` are false, so it never gets a job, shots,
  moves, following or the room survey. Zoom and focus take a place from 0 to 1, so holding a button walks them there.
- Of the three ways the manual gives to set the iris, published records of real cameras show only `apertureStop` moving it.
- Older software leaves out the pages that say what it can be set to. Spotter then offers the usual values.

A new camera's make is worked out by asking where it points in each make's way (`CameraDetector`);
nothing moves. AV-2000 models answer like a Marshall, so their video path tells them apart.

## Switchers
The app asks for a `SwitcherAction` (take, preview, key on, repair the lyrics key, ...) and a `SwitcherLink`
turns it into what that make understands. Both feed the same `TallyBoard`.

## Recording
- `HyperDeckClient`: Blackmagic's HyperDeck Ethernet Protocol, TCP 9993. It asks for the transport once a second and the
  disks every fifth time, so a press on the recorder itself shows too. `record` only returns once the recorder says so.
- The ATEM's own recorder and stream are `RcTM`/`RTMS` and `StrR`/`StRS`. `SRSU` carries the stream key after the
  service's name: `AtemState` reads the first 64 bytes and nothing more. Keep it that way.
- `EncoderClient`: Blackmagic's Streaming Encoder Ethernet Protocol, TCP 9977, for the Web Presenter and Streaming Encoder.
  It sends its stream key and password to everyone who connects. `EncoderReader` keeps only a short list of named values
  and drops the rest unread. Keep it that way, and add to that list only what isn't secret.
- Sound: `SFLN` asks the ATEM for levels, and `FDLv` has the main output's, left and right, in hundredths of a decibel at
  bytes 20 and 22. Only ATEMs with the newer (Fairlight) mixer, which send `_FAC`, are asked. `SoundWatch` decides when to warn:
  -50 dB is the line. No recording of a real ATEM has levels in it, so this layout is from the atem-connection library alone.
- `RecordingWatch` (pure, unit-tested) decides every warning. Nothing in Spotter starts or stops a recording or stream
  unless a person asked for it.

## Director's voice
- `VoiceInput` listens to one chosen input with `AVCaptureSession` (the Mac's own sound settings stay as they are, which
  matters next to Dante Virtual Soundcard) and feeds `SFSpeechRecognizer` with `requiresOnDeviceRecognition`. Sound never
  leaves the Mac and is never stored. Each stretch of listening is started afresh at a pause.
- `CallParser` (pure) turns words into a `DirectorCall`: numbers as words, digits or soundalikes (“to”, “for”), names,
  and saved shot and move names. `CallListener` (pure) follows the recognizer's growing guess and hands out each call
  once: a call must start a phrase, waits 0.25 s for the words to settle, or 0.8 s when more words could change it
  (“cut to…”).
- `AppModel.followCall` does it only through the app's own paths (`takeFromWorkspace`, `preview`, `nudge`, `setKey`),
  so tally confirmation, rehearsal and the invitation rule all apply. `VoiceSafety` decides camera moves.
- Testing without a microphone: `SPOTTER_VOICE_SCRIPT=file` plays “seconds: words” lines as if recognized;
  `SPOTTER_VOICE_FILE=sound.aiff` plays a sound file through the real recognizer (it asks for the speech permission once).

## Blackmagic ATEM
- UDP 9910, the protocol ATEM Software Control uses. Blackmagic doesn't publish it; layouts follow the MIT-licensed
  atem-connection library. `AtemTests` decodes recordings of real switchers (`Tests/SpotterCoreTests/AtemRecordings`).
- `AtemClient` stays connected: hello, acknowledge every packet, resend after 0.1 s, give up after 5 s of silence, and
  reconnect by itself. Commands only count as sent once the ATEM acknowledges them. `InCm` ends the first full report.
- A take is `CPvI`, `CTTp` (background only, mix style), `CTMx`, `DAut` in one packet, or `DCut` for a cut. Setting the
  background only matters: a key left chosen on the panel would otherwise flip with the camera.
- Keys 1-4 are upstream. `CKOn` can only cut them, so to fade one Spotter chooses only that key for the next transition,
  runs it, then puts the choice, style and rate back (also after a reconnect). Commands take turns, so a camera
  change waits. During someone else's transition the key is cut on instead. If the choice can't go back yet (a held T-bar, a lost
  connection), it goes back as soon as it can, and closing waits for it. Keys 5-8 are downstream 1-4: `DDsA`.
- The ATEM acknowledges a command before it reports the result, so a command keeps its turn until the report is in.
  "Mix" or "Cut" during a mix is refused, never queued: afterwards the next picture is the old one.
- If the ATEM drops out, nobody knows what's live, so Claude and the room survey move no camera (`switcherLost`).
- Tally: program from `TlSr` (it includes what keys show) plus the chosen M/E's own program; preview from `PrvI`.
- Lyrics: `AtemKeyLook` holds the key's type, sources, luma or chroma settings and mask. A repair sends only what
  differs and waits for the ATEM to report it back.

## Ross Carbonite
- RossTalk: TCP 7788, CR/LF, case sensitive. Spotter uses `XPT ME:n:PST:IN:x` then `MEAUTO ME:n`
  (smooth) or `MECUT ME:n` (cut), `TRANSRATE`, `FTB`, `KEYAUTOON/OFF`.
- Lyrics key repair (`KeyRepairConfig`): `XPT ME:n:KEY:k:IN:x`, then `KEYMODE ME:n:k:NORMAL` (changing
  the source resets the mode, so it goes second), and optionally `CC b:cc`, a custom control recorded on
  the switcher for what RossTalk can't set. It runs before `KEYAUTOON`, when Worship starts, and when
  tally shows the lyrics input going live (`LyricsWatch`). RossTalk can't read a key's mode, clip or gain.
- Memories: `MEM bm:ME:n` (bank, then register).
- Tally: Carbonite sends TSL UMD 3.1 (18-byte messages). Tally 1 = preview, tally 2 = program;
  address = source ID (1–24 = inputs 1–24). Spotter listens on UDP and TCP port 5727.
  Setup on the switcher: MENU → SYSTEM → NEXT → NEXT → Device Config → Add → Ethernet, SerialTally,
  TSLUMD_1.0, this Mac's IP, port, transport.
- On the Carbonite Solo (CBF-109) HDMI inputs are IN:7–IN:9.

## Following
Vision upper-body rectangles at ~12 fps → `PersonTracker` (IoU matching, velocity) →
`OperatorBrain` picks the person (tapped > current > most prominent) → `FramingController`:
dead zone with hysteresis, square-root speed curve (VISCA steps grow with the square),
scaled by field of view, look-ahead for video delay, lead room when walking. Every axis (pan,
tilt, zoom) eases to its wanted speed along an S-curve (`SCurveAxis`, jerk-limited: the rate of
speed change itself ramps up and down), so moves start and stop without a jolt. Zooming out may
happen while panning; pushing in waits until the pan has settled. On air: bigger dead zone, lower
top speed, softer S-curve, slow zoom, except a "rescue" when the person is leaving the picture.

Moving speakers: each position poll, `OperatorBrain` notes where the person is across the stage
(camera aim from pan units, about 60° per widest picture, plus their place in the picture) in
units of their own upper-body height. `SpeakerActivity` gives how far they roamed (10th–90th
percentile) over 15 s and 5 s; `AdaptiveWidening` frames one size wider at 2.5 body heights (or a
2-body-height burst in 5 s), two sizes at 5, and steps back in below 1.2 / 3.0 after at least 10 s.
The chosen follow size is the tightest Spotter will go.

Joystick detection: Spotter polls position every 0.7 s; movement while Spotter has commanded
nothing for 1.5 s pauses Spotter on that camera for 8 s.
