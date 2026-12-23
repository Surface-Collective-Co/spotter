# Spotter: notes for Claude

Native macOS app (SwiftUI, macOS 14+) that operates PTZ cameras (Marshall and AViPAS
over VISCA, Canon over its XC protocol)
and a Ross Carbonite or Blackmagic ATEM switcher for church services. It also looks after the color, brightness and
focus of Blackmagic cameras, which don't turn. Words people read in the app are plain language
for church volunteers.

## Layout
- `Sources/SpotterCore`: everything testable. VISCA over IP (`Visca/`), camera makes
  and the Canon and Blackmagic drivers (`Cameras/`), what any switcher can be asked (`Switcher/`), RossTalk + TSL tally
  (`Ross/`), ATEM protocol, state and connection (`Atem/`), HyperDecks, Web Presenter and recording warnings (`Recording/`), RTSP client, RTP depacketizer, VideoToolbox decoder (`Video/`), Vision detector
  (`Vision/`), tracker + framing controller (`Tracking/`), per-camera brain and operator
  (`Director/`), settings (`Settings/`), practice camera + pretend cameras, ATEM, HyperDeck and Web Presenter (`Practice/`),
  following the director's spoken calls (`Voice/`),
  color, brightness, focus, saved looks and matching cameras (`Picture/`),
  phone companion web server, page, pairing and relay tunnel (`Companion/`), learn mode: recording, shot
  reading, judging operators' choices, shot styles, reports, adopting and undoing (`Learn/`), Claude connector:
  OAuth sign-in, MCP tools, move safety rule (`Connector/`).
- `relay/relay.mjs`: the relay (plain Node, no packages) that lets phones and Claude reach a Spotter Mac
  from anywhere. The Mac only connects out (long polls). Each church runs its own (`relay/README.md`);
  none is built in. `server/` runs it in Docker next to an update server.
- `Sources/spotter-sim`: pretend camera / switcher / recorder / headless follow check / detection check.
- `App/`: the SwiftUI app. `project.yml` → `xcodegen generate` → `Spotter.xcodeproj` (not committed).
- Behaviour decisions live in `OperatorBrain` (pure, unit-tested). Keep networking out of it.

## Checks (run all before a pull request)
1. `swift build && swift test`
2. `xcodegen generate && xcodebuild -project Spotter.xcodeproj -scheme Spotter -configuration Debug -derivedDataPath .build/xcode build`
3. `node --test relay/relay.test.mjs`
4. `scripts/e2e.sh "$SPOTTER_TEST_CLIP"`: skips itself when no clip is given. A clip of one
   person speaking on a stage works; keep it outside the repo (don't commit footage).

## Conventions
- Everything above the camera drivers works in Marshall units (160 per degree, zoom 0…16384). Other makes
  are converted inside their driver; what differs between makes lives in `CameraMake`.
- The app never builds switcher commands itself: add a `SwitcherAction`, and teach both `RossTalk.lines(for:me:)` and
  `AtemClient`. `AtemTests.testRossLinesAreTheSameAsEver` pins what a Ross is sent. Nobody has tried an ATEM for real yet.
- Recording and streaming: only a person starts or stops them, never Spotter itself; stopping and going live ask first. Never read,
  show or commit an ATEM's stream key (`SRSU` after byte 64) or a Web Presenter's
  (`EncoderReader.kept` lists the only values kept). Nobody has tried a HyperDeck or Web Presenter for real yet.
- Director's voice: comms sound is turned into words on the Mac only, never recorded, saved, logged or sent (get_spotter
  shows the last call, not what was heard). Calls act only through the app's own paths; camera moves by voice follow
  `VoiceSafety`, and by Claude's `try_call` also `MoveSafety`. Nobody has tried it on real comms yet.
- `docs/compatibility.md` lists every model and whether it's been tested on a real one (README has the short
  version). Update both when support is added or someone reports back; never tick a check without a report or a record of it on real gear.
  `.github/ISSUE_TEMPLATE/camera-report.yml` asks the same numbered checks, `switcher-report.yml` the ATEM ones `recorder-report.yml` the HyperDeck ones, `streaming-report.yml` the Web Presenter ones and `voice-report.yml` the director's voice ones: change them together. A new
  camera feature gets a new check. Reports arrive as issues labelled `camera report`, `switcher report`, `recorder report`, `streaming report` or `voice report`; close them once the table is updated.
- Branches `feat/<slug>` / `fix/<slug>`; squash-merge pull requests.
- License: PolyForm Noncommercial, so nobody else may sell Spotter. Don't call it "open source" (say
  "free for churches" or "source available"), and don't add code whose license conflicts (GPL, AGPL).
- This repository is public: never commit footage or pictures of people, a church's addresses or
  names, server addresses, keys, passwords or tokens.
- DeckLink inputs are connected to once and never let go of (`Devices` in `DeckLinkBridge.cpp`): Blackmagic's driver can
  crash the app when a device is released. Don't use `IDeckLinkIterator`; `testInputsAreNeverLetGoOf` guards it.
- Settings decoding must stay forgiving (new fields get defaults); there is a test.
- Never move real cameras from a session without the owner's OK and nobody using them.
- Releases: `scripts/release.sh` (Release build signed with a Developer ID, notarized; build number =
  commit count + 200) and `scripts/publish-updates.sh` (copies it and the relay to an update server).
  `scripts/github-release.sh` adds the same build to GitHub Releases. They read
  `~/.config/spotter/release.env` (outside the repo; see `scripts/release.env.example`). Only release
  builds get an update feed (`SPOTTER_FEED_URL` / `SPOTTER_UPDATE_PUBLIC_KEY` build settings); copies
  built from the source never update themselves.
- Updates are signed with an EdDSA key kept OUTSIDE the repo at `~/.config/spotter/update-signing-key`.
  Never commit it. If it's lost, installed copies refuse new updates until someone reinstalls by hand.
- Testing updates: `SPOTTER_UPDATE_URL=http://127.0.0.1:8899/spotter SPOTTER_BUILD=<n> scripts/release.sh`,
  serve dist/release with `python3 -m http.server`, run the app with
  `SPOTTER_UPDATE_FEED=<feed URL>` (it checks 3 s after launch). Test copies with `SPOTTER_SETTINGS`
  never update unless `SPOTTER_UPDATE_FEED` is set.
- Phone companion + Claude connector: Setup → Phone. Phones pair with a one-time 6-digit code; Claude signs in
  (OAuth, DCR, PKCE) with a one-time connect code from the Mac or a paired phone. Through a relay the public
  address is `<relay>/s/<site>/` (connector: `…/mcp`).
- Claude may move a real camera only when no Spotter camera is live on the switcher, rehearsal is off and
  nobody is steering it (`MoveSafety`). Keep that rule when adding tools.
- The Claude connector must be able to do everything the app can: every new setting or action gets a
  connector tool (`Connector/SpotterTools+Setup.swift`, handled in `App/AppModel+ConnectorSetup.swift`),
  shows in `get_spotter`, and is listed in `ConnectorCoverage.fields`. `ConnectorCoverageTests` fails when a
  stored setting has no entry. Only secrets and sign-in (pairing, connect codes, passwords, keys) stay Mac-only.
- Testing the relay locally: `PORT=8790 DATA_DIR=<tmp> node relay/relay.mjs`, and a test settings file with
  `companion.relayURL` = `http://127.0.0.1:8790` and `anywhere: true`.
