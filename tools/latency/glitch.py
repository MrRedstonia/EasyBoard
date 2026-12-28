#!/usr/bin/env python3
"""Plays a looping 1 kHz tone (sound 01) and records it from a PulseAudio source for a while, then counts
dropouts and jumps (a clean tone has neither). Usage: glitch.py SOURCE [SECONDS] [USER] [SOUND ID]"""
import array, socket, subprocess, sys, time

src = sys.argv[1]
secs = float(sys.argv[2]) if len(sys.argv) > 2 else 15
user = sys.argv[3] if len(sys.argv) > 3 else "latency"
sid = sys.argv[4] if len(sys.argv) > 4 else "01"
RATE = 48000

def cmd(line):
    s = socket.socket(socket.AF_UNIX); s.connect(b"\0" + ("easyboard-%s.sock" % user).encode())
    s.sendall((line + "\n").encode()); r = s.makefile().readline().strip(); s.close(); return r

p = subprocess.Popen(["parec", "-d", src, "--format=float32le", f"--rate={RATE}", "--channels=2", "--latency-msec=20", "--raw"],
                     stdout=subprocess.PIPE, bufsize=0)
time.sleep(0.5); cmd("stop"); cmd("play " + sid)
data = bytearray(); end = time.monotonic() + secs
while time.monotonic() < end:
    data += p.stdout.read(65536)
p.terminate(); cmd("stop")
a = array.array("f"); a.frombytes(bytes(data[: len(data) // 4 * 4]))
left = a[0::2]
start = next((i for i, x in enumerate(left) if abs(x) > 0.1), len(left))
left = left[start + RATE // 3:]     # from a third of a second after the tone began
jumps = sum(1 for i in range(1, len(left)) if abs(left[i] - left[i - 1]) > 0.2)
quiet = 0; run = 0; where = []
for n, x in enumerate(left):         # a stretch of 1 ms of silence in a tone is a dropout
    if abs(x) < 0.01: run += 1
    else:
        if run > 48: quiet += 1; where.append(round((n - run) / RATE + 0.5, 2))
        run = 0
print(f"{src}: {len(left) / RATE:.1f} s recorded, {jumps} jumps, {quiet} dropouts" + (f" at {where} s" if where else ""))
