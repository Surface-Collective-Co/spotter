# Roadmap

## Operator workspaces

[Service Guide and Director](docs/ux/index.html) share one service, camera jobs, recording
state and switcher. Changing workspace must never send a command or reset the plan.

- **Service Guide** opens first. Volunteers can track the last run, skipped and next cues,
  change service moments, review suggestions and choose another input.
- **Director** puts a local preview beside Program. Select an input, check the shot,
  choose Mix or Cut and take it explicitly. Program identifies whether it shows the
  actual output feed or the camera identified by tally.
- **Shared tools** include camera adjustment, caption and lyrics keys, auto-switch,
  fade confirmation, recording and stream controls. Cameras keeps direct switching,
  hardware preview, special switcher commands and operation without tally available.
- **Rehearsal and confirmation** keep the simulated output separate from switcher tally.
  The desks wait for a confirmed source after each live take. Director then previews the
  previous source. Missing confirmation requires an operator check.
- **Field validation** remains open. Rehearse with volunteers and directors. Verify cue
  changes, tracker recovery, key repair, recording warnings and tally loss on approved
  Ross and ATEM systems separately. Check that the output matches the selected source
  before and after a transition.

## Current capabilities
- Cameras: Marshall; AViPAS and Canon PTZ models (built from the makers' documents, waiting for a try on real ones).
- Engine: VISCA over IP and Canon XC, RTSP video (H.264/H.265), person detection, tracking, smooth framing.
- Modes with per-camera jobs: follow (close/medium/wide), hold a saved shot, rotate through shots, stay still.
- On-air behaviour from Ross TSL 3.1 tally (or from Spotter's own takes when tally isn't set up).
- Joystick detection: Spotter backs off a camera someone is driving by hand.
- Easy switcher strip (RossTalk): picture buttons, smooth mix / cut, fade to black, caption key.
- Practice camera (webcam), pretend camera + switcher, end-to-end follow test.
- Signed and notarized Mac builds with automatic updates.
- Frozen previews stop follow motion. If Spotter loses a selected person, it waits for the volunteer to pick again or return to automatic selection.
- Saved-shot moves use camera position to confirm arrival. A camera going on air interrupts an automatic preset move, and the switcher asks for confirmation before taking an unverified camera shot.

## Service tools

- **Pre-service.** Check live video, position, saved shots and preview tally. The service timeline records connection changes, joystick takeovers and camera-job problems.
- **Recovery.** Choose a wide shot per mode. Fresh video and a matching position verify it for a volunteer's take.
- **Director.** See why a shot was recommended and how long it has been stable. Record proposed takes in rehearsal, set the minimum hold, and arm worship switching for the current session.
- **Speaker continuity.** Reacquire a selected speaker with local appearance matching and a calibrated stage area. Rehearse with similar clothing, crossings and temporary occlusion.
- **Director's voice.** Follow the director's calls on comms (ready, take, cut, dissolve, camera moves, lyrics). Try Listen only with a real director and comms, then Follow calls in a rehearsal.
- **Run of show.** Import a Planning Center plan or link cue rows to ProPresenter slides. Run or skip the next cue from the main window. Verify provider setup with real service data.

## Shots and Moves

- **Shot:** a still framing that holds (pulpit centred, worship leader's spot). **Move:** a start
  and end framing played over a set time with gentle ease in and out (pan, push in, pull out).
- Set each one up per camera. Aim by clicking the picture, with the on-screen arrows, or with the
  hardware joystick (Spotter reads where the camera is). **Try it** only while the camera is off air.
- A Move can start when its camera goes live, on **Play** (main window or Stream Deck), from a
  run-of-show cue or ProPresenter slide, or loop during a mode. Each Move chooses its ending:
  hold, play back the other way, or repeat.
