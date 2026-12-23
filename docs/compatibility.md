# What Spotter works with

Last updated for version 0.24.0. Each camera has a set of checks, and a box is only ticked once someone has
tried that check on a real camera. Tried one? **[Fill in a camera report](https://github.com/Surface-Collective-Co/spotter/issues/new?template=camera-report.yml)**:
it takes about ten minutes, and one check is still useful.

## PTZ cameras

| Make | Models | Status | Control | Notes |
| --- | --- | --- | --- | --- |
| Marshall | CV630-IP | **In use, 5 of 30 checks confirmed** | VISCA over IP | Spotter was built and tuned on these; speeds measured on three real cameras. |
| Marshall | CV605, CV625 | Not tested yet | VISCA over IP | |
| AViPAS | AV-2010, AV-2020, AV-2030 | Not tested yet | VISCA over IP | Set the VISCA option to Over IP in the camera's on-screen menu. |
| AViPAS | AV-1070, 1071, 1080, 1081, 1082, 1250, 1280, 1281, 1361, 1362, 1560, 1562, 1563 | Not tested yet | VISCA over IP | Turning speeds aren't published, so following may need tuning. |
| AViPAS | AV-1161 | **Doesn't work** | None | Can't be controlled over the network this way. |
| Canon | CR-N100, CR-N300, CR-N500, CR-N700, CR-X300 | Not tested yet | Canon XC | Needs a login made on the camera. Zoom speeds aren't published, so Moves may need tuning. |
| Canon | CR-N350, CR-N400, CR-X500 | Should work | Canon XC | As above. |
| Blackmagic | Studio Camera (4K Plus, 4K Pro, 6K Pro and G2), URSA Broadcast G2, Pocket and other cinema cameras with web control | Not tested yet | Blackmagic's Camera REST API | **Color, brightness and focus only.** They have no motors, so a person points them, and they don't send Spotter a picture. Needs the web media manager turned on in Blackmagic Camera Setup. |
| Other makes | Any with VISCA over IP and RTSP video | Should work | VISCA over IP | Choose "Marshall, or another VISCA camera". Saved shots and speeds may be off if it counts angles differently. |

"Not tested yet" means it was built from the maker's own documents and checked against a pretend camera.
"Should work" means there's no document for that exact model.

## Camera checks

✅ works on a real camera · ⚠️ works, with a problem · ❌ doesn't work · ⬜ nobody has told us yet · – this make doesn't have it

### Connecting

| # | Check | How to try it | Marshall CV630-IP | Marshall CV605, CV625 | AViPAS AV-2000 | AViPAS AV-1000 | Canon CR-N | Canon CR-X | Blackmagic |
|---|---|---|:-:|:-:|:-:|:-:|:-:|:-:|:-:|
| 1 | **Find devices** finds it | Setup → Cameras → Find devices | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 2 | Spotter works out the make | Add it, then look at **Make** | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 3 | **Find the video** finds the picture | Setup → Cameras → the camera | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 4 | Connects with its factory login, or one you typed | Same place | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 5 | Live picture plays | Main window | ✅ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 6 | **Check camera control** gets an answer | Setup → Cameras → the camera | ✅ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 7 | Comes back by itself after the camera restarts | Turn the camera off and on | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |

### Moving

| # | Check | How to try it | Marshall CV630-IP | Marshall CV605, CV625 | AViPAS AV-2000 | AViPAS AV-1000 | Canon CR-N | Canon CR-X | Blackmagic |
|---|---|---|:-:|:-:|:-:|:-:|:-:|:-:|:-:|
| 8 | Pans and tilts the right way | The arrows, all four directions | ✅ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 9 | Zooms in and out | The zoom buttons | ✅ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 10 | Stops straight away when you let go | Hold an arrow, then let go | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 11 | A saved shot lands in the same place | Save this view, aim away, then Go there | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 12 | The upside-down setting turns it the right way | Only for cameras hung upside down | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 13 | A Move takes the time you set and ends in the right place | Setup → Cameras → Moves → Try it | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |

### Following

| # | Check | How to try it | Marshall CV630-IP | Marshall CV605, CV625 | AViPAS AV-2000 | AViPAS AV-1000 | Canon CR-N | Canon CR-X | Blackmagic |
|---|---|---|:-:|:-:|:-:|:-:|:-:|:-:|:-:|
| 14 | Follows one person smoothly | Someone walks slowly across the stage | ⚠️ ¹ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 15 | Stays on that person when others walk past | Tap a person, then have others cross | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 16 | Ignores people who aren't on the stage | Pin the stage area, then stand off it | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 17 | Lets go when someone uses a joystick or other controller | Move the camera with it while Spotter follows | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 18 | Moves gently while live on the switcher | Needs tally from the switcher | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |

### The whole job

| # | Check | How to try it | Marshall CV630-IP | Marshall CV605, CV625 | AViPAS AV-2000 | AViPAS AV-1000 | Canon CR-N | Canon CR-X | Blackmagic |
|---|---|---|:-:|:-:|:-:|:-:|:-:|:-:|:-:|
| 19 | The room survey finishes | Setup → Room → **Start empty-room survey** (uses your own Claude key) | ✅ ² | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 20 | Runs a whole service without dropping out | A rehearsal counts too | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |

### Picture and focus

| # | Check | How to try it | Marshall CV630-IP | Marshall CV605, CV625 | AViPAS AV-2000 | AViPAS AV-1000 | Canon CR-N | Canon CR-X | Blackmagic |
|---|---|---|:-:|:-:|:-:|:-:|:-:|:-:|:-:|
| 21 | **Focus** switches between automatic and by hand, and shows which one it's on | Click the camera's name → Control | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | – |
| 22 | **Focus now**, **Nearer** and **Farther** work, and stop when you let go | Same place, with the camera off air | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 23 | The Picture page shows the same settings as the camera's own menu | Click the camera's name → Picture | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 24 | White balance, red and blue change the picture | Picture → Unlock picture | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 25 | **Set white now** makes something white look white | Fill the picture with white paper first | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 26 | Brightness, iris, shutter and gain change the picture the right way (more is brighter) | Try each brightness mode | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 27 | A saved look comes back the same | Save this look, change things, then press its name | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 28 | Matching makes two cameras look alike | Point both at the same person, then Match another camera | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 29 | **Pick something white** takes the tint out of the spot you click | Picture → Unlock picture, with a sheet of paper or a white shirt in view | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 30 | **Fix skin tone** makes a face look natural | Same place, zoomed in on someone under the normal white lights | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| 31 | Warmth and tint change the picture the right way (higher warmth is warmer) | Blackmagic only: Picture → Unlock picture | – | – | – | – | – | – | ⬜ |

Spotter only shows the settings a camera says it has. On a Marshall, color strength needs the image mode set to Custom in the
camera's own menu. AViPAS doesn't publish its iris and shutter tables, so those show as plain numbers.
A Blackmagic camera sends Spotter no picture, so 28 to 30 only work if a streaming box sends its picture over RTSP and you
type that address in. Focus and zoom need a lens with motors.

¹ Followed people at a real church, but was easily distracted by others as they arrived for a service. Following was changed
in 0.11 to fix that; nobody has reported on it since.
² Finished in a real, empty church. Its list of suggested shots was cut down afterwards.

A column covers a family of cameras. The reports below say exactly which model was tried.

## Reports

| Date | Camera and firmware | Spotter | Checks that worked | Problems | Report |
| --- | --- | --- | --- | --- | --- |
| December 2026 | Marshall CV630-IP ×3, VCAS209 | 0.6 to 0.11 | 5, 6, 8, 9, 19 | 14: distracted by other people (changed in 0.11) | Spotter's own testing |

## Switchers

| Make | Models | Status | Control | Notes |
| --- | --- | --- | --- | --- |
| Ross | Carbonite Solo, other Carbonites | 1 of 10 checks confirmed | RossTalk, with TSL 3.1 tally | Tally is set up on the switcher. |
| Blackmagic | ATEM Mini, Mini Pro and Mini Extreme (and ISO) | Not tested yet | The ATEM's own network protocol | Needs its network port connected, not only USB. |
| Blackmagic | Other ATEMs: Television Studio, Constellation, 1, 2 and 4 M/E | Not tested yet | Same | Spotter reads the first four downstream keys. |

Blackmagic doesn't publish the ATEM's network protocol. Spotter's side was built from the open-source atem-connection
library, and checked against recordings of four real ATEMs and a pretend one. That isn't the same as trying it.

### Ross checks

| Check | Carbonite Solo | Other Carbonites |
|---|:-:|:-:|
| Fades a key on (the Lyrics button) | ✅ ³ | ⬜ |
| Fades a key off | ⬜ | ⬜ |
| **Fix Lyrics** puts a key's blend and source back | ⬜ | ⬜ |
| Repairs lyrics turned on at the switcher's panel (needs tally) | ⬜ | ⬜ |
| Runs a custom control, recalls a memory | ⬜ | ⬜ |
| Puts a camera on screen, smooth mix and straight cut | ⬜ | ⬜ |
| Fade to black | ⬜ | ⬜ |
| Tally: Spotter knows which camera is live | ⬜ | ⬜ |
| Pulls in the switcher's input names | ⬜ | ⬜ |
| **Find devices** finds it | ⬜ | ⬜ |

³ The same command Spotter sends, sent by hand.

### ATEM checks

Please try these with no service running.

| # | Check | How to try it | ATEM Mini family | Other ATEMs |
|---|---|---|:-:|:-:|
| 1 | **Find devices** finds it | Setup → Cameras → Find devices | ⬜ | ⬜ |
| 2 | Connects, and shows the right model | Setup → Switcher | ⬜ | ⬜ |
| 3 | Connects while ATEM Software Control and the panel are in use too | Same place | ⬜ | ⬜ |
| 4 | Comes back by itself after the ATEM restarts | Turn the ATEM off and on | ⬜ | ⬜ |
| 5 | Shows which camera is live, whoever changes it | Change cameras on the ATEM itself | ⬜ | ⬜ |
| 6 | Puts a camera on the screen, with a smooth mix and a straight cut | The big buttons | ⬜ | ⬜ |
| 7 | A smooth mix takes about as long as you set | Setup → Switcher → Mix length, 1 second | ⬜ | ⬜ |
| 8 | Fades an upstream key (Key 1 to 4) on and off, and a camera change straight after still works | Extra keyers | ⬜ | ⬜ |
| 9 | Fades a downstream key on and off | Extra keyers | ⬜ | ⬜ |
| 10 | The key's button is right after someone uses the ATEM's own buttons | Turn the key on at the ATEM | ⬜ | ⬜ |
| 11 | **Remember how lyrics look now**, then **Fix Lyrics**, puts a changed key back | Change the key's clip or gain in between | ⬜ | ⬜ |
| 12 | Warns when the key is changed while lyrics are up | Change it with lyrics on the screen | ⬜ | ⬜ |
| 13 | Fade to black, and back | The strip on the main window | ⬜ | ⬜ |
| 14 | Runs a macro, and puts a picture on an output | Setup → Switcher → Other buttons | ⬜ | ⬜ |
| 15 | Runs a whole service without dropping out | A rehearsal counts too | ⬜ | ⬜ |
| 16 | **Record** starts the ATEM's own recorder, and **Stop** stops it | Setup → Recording, then the main window | ⬜ | ⬜ |
| 17 | The time left on the disk is about right, and taking the disk out shows | Compare with the ATEM's own display | ⬜ | ⬜ |
| 18 | Warns when the recording stops and nobody pressed Stop in Spotter | Stop it on the ATEM while a part of the service is on | ⬜ | ⬜ |
| 19 | **Go live** starts the stream, and **End stream** ends it | Use a private or unlisted test stream | ⬜ | ⬜ |
| 20 | Warns when the stream drops | Unplug the internet during a test stream, not the ATEM | ⬜ | ⬜ |
| 21 | Warns when the sound goes, and stops warning when it is back | Choose Worship, let it hear something, then mute the ATEM's main sound for 30 seconds | ⬜ | ⬜ |

Checks 16 to 20 are only for ATEMs that record or stream by themselves, such as the Mini Pro and Mini Extreme.

## Recorders

| Make | Models | Status | Control | Notes |
| --- | --- | --- | --- | --- |
| Blackmagic | HyperDeck Studio, HyperDeck Shuttle, HyperDeck Extreme | Not tested yet | Blackmagic's HyperDeck Ethernet Protocol | Needs its network port connected, and remote control turned on. |
| Blackmagic | The recorder and live stream inside an ATEM | Not tested yet | The ATEM's own network protocol | ATEM checks 16 to 20 above. |

Spotter's side was built from Blackmagic's published manual and checked against a pretend HyperDeck.

### HyperDeck checks

Please try these with no service running, and nothing on the disks that you need.

| # | Check | How to try it | HyperDeck Studio | Other HyperDecks |
|---|---|---|:-:|:-:|
| 1 | **Find devices** finds it | Setup → Cameras → Find devices | ⬜ | ⬜ |
| 2 | Connects, and shows the right model | Setup → Recording | ⬜ | ⬜ |
| 3 | **Record** starts it, and **Stop** stops it | The main window | ⬜ | ⬜ |
| 4 | Shows the truth when someone uses the recorder's own buttons | Press Record and Stop on the HyperDeck | ⬜ | ⬜ |
| 5 | The time left is about right | Compare with the HyperDeck's own display | ⬜ | ⬜ |
| 6 | Says so when there's no disk, or no picture coming in | Take the disks out, then unplug the video | ⬜ | ⬜ |
| 7 | Warns when the recording stops and nobody pressed Stop in Spotter | Stop it on the HyperDeck while a part of the service is on | ⬜ | ⬜ |
| 8 | Warns when the disks are filling up | Setup → Recording: set the warning above the time that's left | ⬜ | ⬜ |
| 9 | Carries on recording when Spotter is closed or the network drops, and Spotter finds it again | Close Spotter while it records, then open it | ⬜ | ⬜ |
| 10 | Records a whole service | A rehearsal counts too | ⬜ | ⬜ |

## Streaming boxes

| Make | Models | Status | Control | Notes |
| --- | --- | --- | --- | --- |
| Blackmagic | Web Presenter HD, Web Presenter 4K, Streaming Encoder HD, Streaming Encoder 4K | Not tested yet | Blackmagic's Streaming Encoder Ethernet Protocol | Needs its network port connected. The first Web Presenter, without a network port, can't work. |

Spotter's side was built from Blackmagic's published manual and checked against a pretend Web Presenter.

### Web Presenter and Streaming Encoder checks

Please use a private or unlisted test stream, with no service running.

| # | Check | How to try it | Web Presenter | Streaming Encoder |
|---|---|---|:-:|:-:|
| 1 | **Find devices** finds it | Setup → Cameras → Find devices | ⬜ | ⬜ |
| 2 | Connects, and shows the right model and streaming service | Setup → Recording | ⬜ | ⬜ |
| 3 | **Go live** asks first, then starts the stream, and **End stream** ends it | Use a private or unlisted test stream | ⬜ | ⬜ |
| 4 | Shows the truth when someone uses its own buttons | Press On Air and Off on the Web Presenter | ⬜ | ⬜ |
| 5 | The time live and the speed are about right | Compare with its own screen, or Blackmagic Streaming Setup | ⬜ | ⬜ |
| 6 | Warns when the stream drops, and says when it's back | Unplug its internet during a test stream, then plug it back in | ⬜ | ⬜ |
| 7 | Warns when the stream stops and nobody ended it in Spotter | Press Off on the Web Presenter during a test stream | ⬜ | ⬜ |
| 8 | Stays live when Spotter is closed, and Spotter finds it again | Close Spotter during a test stream, then open it | ⬜ | ⬜ |
| 9 | Blackmagic Streaming Setup still works while Spotter is connected | Open it on a computer on the same network | ⬜ | ⬜ |
| 10 | Streams a whole service | A rehearsal to a private stream counts too | ⬜ | ⬜ |

## Comms (the director's voice)

| Make | Models | Status | How | Notes |
| --- | --- | --- | --- | --- |
| Hollyland | Solidcom and Mars bodypacks with a headphone jack | Not tested yet | A spare bodypack's headphone out into the Mac | Into a USB sound adapter with a line input, or the Mac's jack with a “headphone to mic” cable. |
| Any | Any intercom with a headphone or line output | Not tested yet | The same | Set the bodypack or beltpack to listen only. |

Spotter turns the sound into words with macOS's own speech recognition, on the Mac. It was checked with words
fed in as if recognized, against a pretend ATEM, but never with a real director on real comms.

### Director's voice checks

| # | Check | How to try it | Result |
|---|---|---|:-:|
| 1 | Spotter hears the director, and the level is about halfway | Setup → Director's voice, with the bodypack plugged in | ⬜ |
| 2 | “What Spotter hears” shows the right words | In Listen only, during a rehearsal | ⬜ |
| 3 | “ready” and “take” go to the right source | Rehearsal with no service running, in Follow calls | ⬜ |
| 4 | “cut to” and “dissolve to” use a cut and a mix | The same | ⬜ |
| 5 | A plain “take” takes what was readied | “Ready two”, then “take” | ⬜ |
| 6 | Camera operators' talk does nothing | Have them talk on comms as usual during a rehearsal | ⬜ |
| 7 | Moves (“two push in”, “one go to pulpit”) work, and a live camera stays still | Rehearsal off, no service, nobody on the joysticks | ⬜ |
| 8 | “Lyrics in” and “lyrics out” work | With lyrics coming from ProPresenter | ⬜ |
| 9 | It's quick enough | Compare with a person at the switcher | ⬜ |
| 10 | Follows a whole service | Start with Listen only, then Follow calls | ⬜ |

## Sending a report

[Fill in a switcher report](https://github.com/Surface-Collective-Co/spotter/issues/new?template=switcher-report.yml) for a switcher, or
[a recorder report](https://github.com/Surface-Collective-Co/spotter/issues/new?template=recorder-report.yml) for a HyperDeck, or
[a streaming report](https://github.com/Surface-Collective-Co/spotter/issues/new?template=streaming-report.yml) for a Web Presenter or Streaming Encoder, or
[a voice report](https://github.com/Surface-Collective-Co/spotter/issues/new?template=voice-report.yml) for following the director's calls.

[Fill in a camera report](https://github.com/Surface-Collective-Co/spotter/issues/new?template=camera-report.yml)
(it needs a free GitHub account). Try things with nobody using the camera, because Spotter may start
following people once it's connected. Please leave out passwords, network addresses, church names and
pictures of people: reports are public.

**For maintainers:** add a row under Reports, then update that family's column. ✅ needs a report that names
the model. If two reports disagree, use ⚠️ and say why in a note.
