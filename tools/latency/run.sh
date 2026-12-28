#!/bin/bash
# Measures how long a soundboard press takes to reach what others hear (EasyBoard_Mic), the
# soundboard-only input (EasyBoard_Sink) and what you hear (the local output). Linux only.
#
# It starts its own private PipeWire + WirePlumber + PulseAudio server (no sound card is touched, your
# own audio and your own EasyBoard are left alone) and a private EasyBoard on it, plays a short click
# and listens for it. Needs: pipewire, pipewire-pulse, wireplumber, pactl, parec, python3.
#
# Usage: tools/latency/run.sh [path/to/easyboard] [runs]
# Environment: LOAD=3 runs that many busy programs next to it (run the whole script under `taskset -c 6,7` to
# keep them on two cores: a busy computer is when a thread that is a little late makes the microphone crackle);
# FORCE_QUANTUM=256 runs the private graph in steps of 256 frames (a small quantum is what a USB
# microphone or EasyEffects asks for: it used to make EasyBoard Mic crackle); ONLY_GLITCH=1 skips the latency runs.
# After the glitch runs, the dropouts PipeWire counted on the EasyBoard nodes are listed (ERR).
set -u
EB="${1:-$(cd "$(dirname "$0")/../.." && pwd)/target/release/easyboard}"
RUNS="${2:-15}"
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
mkdir -p "$T/rt" "$T/home/.config/easyboard" "$T/home/.config/wireplumber/wireplumber.conf.d" "$T/snd"
chmod 700 "$T/rt"
PIDS=()
cleanup() { [ -n "${KEEP_LOG:-}" ] && { echo "--- eb.log"; tail -30 "$T/eb.log"; }; for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; sleep 1; rm -rf "$T"; }
trap cleanup EXIT

# a private server: PIPEWIRE_REMOTE / DBUS are cleared so nothing reaches the real one
priv() { env -u DBUS_SESSION_BUS_ADDRESS -u PIPEWIRE_REMOTE -u PULSE_SERVER \
  HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" \
  XDG_STATE_HOME="$T/home/.local/state" XDG_RUNTIME_DIR="$T/rt" "$@"; }

cat > "$T/home/.config/wireplumber/wireplumber.conf.d/10-private.conf" <<'EOF'
wireplumber.profiles = {
  main = {
    monitor.alsa = disabled
    monitor.alsa-midi = disabled
    monitor.bluez = disabled
    monitor.bluez-midi = disabled
    monitor.libcamera = disabled
    monitor.v4l2 = disabled
    support.dbus = disabled
    support.reserve-device = disabled
  }
}
EOF

# (for the background programs: exec, so the process id we keep is the program's own)
privbg() { exec env -u DBUS_SESSION_BUS_ADDRESS -u PIPEWIRE_REMOTE -u PULSE_SERVER \
  HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" \
  XDG_STATE_HOME="$T/home/.local/state" XDG_RUNTIME_DIR="$T/rt" "$@"; }
privbg pipewire >"$T/pw.log" 2>&1 & PIDS+=($!); sleep 1.5
privbg pipewire-pulse >"$T/pwp.log" 2>&1 & PIDS+=($!); sleep 1.5
privbg wireplumber >"$T/wp.log" 2>&1 & PIDS+=($!); sleep 3
for _ in $(seq 1 "${LOAD:-0}"); do ( while :; do :; done ) & PIDS+=($!); done
[ -n "${FORCE_QUANTUM:-}" ] && priv pw-metadata -n settings 0 clock.force-quantum "$FORCE_QUANTUM" >/dev/null
priv pactl load-module module-null-sink sink_name=out >/dev/null
priv pactl set-default-sink out
priv pactl load-module module-pipe-source file="$T/fakemic.fifo" source_name=fakemic format=float32le rate=48000 channels=2 >/dev/null

python3 - "$T" <<'EOF'
import wave, math, struct, json, sys
T = sys.argv[1]
def wav(path, secs):
    w = wave.open(path, 'wb'); w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
    fr = bytearray()
    for i in range(int(48000 * secs)):
        v = int(26000 * math.sin(2 * math.pi * 1000 * i / 48000)) if i < 480 else 0   # a 10 ms click
        fr += struct.pack('<hh', v, v)
    w.writeframes(bytes(fr)); w.close()
wav(T + '/snd/click.wav', 0.2)
# a tone of exactly 1000 whole cycles per second, so it loops without a seam
w = wave.open(T + '/snd/tone.wav', 'wb'); w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
fr = bytearray()
for i in range(48000):
    v = int(16000 * math.sin(2 * math.pi * 1000 * i / 48000)); fr += struct.pack('<hh', v, v)
w.writeframes(bytes(fr)); w.close()
import subprocess, shutil
if shutil.which("ffmpeg"):   # a 90 s tone as MP3: long sounds are decoded while they play
    subprocess.run(["ffmpeg", "-v", "quiet", "-y", "-f", "lavfi", "-i", "sine=frequency=1000:duration=90:sample_rate=48000",
                    "-af", "volume=4", "-ac", "2", "-b:a", "192k", T + "/snd/long.mp3"])
json.dump({"setup_done": True, "input_device": "fakemic", "mix_mic": True,
           "sounds": [{"id": "00", "name": "click", "path": T + "/snd/click.wav"},
                      {"id": "01", "name": "tone", "path": T + "/snd/tone.wav", "loop": True},
                      {"id": "02", "name": "long", "path": T + "/snd/long.mp3"}]},
          open(T + '/home/.config/easyboard/config.json', 'w'))
EOF

env -i HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" \
  XDG_RUNTIME_DIR="$T/rt" EASYBOARD_VIRTUAL="${EASYBOARD_VIRTUAL:-}" USER=latency PATH=/usr/bin PULSE_SINK=out \
  QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$EB" >"$T/eb.log" 2>&1 & PIDS+=($!)
sleep 6
[ -z "${ONLY_GLITCH:-}" ] && for src in EasyBoard_Mic EasyBoard_Sink out.monitor; do
  echo "=== $src"
  priv python3 "$HERE/measure.py" "$src" 00 "$RUNS" latency | tail -1
done
if [ -n "${SINK_REPEAT:-}" ]; then   # debugging: the Sink test over and over in one instance
  for n in $(seq 1 "$SINK_REPEAT"); do
    r=$(priv python3 "$HERE/glitch.py" EasyBoard_Sink ${GLITCH_SECS:-10} latency 01 | cut -c1-100)
    echo "sink run $n: $r"
    case "$r" in *" 0 dropouts"*) ;; *) priv pw-top -b -n 2 2>&1 | tail -25; priv pw-dump 2>/dev/null | python3 -c "
import json,sys
for o in json.load(sys.stdin):
    p=o.get('info',{}).get('props',{})
    if 'EasyBoard' in str(p.get('node.name','')) or 'pw-cat' in str(p.get('application.name','')): print(o['id'], p.get('node.name'), p.get('node.latency'), p.get('node.rate'), o['info'].get('state'), {k:v for k,v in p.items() if 'quantum' in k or 'clock' in k or 'driver' in k})
";;
    esac
  done
fi
echo "=== glitches (a looping tone for 15 s)"
priv python3 "$HERE/glitch.py" out.monitor ${GLITCH_SECS:-15} latency 01
for src in EasyBoard_Mic EasyBoard_Sink; do
  priv python3 "$HERE/glitch.py" "$src" ${GLITCH_SECS:-15} latency 01
done
if [ -f "$T/snd/long.mp3" ]; then
  echo "=== a 90 s MP3 (long: decoded while it plays): first press, then glitches"
  priv python3 "$HERE/measure.py" EasyBoard_Mic 02 4 latency | grep -E "cold|run  0"
  priv python3 "$HERE/glitch.py" EasyBoard_Mic ${GLITCH_SECS:-15} latency 02
fi
echo "=== dropouts PipeWire counted (ERR)"
priv pw-top -b -n 2 2>&1 | tail -30 | grep -E "ERR|EasyBoard|pw-cat" | cut -c1-120
