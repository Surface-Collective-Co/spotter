# Spotter relay

Lets paired phones (off the church network) and Claude reach a Spotter Mac. The Mac never accepts
connections from the internet: it reaches out to the relay, asks "anything for me?", answers each
request and posts the answer back. The relay only passes requests along; every check (phone keys,
Claude sign-in, what may move) happens on the Mac.

One file, plain Node 22+, no packages.

```
PORT=8080 DATA_DIR=./relay-data PUBLIC_BASE=https://relay.example.org node relay/relay.mjs
```

- `PUBLIC_BASE`: the address people reach it at. Put it behind HTTPS (Caddy, nginx, a tunnel).
  Long waits (about 25 seconds) are normal, so allow 60-second reads and don't buffer responses.
- `DATA_DIR`: where it keeps its list of Spotters (only hashes of their secrets).
- `REGISTRATION`: who may sign up. `once` (the default) takes only the first Spotter, so the relay
  serves your church alone. `closed` takes nobody new. Use `open` only if every Spotter on the relay
  trusts the others: they all share one web address, so one of them could put up a page there that
  reads the other churches' phone keys. To move your Spotter to a new Mac, delete `sites.json` in
  `DATA_DIR` and restart the relay.

Whoever runs a relay can see what passes through it (camera pictures, button presses, sign-ins),
which is why each church should run its own.

`server/docker-compose.yml` and `server/Caddyfile` run it in Docker next to an update server.

In Spotter: **Setup → Phone → Use from anywhere**, type the relay's address, and press
**Use this relay**.
