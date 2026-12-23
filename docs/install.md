# Putting Spotter on the church Mac

You need a Mac (Apple silicon, macOS 14 or newer) on the same network as the cameras and the
switcher. Spotter works with Marshall, AViPAS and Canon PTZ cameras, and others that take VISCA over
IP and send RTSP video, and optionally a Ross Carbonite or
Blackmagic ATEM switcher. See [which models have
been tested](compatibility.md).

1. Download the newest signed copy from **https://surface-collective.co/spotter** and double-click it.
   (Or build your own from the source: see the README.)
2. Drag **Spotter** into the **Applications** folder.
3. Open it. The signed copy is checked by Apple, so it opens like any app.
4. When asked, allow Spotter to find devices on the **local network**. It needs this to reach the
   cameras and the switcher.

## Updates
The signed copy keeps itself up to date. Every few hours it checks for a new version, downloads it
quietly, and installs it the next time Spotter is closed, so an update never interrupts a service.
A small green note at the top says when one is waiting. **Setup → Help → Check for updates now**
checks straight away.

## First setup (about 15 minutes)
1. Click **Setup → Cameras**. Type each camera's address (its IP address, for example
   `192.168.1.101`). Press **Find the video** and **Check camera control** on each.
   - Spotter works out what make the camera is. If it guesses wrong, choose it next to **Make**.
   - If the video isn't found, the camera's login may not be the factory one: type it in.
   - **Canon** cameras have no factory login. On the camera's web page, add a user under
     **System → Security → User Management** and allow it camera control and video, then type that
     name and password in Spotter. RTP has to be on under **System → Server → RTP**, and the camera
     can't be in standby.
   - **AViPAS AV-2000** models: in the camera's on-screen menu, set the VISCA option to **Over IP**.
   - **Blackmagic** cameras: in Blackmagic Camera Setup, turn on the web media manager under **Network Access** (not the
     secure-only choice). These cameras have no motors, so a person points them; Spotter looks after their color,
     brightness and focus. They don't send Spotter a picture, so there's no video to find.
   - Marshall cameras send their main video at `rtsp://<address>:8557/h264`. After a Marshall
     firmware update, use **Reboot** on the camera's web page, or its focus can stay broken.
2. Set each camera's **Switcher input** (which input it's plugged into on the switcher).
3. Point each camera with the arrows and **Save this view** for the shots you like
   (for example "Band wide", "Leader", "Room", "Pulpit").
4. **Setup → Camera jobs**: choose what each camera does in each part of the service.
5. **Setup → Switcher**: choose who made your switcher and type its address.
   - **Ross Carbonite:** follow the tally steps on that page so Spotter knows which camera is on the screen.
   - **Blackmagic ATEM:** press **Save and connect**. There's nothing to set up on the ATEM, but its network
     port has to be plugged in (USB alone isn't enough). Nobody has tried this on a real ATEM yet, so do it
     with no service running, and [tell us how it went](https://github.com/Surface-Collective-Co/spotter/issues/new?template=switcher-report.yml).
6. **Setup → Recording** (optional): add your HyperDecks and your Web Presenter or Streaming Encoder, or turn on the
   ATEM's own recorder and stream. See
   [Recording and going live](#recording-and-going-live).
7. Once it's working, [tell us how your camera did](https://github.com/Surface-Collective-Co/spotter/issues/new?template=camera-report.yml).
   It helps the next church with the same one.

## During the service
Tap the moment (Worship, Preaching, Announcements, Prayer). Click a person in a camera's picture
to follow them. **Hands Off** lets go of every camera. Joysticks always win.

The **Lyrics** button on the switcher strip mixes Key 1 (the lower-third lyrics) on and off. It
lights up while the lyrics are showing. If someone turned them on at the switcher panel, the
first click lights the button to match, and the next click takes them off. (With an ATEM the button
is always right, whoever turned them on.) A Stream Deck can use
`/key/1/on`, `/key/1/off` or `/key/1/toggle`. Rename it or change its key under
**Setup → Switcher → Extra keyers**.

### Keep lyrics looking right
It's easy to change the lyrics key by accident on the switcher's panel, and hard to see how to put
it back. The usual sign: lyrics glow through the picture like a blend mode instead of sitting
cleanly on top. Turn on **Setup → Switcher → Keep lyrics looking right**, and Spotter puts the key
back whenever lyrics come on and when Worship starts. A **Fix Lyrics** button does it on the spot,
on the Mac and on paired phones (Stream Deck: `/lyrics/fix`). It never turns lyrics on or off.

**On a Blackmagic ATEM:** choose the key your lyrics are on, get them looking right on the screen, and
press **Remember how lyrics look now**. That's all. If someone changes the key while lyrics are up,
Spotter shows a warning and leaves it to you. When you change the look on purpose, press Remember again.
Picture-in-picture and pattern keys have more settings than Spotter can put back. Keys 1 to 4
(upstream) borrow the main mix to fade, so a camera change waits for them; downstream keys don't.
In Stream Deck addresses, downstream keys 1 to 4 are `/key/5` to `/key/8`.

**On a Ross Carbonite:**

1. **Blend:** Normal suits most churches.
2. **Lyrics come in on:** the switcher input your lyrics computer is plugged into. This also fixes a
   wrong source. With tally set up, Spotter then notices lyrics turned on at the switcher's panel.
3. With no service running, set the key's Mode to Additive on the panel, press **Save and try it
   now**, and check that the lyrics look right again.

Spotter can set the key's source and blend by itself, but not its type, transparency, clip, gain or
mask. To cover those too, record them once on the switcher. These steps are from Ross's Carbonite
manual; names differ a little between models, and some panels only record from DashBoard:

1. Get the lyrics looking exactly right, and write down the key's settings.
2. Press **MENU → BANK 1 → START/STOP**. Choose a bank and an empty custom control, then **Record
   Start**.
3. Set up the lyrics key from the beginning, even where it's already right: choose the key, its
   source, its key type, then clip, gain, transparency and mask. Don't press CUT, AUTO TRANS or a
   camera button, and don't add a pause: whatever you press is replayed every time.
4. **Record Stop**. In Spotter, turn on **Also run a recording made on the switcher** and give its
   bank and number.
5. Change the key on purpose, then press **Fix Lyrics** to check the recording, with lyrics off and
   with lyrics on.
6. Store the switcher's setup to a USB drive, so the recording can be brought back if it's erased.

Spotter can't read a Ross key's settings, so if someone changes them while lyrics are already up, press
**Fix Lyrics**.

### Recording and going live
Spotter can run Blackmagic HyperDeck recorders, a Web Presenter or Streaming Encoder, and ATEMs that record or
stream by themselves (such as the Mini Pro and Mini Extreme). Nobody has tried this on real ones yet, so do it first with no service running.

1. In **Setup → Recording**, press **Add a HyperDeck** and type its address, or use **Find devices**. The
   HyperDeck needs its network port connected and remote control turned on.
2. For an ATEM, turn on **Record on the ATEM too**, and **Show a Go live button** if you stream from it. Set the
   disk, streaming service and stream key on the ATEM with Blackmagic's own software. Spotter never reads the key.
3. For a Web Presenter or Streaming Encoder, type its address, or use **Find devices**. It works with any switcher.
   Set the streaming service and stream key with Blackmagic Streaming Setup. Spotter never keeps the key. If you have
   this and a streaming ATEM, **Go live** starts this one.

Press **Record** on the main window when you want to start: it starts every recorder. **Stop** and **Go live** ask
first. Spotter never starts or stops any of them by itself, and closing Spotter leaves them running. It warns you when:

- a part of the service is on and nothing is recording
- a recorder or the live stream stops, and nobody pressed Stop in Spotter
- the disks are filling up (you choose how many minutes before), or have a problem
- the internet is too slow for the live stream (Web Presenter and Streaming Encoder only)
- no sound has come out of the ATEM for 30 seconds (you choose how long, or turn it off if your stream gets its
  sound some other way)
- it's still recording or live 10 minutes after you press **Hands Off**

It works from a paired phone too. On a Stream Deck use `/record/start`, and `/record/stop`, `/stream/start` and
`/stream/stop`, which have to be pressed twice within 5 seconds.

**Moves** are slow camera motions (a push in on the pulpit, a pan across the band) that ease in
and out. Make them under **Setup → Cameras → (a camera) → Moves**: aim the camera with the arrows
or the joystick, press **New move from this view** for the start, aim at the end and press **Use
this view** next to End. Then choose how long it takes and what happens at the end (hold, go back
and forth, or start over). **Try it** works while the camera is off air. The camera's slowest
speed (about 1.3° a second turning; its whole zoom range in about 28 seconds) sets how long a move
can take, so small moves are quick and bigger ones can be slower; Setup shows the range.

Play a move from the camera's **Play a move** menu on the main screen, a Stream Deck
(`/camera/1/move/Pan%20band`, and `/camera/1/stop`), a run-of-show cue (**Get a move ready**), or a
mode's camera job (**Play a move**, starting **when it goes live** or **right away**). Spotter never
jumps a live camera back to a move's start: live, a move plays smoothly from wherever the camera
is. Pause, the joystick or **Let Spotter drive** stop it.

### Following the director's calls
Spotter can listen to the director on comms and follow the calls. Nobody has tried this with real comms yet, so start
with **Listen only** during a rehearsal.

1. Take a spare bodypack or beltpack, put it on the director's channel, and set it to listen only, so nothing
   from the Mac can go back on comms.
2. Plug its headphone output into the Mac. A USB sound adapter with a line input (about $20 to $40) works best. The
   Mac's own headphone jack works too, through a “headphone to mic” (attenuator) cable, because a headphone output is
   far louder than a microphone input. Turn the bodypack's volume down to start.
3. In **Setup → Director's voice**, choose that input and pick **Listen only**. macOS asks once whether Spotter may
   listen and recognize speech: allow both. The level should reach about halfway when the director talks.
4. Check the numbers: the director's “camera two” must be the same camera as Spotter's 2. Change any number, or add
   a name the director uses (“pulpit”).
5. Watch **What Spotter hears** and the line on the main window during a rehearsal. When it's right, choose **Follow calls**.

What it understands: “ready two” (or standby), “take two” (or go), “cut to two”, “dissolve to two”, a plain “take”
for what was readied, “two push in / wider / pan left / tilt up”, “one go to (saved shot)”, “two play (move)”,
“two follow” (back to Spotter), “lyrics in / out” and “fade to black”. A call has to start what someone says, so camera
operators' talk (“two's clear”) does nothing.

What it won't do: move a camera that's live, or one someone is steering; show a camera that might show the
congregation during the invitation; take what's already live. A spoken take turns automatic switching off for that
part of the service. A person at the switcher can still press buttons at any time. The sound is turned into words on the
Mac and is never recorded, saved or sent anywhere.

## Before going live

Open **Service → Pre-service**. Check that each camera has live video and a recent position. Use
**Check control** to ask for its position, and **Check preview tally** to cue it on the Carbonite's
preview bus and wait for tally. A saved shot shows a checkmark when the position matches and
the camera has live video.

Set a recovery wide shot for each mode. If Spotter loses the program camera's picture, speaker,
or tally, the main window offers recovery. **Prepare recovery wide** requires tally to confirm
that the camera is off air. **Take recovery wide** requires live video and a matching position.

Use **Rehearsal mode** to record proposed takes and try the switcher buttons with network
cameras held steady and switcher commands recorded locally. Review events under
**Service → Timeline**. During Worship, **Arm auto-switch** applies to the current session.
Changing modes or losing tally disarms it. Set the minimum time between takes under **Pre-service**.

## Run of show

In **Service → Run of show**, add cues or import a Planning Center Services plan. Use the
service type and plan IDs and a Planning Center personal access token. Spotter uses the
token for that import and discards it. Assign cues a mode and optional saved shot. Use
**Run cue** or **Skip** on the main window to advance the list. Preset preparation requires
tally to confirm the camera is off air.

For ProPresenter, enable networking in its Settings and enter the address and port shown
there in **Service → Run of show**. Click **Connect to ProPresenter** to see the active slide
before enabling automation. To set up a cue, show the intended slide in ProPresenter and
click **Link current ProPresenter slide** on that cue. You can also enter a title and
zero-based slide index by hand.

Turn on **Follow matching slides for the current service**. Only a later matching slide
change runs the next cue. After a disconnect, Spotter reads the current slide before acting
on another change. If Spotter can't prepare a shot, the cue stays next so you can retry or
skip it. **Hands Off** disarms slide following. Title keyword rules apply when slide
following is off, and a title that matches multiple modes leaves the current mode in place.

If the switcher has a dedicated lyrics key, you can choose it under **Setup → Automation**.
Spotter cues that key when entering or leaving Worship. Leave the setting blank if the
switcher operator handles lyrics.

## Trying it at home
Setup → Cameras → **Add camera → Practice camera** uses the Mac's own camera. Walk around in
front of it and watch Spotter follow you.
