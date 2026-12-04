#!/usr/bin/env python3
"""Stream a regular file through native SHA-256 with byte-based progress."""
import hashlib
import os
import stat
import sys
import time

CHUNK = 8 * 1024 * 1024


def signature(st):
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)


def duration(seconds):
    seconds = max(0, int(seconds))
    return f"{seconds // 3600:02d}:{seconds // 60 % 60:02d}:{seconds % 60:02d}"


def digest(path):
    terminal = sys.stderr.isatty()
    interval = 0.5 if terminal else 5.0
    hasher = hashlib.sha256()
    with open(path, "rb", buffering=0) as stream:
        before = os.fstat(stream.fileno())
        if not stat.S_ISREG(before.st_mode) or before.st_size <= 0:
            raise ValueError("expected a nonempty regular file")
        total = before.st_size
        start = time.monotonic()
        last = start
        done = 0
        buffer = bytearray(CHUNK)
        view = memoryview(buffer)

        def report(now, final=False):
            elapsed = max(now - start, 1e-9)
            rate = done / elapsed
            fraction = min(done / total, 1.0)
            width = 24
            filled = int(fraction * width)
            bar = "#" * filled + "-" * (width - filled)
            eta = duration((total - done) / rate) if rate else "--:--:--"
            line = (f"[{bar}] {100 * fraction:6.2f}% | "
                    f"{done / 1e9:.2f}/{total / 1e9:.2f} GB | "
                    f"{rate / 1e6:.1f} MB/s | ETA {eta}")
            ending = "\n" if final or not terminal else ""
            print(("\r" if terminal else "") + line, end=ending,
                  file=sys.stderr, flush=True)

        report(start)
        try:
            while True:
                count = stream.readinto(buffer)
                if not count:
                    break
                hasher.update(view[:count])
                done += count
                if done > total:
                    raise ValueError("file grew during verification")
                now = time.monotonic()
                if now - last >= interval and done < total:
                    report(now)
                    last = now
            if (done != total or signature(os.fstat(stream.fileno())) != signature(before)
                    or signature(os.stat(path)) != signature(before)):
                raise ValueError("file changed during verification")
            report(time.monotonic(), final=True)
        except BaseException:
            if terminal:
                print(file=sys.stderr, flush=True)
            raise
    return hasher.hexdigest()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: sha256-progress.py FILE")
    try:
        print(digest(sys.argv[1]))
    except KeyboardInterrupt:
        print("Verification cancelled; no files changed.", file=sys.stderr)
        sys.exit(130)
    except (OSError, ValueError) as exc:
        print(f"Verification failed: {exc}", file=sys.stderr)
        sys.exit(1)
