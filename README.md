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
- **On-air aware:** TSL 3.1 tally from the switcher tells Spotter which camera is live, so it never
  jumps a live shot.
- **Easy switcher:** big picture buttons that send RossTalk (smooth mix or cut).
- **Shots and moves:** saved framings, and slow pushes and pans that ease in and out.
- **Learn mode:** watch how your volunteers run the cameras, get a report, and learn the good parts.
- **Phone and Claude:** control it from a paired phone, or connect Claude to it.
- **Practice camera:** use this Mac's webcam with a pretend pan/tilt/zoom to try it at home.

Works with PTZ cameras that send RTSP video, and a Ross Carbonite switcher:

| Cameras | How Spotter controls them | Tried on real cameras |
| --- | --- | --- |
| Marshall (built on the CV630-IP) | VISCA over IP | Yes |
| AViPAS AV-1000 and AV-2000 models | VISCA over IP | Not yet: built from AViPAS' manuals |
| Canon CR-N and CR-X models | Canon's XC protocol | Not yet: built from Canon's protocol document |
| Others that take VISCA over IP | VISCA over IP | Should work; please tell us |

If you try one of the "not yet" cameras, an issue saying how it went is a real help. Other gear is a
welcome contribution.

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
node --test relay/relay.test.mjs   # relay tests
scripts/e2e.sh clip.mp4     # full loop against the pretend camera (needs ffmpeg + mediamtx)
```

`swift run spotter-sim camera` and `swift run spotter-sim switcher` give you a pretend camera and switcher to develop against without any gear.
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
