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

## Ross Carbonite
- RossTalk: TCP 7788, CR/LF, case sensitive. Spotter uses `XPT ME:n:PST:IN:x` then `MEAUTO ME:n`
  (smooth) or `MECUT ME:n` (cut), `TRANSRATE`, `FTB`, `KEYAUTOON/OFF`.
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
