<p align="center">
  <a href="https://surface-collective.co/spotter"><img src="docs/brand/banner.png" width="100%" alt="Spotter: a steady church livestream, even with a small team. Free for churches. Mac app."></a>
</p>

<p align="center">
  <a href="https://surface-collective.co/spotter"><img src="https://img.shields.io/badge/Download_for_Mac-f5b34a?style=for-the-badge&logo=apple&logoColor=1b1d24" alt="Download for Mac"></a>
  <a href="https://github.com/Surface-Collective-Co/spotter/releases/latest"><img src="https://img.shields.io/github/v/release/Surface-Collective-Co/spotter?style=for-the-badge&label=version&labelColor=292b36&color=4a4e5c" alt="Newest version"></a>
  <a href="#license"><img src="https://img.shields.io/badge/license-free_for_churches-4a4e5c?style=for-the-badge&labelColor=292b36" alt="License: free for churches"></a>
</p>

An automated camera operator for church services, for the Mac. Spotter runs your PTZ cameras so a
small volunteer team can run a good-looking livestream: it follows the person up front, moves
between saved shots during worship, holds still when a camera is on air, and gives volunteers
one-tap control of the switcher.

- **Service moments:** Worship, Preaching, Announcements, Prayer, Invitation, Hands Off. Each camera
  has a job in each one.
- **Follow:** Apple's built-in person detection, a tracker that keeps people's identities steady,
  and framing that eases in and out like a patient operator.
- **On-air aware:** tally from the switcher tells Spotter which camera is live, so it never
  jumps a live shot.
- **A page for each camera:** a drag joystick, saved shots with pictures, focus, color and brightness
  (locked until someone unlocks them), saved looks, and helpers for a too-bright or soft picture.
- **Cameras that look alike:** Spotter compares two cameras' pictures and adjusts one until a cut between
  them doesn't jump, even between different makes.
- **Natural color:** click something white to take out a tint, and see on a graph whether skin looks natural,
  with one button to fix it. Checked on public portraits of people from light to deep skin.
- **Easy switcher:** big picture buttons for a Ross Carbonite or Blackmagic ATEM (smooth mix or cut), and lyrics
  that get put right if someone changes their key by accident.
- **Recording:** one Record button for your HyperDecks and the ATEM's own recorder, a Go live button for a
  Web Presenter, Streaming Encoder or ATEM, and a warning if nothing is recording, the stream drops or a disk is filling up.
- **No-sound warning:** tells you when the sound coming out of the ATEM goes silent, which nobody in the room notices.
- **Shots and moves:** saved framings, and slow pushes and pans that ease in and out.
- **Learn mode:** watch how your volunteers run the cameras, get a report, and learn the good parts.
- **Phone and Claude:** control it from a paired phone, or connect Claude to it.
- **Practice camera:** use this Mac's webcam with a pretend pan/tilt/zoom to try it at home.

## Running a service

Choose **Service Guide** to follow the plan. Open **Service** to prepare cues, then use
**Run cue** or **Skip**. A moment changes the cameras’ jobs. Select a thumbnail to
override a suggestion, then press **Show** to send that source to the screen.
The plan counts both run and skipped cues. The timer follows the last cue that ran.
After the last item, **Reset plan** clears progress for the next service.

Choose **Director** to compare a local preview with Program. Select a source or use
⌘1–9 to stage it locally. Choose **Mix** or **Cut**, then press the button naming the
source. Staging leaves the hardware preview alone. **Program · Source** shows the
camera identified by tally. **Program · Feed** shows the actual switcher output.
Once the switcher confirms a take, Director puts the previous source in local preview.
Switching between workspaces preserves a manually staged shot.

In either workspace, **Adjust camera** opens movement, saved shots, picture and following
controls. Choose **Done** to return. Manual takes in these workspaces require one confirmed
on-air input. Disarm auto-switch before taking a shot manually. If a change goes
unconfirmed, check the switcher before acknowledging the warning. Spotter won't retry
that take automatically.

Turn on **Rehearsal** in **Service** to practice. **Program · Simulated** shows the
shot you chose in either workspace, with the actual switcher status shown separately.
Simulated takes go in the Service timeline. Leaving rehearsal clears the simulated shot.

**Director's voice:** plug a spare comms bodypack into the Mac, and Spotter follows the director's
calls: “ready two”, “take two”, “cut to three”, “two push in”, “one go to pulpit”, “lyrics in”.
Start with **Listen only**, which shows what it would do. See [docs/install.md](docs/install.md#following-the-directors-calls).

**Cameras** opens the direct console. Its picture buttons and ⌘1–9 shortcuts can
immediately put a source on air. Use it for hardware preview, special switcher commands,
or a switcher without tally. Check the switcher monitor first.

## Works with

| Gear | Tested on the real thing? |
| --- | --- |
| Marshall CV630-IP cameras | **In use**, some checks still open |
| Marshall CV605 and CV625 cameras | Not yet |
| AViPAS AV-1000 and AV-2000 cameras | Not yet |
| Canon CR-N and CR-X cameras | Not yet |
| Blackmagic studio, broadcast and cinema cameras: color, brightness and focus only, since they don't turn | Not yet |
| Other cameras with VISCA over IP and RTSP video | Not yet, but should work |
| Ross Carbonite switchers | One check confirmed, the rest still open |
| Blackmagic ATEM switchers, with their own recorder and stream | Not yet |
| Blackmagic HyperDeck recorders | Not yet |
| Blackmagic Web Presenter and Streaming Encoder | Not yet |
| Following the director's calls on comms (any intercom with a headphone output) | Not yet |

Every model, with the checks for each: [docs/compatibility.md](docs/compatibility.md).

**Have one of these? [Tell us how it went](https://github.com/Surface-Collective-Co/spotter/issues/new?template=camera-report.yml)**
(or [tell us about your switcher](https://github.com/Surface-Collective-Co/spotter/issues/new?template=switcher-report.yml)
or [recorder](https://github.com/Surface-Collective-Co/spotter/issues/new?template=recorder-report.yml)
or [Web Presenter](https://github.com/Surface-Collective-Co/spotter/issues/new?template=streaming-report.yml)
or [director's voice](https://github.com/Surface-Collective-Co/spotter/issues/new?template=voice-report.yml)).
It takes about five minutes, and it's how the other boxes get ticked.

## Get it

- **Signed app:** download it from **[surface-collective.co/spotter](https://surface-collective.co/spotter)**.
  It's notarized by Apple and keeps itself up to date. Then follow [docs/install.md](docs/install.md).
  Each version is also listed under [Releases](https://github.com/Surface-Collective-Co/spotter/releases).
- **From the source:** see Build below. Copies you build yourself don't update themselves.

Want help putting Spotter, cameras or a livestream into your church?
[Surface Collective](https://surface-collective.co) built Spotter and does this for churches.

## Build

Needs Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Node 22+ (for the relay).

```
swift build && swift test   # engine and tests
xcodegen generate           # makes Spotter.xcodeproj; open it and run the Spotter scheme
xcodebuild -project Spotter.xcodeproj -scheme Spotter -configuration Debug -derivedDataPath .build/xcode build
scripts/check-workspaces.sh  # app model with local Ross and ATEM simulators
node --test relay/relay.test.mjs   # relay tests
scripts/e2e.sh clip.mp4     # full loop against the pretend camera (needs ffmpeg + mediamtx)
```

`swift run spotter-sim camera`, `swift run spotter-sim switcher` (a Ross), `swift run spotter-sim atem`,
`swift run spotter-sim hyperdeck` and `swift run spotter-sim encoder` (a Web Presenter) give you pretend gear to develop against.
Technical notes are in [docs/how-it-works.md](docs/how-it-works.md); plans in [ROADMAP.md](ROADMAP.md).

### Reaching Spotter from anywhere (optional)

Phones off the church network and Claude reach a Spotter Mac through a relay: a small server you
run on the internet, so the church network needs no changes. See [relay/README.md](relay/README.md).

### Making your own signed releases (optional)

`scripts/release.sh` and `scripts/publish-updates.sh` build, sign, notarize and publish a release
with its own update feed, and `scripts/github-release.sh` adds it to GitHub Releases. They read
your settings from `~/.config/spotter/release.env` (start from `scripts/release.env.example`).

## Contributing

Pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first; security problems go
through [SECURITY.md](SECURITY.md).

## License

Spotter is free for churches, other nonprofits, schools and personal use. You can use it, change it
and share it under the [PolyForm Noncommercial License](LICENSE).

**You may not sell it or use it commercially** without permission. For a commercial license, contact
[Surface Collective](https://surface-collective.co). Because of that limit Spotter is "source
available", not "open source" in the official sense.

Copyright Surface Collective Corporation. "Spotter" and the app icon identify Surface Collective's builds; if you
share your own build, please give it a different name and icon. Parts made by others are listed in
[NOTICE.md](NOTICE.md).
