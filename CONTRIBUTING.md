# Contributing to Spotter

Thanks for helping. Spotter runs cameras during real services, so the bar is "a volunteer can
trust it on a Sunday".

## No code needed: test a camera

The most useful thing most people can do is try Spotter with their camera and
[fill in a camera report](https://github.com/Surface-Collective-Co/spotter/issues/new?template=camera-report.yml).
[docs/compatibility.md](docs/compatibility.md) shows what still needs checking.

## Before a pull request

Run all of these and make sure they pass:

1. `swift build && swift test`
2. `xcodegen generate && xcodebuild -project Spotter.xcodeproj -scheme Spotter -configuration Debug -derivedDataPath .build/xcode build`
3. `node --test relay/relay.test.mjs`
4. `scripts/e2e.sh <clip>` if you changed following (a clip of one person speaking on a stage works).

## Rules that keep it safe

- Behaviour decisions live in `OperatorBrain` and friends: pure code, no networking, with tests.
- A live camera never jumps: on air, only small slow corrections. Joysticks always win.
- Claude may move a real camera only when no Spotter camera is live, rehearsal is off and nobody
  is steering it (`MoveSafety`). Keep that rule in any new tool.
- During the invitation, never show the congregation (`InvitationPrivacy`).
- Settings decoding stays forgiving: new fields get defaults, so old settings files still load.
- Every setting or action the app has also gets a Claude connector tool (see `ConnectorCoverage`;
  its test fails when one is missing). Only secrets and sign-in stay Mac-only.
- Words people read in the app are plain language for church volunteers, not engineers.

## Please don't commit

Footage or pictures of real people or congregations, church-specific addresses or names, keys,
passwords or tokens.

## Branches

`feat/<short-name>` or `fix/<short-name>`, one change per pull request. Pull requests are
squash-merged by a maintainer after review.

GitHub runs the first three checks on every pull request. Nothing merges without a maintainer's OK.

## Contributor terms

Spotter is free for churches and other noncommercial use, and Surface Collective looks after it.
By sending a contribution you agree that:

- It's your own work, or you have the right to give it.
- You keep the copyright in it.
- Anyone may use it under Spotter's license (see [LICENSE](LICENSE)).
- You also give Surface Collective a permanent, worldwide, free-of-charge right, which can't be
  taken back, to use, change, share, sell and sublicense it, and to offer it under other license
  terms, including any patent rights you hold that it needs.
