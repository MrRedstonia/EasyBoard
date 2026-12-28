#!/usr/bin/env python3
"""Latency of a soundboard press: from sending `play ID` to EasyBoard until the sound shows up
at a PulseAudio source (EasyBoard_Mic = what others hear, out.monitor = what you hear).
Usage: measure.py SOURCE ID [RUNS] [USER]   (needs a running EasyBoard, parec)"""
import socket, subprocess, sys, threading, time, struct, statistics, array

src, sid = sys.argv[1], sys.argv[2]
runs = int(sys.argv[3]) if len(sys.argv) > 3 else 20
user = sys.argv[4] if len(sys.argv) > 4 else "lat"
RATE, CH = 48000, 2
PARECMS = 5

p = subprocess.Popen(["parec", "-d", src, "--format=float32le", f"--rate={RATE}", f"--channels={CH}",
                      f"--latency-msec={PARECMS}", "--raw"], stdout=subprocess.PIPE, bufsize=0)
events = []   # (arrival time, peak, index of first loud sample, frames in chunk)
lock = threading.Lock()
def reader():
    while True:
        b = p.stdout.read(RATE * CH * 4 // 100)   # up to 10 ms
        if not b: return
        t = time.monotonic()
        n = len(b) // 4
        a = array.array('f'); a.frombytes(b[:n * 4])
        first = next((i for i, x in enumerate(a) if abs(x) > 0.05), -1)
        with lock: events.append((t, first, n // CH))
threading.Thread(target=reader, daemon=True).start()

def cmd(line):
    s = socket.socket(socket.AF_UNIX); s.connect(b"\0" + ("easyboard-%s.sock" % user).encode())
    s.sendall((line + "\n").encode()); r = s.makefile().readline().strip(); s.close(); return r

time.sleep(1.0)
cmd("stop")
res, calls = [], []
for i in range(runs):
    time.sleep(0.6)
    cmd("stop"); time.sleep(0.3)
    with lock: events.clear()
    t0 = time.monotonic()
    r = cmd("play " + sid)
    t1 = time.monotonic()
    time.sleep(0.6)
    with lock: ev = list(events)
    hit = next(((t, f, n) for t, f, n in ev if f >= 0 and t >= t0), None)
    calls.append((t1 - t0) * 1000)
    if hit:
        t, f, n = hit
        # the chunk arrives once it is complete: step back to where the loud sample was
        onset = t - (n - f) / RATE - PARECMS / 1000
        res.append((onset - t0) * 1000)
    else:
        res.append(float("nan"))
    label = "cold" if i == 0 else "warm"
    print(f"run {i:2d} ({label}): reaches {src} after {res[-1]:6.1f} ms   (play command answered after {calls[-1]:5.1f} ms)", flush=True)
cmd("stop"); p.terminate()
ok = [x for x in res[1:] if x == x]
if ok:
    print(f"\n{src}: cold {res[0]:.1f} ms | warm median {statistics.median(ok):.1f} ms, min {min(ok):.1f}, max {max(ok):.1f}  (n={len(ok)}; about +-5 ms)")
