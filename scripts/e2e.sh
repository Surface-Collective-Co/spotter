#!/bin/bash
# End-to-end check with no real hardware:
#   pretend camera (VISCA + video) -> mediamtx RTSP server -> Spotter's own receiver,
#   person detection and follow logic -> VISCA moves back to the pretend camera.
# Needs: ffmpeg and mediamtx (brew install ffmpeg mediamtx), and a video of a person
# (pass its path as the first argument, or set SPOTTER_TEST_CLIP).
# E2E_MAKE picks the pretend camera: marshall (default), avipas, avipas2000 or canon.
set -euo pipefail
cd "$(dirname "$0")/.."

CLIP="${1:-${SPOTTER_TEST_CLIP:-}}"
if [ -z "$CLIP" ] || [ ! -f "$CLIP" ]; then
  echo "e2e: skipped (give a video of a person speaking on a stage: scripts/e2e.sh clip.mp4)"
  exit 0
fi
command -v mediamtx >/dev/null || { echo "e2e: needs mediamtx (brew install mediamtx)"; exit 1; }

RTSP_PORT=18554
VISCA_PORT=15238
MAKE=(--make "${E2E_MAKE:-marshall}" --control-port 18080 --login spotter:pretend)
# The pretend Canon turns at a real head's speeds (the others are several times faster), so its
# person walks at a real pace: about 1 m/s on a stage 10 m away.
WALK=16; [ "${E2E_MAKE:-}" = canon ] && WALK=24
WORK="$(mktemp -d)"
cleanup() { kill ${SIM_PID:-} ${MTX_PID:-} 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

cat > "$WORK/mediamtx.yml" <<EOF
logLevel: error
rtspAddress: 127.0.0.1:$RTSP_PORT
rtspTransports: [tcp]
rtmp: no
hls: no
webrtc: no
srt: no
api: no
metrics: no
pprof: no
playback: no
paths:
  all_others:
EOF

swift build -c release --product spotter-sim >/dev/null
SIM=.build/release/spotter-sim

# Keep MediaMTX's generated certificates in the disposable test directory.
(cd "$WORK" && exec mediamtx mediamtx.yml) & MTX_PID=$!
sleep 1
"$SIM" camera "${MAKE[@]}" --walk-seconds $WALK --visca-port $VISCA_PORT --rtsp "rtsp://127.0.0.1:$RTSP_PORT/cam1" --video "$CLIP" > "$WORK/camera.log" 2>&1 & SIM_PID=$!
sleep 4

set +e
"$SIM" watch "${MAKE[@]}" --rtsp "rtsp://127.0.0.1:$RTSP_PORT/cam1" --visca-port $VISCA_PORT --seconds "${E2E_SECONDS:-25}"
RESULT=$?
set -e
echo "--- pretend camera log ---"
cat "$WORK/camera.log"
exit $RESULT
