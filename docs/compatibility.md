# What Spotter works with

Last updated for version 0.16.0.

- **Tested:** used on the real thing.
- **Not tested yet:** built from the maker's own documents and checked against a pretend camera, but
  nobody has told us how it goes on a real one. Expect some tuning.
- **Should work:** no document for this exact model, but it's expected to behave like its family.

## PTZ cameras

| Make | Models | Status | Control | Notes |
| --- | --- | --- | --- | --- |
| Marshall | CV630-IP | **Tested** | VISCA over IP | Spotter was built and tuned on these; speeds measured on three real cameras. |
| Marshall | CV605, CV625 | Not tested yet | VISCA over IP | |
| AViPAS | AV-2010, AV-2020, AV-2030 | Not tested yet | VISCA over IP | Set the VISCA option to Over IP in the camera's on-screen menu. |
| AViPAS | AV-1070, 1071, 1080, 1081, 1082, 1250, 1280, 1281, 1361, 1362, 1560, 1562, 1563 | Not tested yet | VISCA over IP | Turning speeds aren't published, so following may need tuning. |
| AViPAS | AV-1161 | **Doesn't work** | None | Can't be controlled over the network this way. |
| Canon | CR-N100, CR-N300, CR-N500, CR-N700, CR-X300 | Not tested yet | Canon XC | Needs a login made on the camera. Zoom speeds aren't published, so Moves may need tuning. |
| Canon | CR-N350, CR-N400, CR-X500 | Should work | Canon XC | As above. |
| Other makes | Any with VISCA over IP and RTSP video | Should work | VISCA over IP | Choose "Marshall, or another VISCA camera". Saved shots and speeds may be off if it counts angles differently. |

## Switchers

| Make | Models | Control |
| --- | --- | --- |
| Ross | Carbonite | RossTalk, with TSL 3.1 tally |

## Tried one? Tell us how it went

[Open an issue](https://github.com/Surface-Collective-Co/spotter/issues/new) with the answers. Try it
with nobody using the camera, because Spotter may start following people once it's connected. Please
leave out passwords, network addresses and pictures of people: issues are public.

1. Which model is it, and which firmware version?
2. Did Spotter work out the make by itself?
3. Did **Find the video** find the picture?
4. What does **Check camera control** say?
5. Do the arrows and zoom buttons move it the right way, and does it stop when you let go?
6. Save a shot, point the camera somewhere else, then go back to the shot. Does it land in the same place?
7. When it follows someone walking, is it smooth, too slow, or too jumpy?
8. Make a Move and play it. Does it take about the time you set and end in the right place?
