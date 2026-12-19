"""Install Cloudy's pinned Caramel-2 assets or stream local 48 kHz audio to Yap."""
import hashlib
import json
import os
from pathlib import Path
import select
import signal
import struct
import sys
import time

REVISION = "c9d3330b16626cbbf49339387c67386326aed792"
FILES = {
    "LICENSE": "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
    "NOTICE": "fbcaaf333db910e44f017df16ef68cc35e75f0e822a4a09b4f06dd9e67404ce1",
    "caramel.py": "d9950fcaf615df64dcf381fb87fc3a3ec9d662c6e0141121a87ee43009bae47b",
    "config.json": "8e1d5c0363d9cc824d7ac4030c7e67234c4a518566d9ad15b9275b634d2b937e",
    "tokenizer.json": "f8984687e4a92a3503d521396d454b7d68e9fdaab2a0288eb3536c7c1aa4bc20",
    "voices.safetensors": "d7d9b56e15e1a2be6a4200cfae415a86f3c91ef6122a85a1a35ff747dd6f76f1",
    "vocoder.safetensors": "ca9f684d651c06ce388a091300afac81675102c10a11b39f4454adc721fe1e73",
    "model.safetensors": "8b450164f911c252e4bf3c6814acc4baf7c1c77d9c991fa0c129da07a87ff08a",
}
FILE_SIZES = {
    "LICENSE": 11358,
    "NOTICE": 517,
    "caramel.py": 41900,
    "config.json": 4171,
    "tokenizer.json": 3676772,
    "voices.safetensors": 1789343,
    "vocoder.safetensors": 182957428,
    "model.safetensors": 2201743416,
}
CURL_BIN = "/usr/bin/curl"
POLL_INTERVAL = 0.25


def emit_progress(stage, **fields):
    payload = {"stage": stage}
    payload.update(fields)
    sys.stdout.write("YAP_PROGRESS " + json.dumps(payload, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def verified(path, name):
    if not path.is_file():
        return False
    with path.open("rb") as src:
        return hashlib.file_digest(src, "sha256").hexdigest() == FILES[name]


class _InstallCancelled(BaseException):
    def __init__(self, signum):
        super().__init__(f"Interrupted by signal {signum}")
        self.signum = signum


def _file_size(path):
    try:
        return path.stat().st_size
    except OSError:
        return 0


def install(root):
    import subprocess

    file_names = list(FILES.keys())
    file_count = len(file_names)
    expected_sizes = {name: FILE_SIZES.get(name, 0) for name in file_names}
    completed_bytes = 0
    ewma_speed = 0.0
    active_proc = None

    def terminate_active():
        nonlocal active_proc
        proc = active_proc
        if proc is None:
            return
        if proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                    proc.wait(timeout=2.0)
                except (OSError, subprocess.TimeoutExpired):
                    pass
            except OSError:
                pass
        active_proc = None

    def handle_signal(signum, _frame):
        signal.signal(signum, signal.SIG_IGN)
        proc = active_proc
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
            except OSError:
                pass
        raise _InstallCancelled(signum)

    prev_sigterm = signal.signal(signal.SIGTERM, handle_signal)
    prev_sigint = signal.signal(signal.SIGINT, handle_signal)

    def current_totals(name, partial_bytes):
        expected = expected_sizes.get(name, 0)
        extra = max(0, partial_bytes - expected)
        total = sum(expected_sizes.values()) + extra
        downloaded = completed_bytes + partial_bytes
        if total > 0:
            fraction = min(1.0, max(0.0, downloaded / total))
        else:
            fraction = 0.0
        return downloaded, total, fraction

    def download_with_progress(command, name, file_index, partial):
        nonlocal active_proc, ewma_speed

        prev_bytes = _file_size(partial)
        prev_time = time.monotonic()

        def emit_tick(part_bytes):
            downloaded, total, fraction = current_totals(name, part_bytes)
            emit_progress(
                "download",
                file=name,
                fileIndex=file_index,
                fileCount=file_count,
                bytesDownloaded=downloaded,
                totalBytes=total,
                speedBytesPerSec=round(ewma_speed, 1),
                fraction=round(fraction, 6),
                detail=f"Downloading {name}…",
            )

        emit_tick(prev_bytes)
        proc = subprocess.Popen(command, stdout=subprocess.DEVNULL)
        active_proc = proc
        try:
            while True:
                try:
                    rc = proc.wait(timeout=POLL_INTERVAL)
                    done = True
                except subprocess.TimeoutExpired:
                    rc = None
                    done = False

                now = time.monotonic()
                cur_bytes = _file_size(partial)
                dt = now - prev_time
                delta = cur_bytes - prev_bytes
                if dt >= 0.1:
                    if delta >= 0:
                        inst_speed = delta / dt
                        ewma_speed = inst_speed if ewma_speed <= 0 else (0.25 * inst_speed + 0.75 * ewma_speed)
                    prev_bytes = cur_bytes
                    prev_time = now

                emit_tick(cur_bytes)
                if done:
                    return rc
        finally:
            terminate_active()

    try:
        for file_index, name in enumerate(file_names, start=1):
            path = root / name
            if path.is_file():
                if _file_size(path) >= 1_000_000:
                    downloaded, total, fraction = current_totals(name, _file_size(path))
                    emit_progress(
                        "verify",
                        file=name,
                        fileIndex=file_index,
                        fileCount=file_count,
                        bytesDownloaded=downloaded,
                        totalBytes=total,
                        fraction=round(fraction, 6),
                        detail=f"Verifying {name}…",
                    )
                if verified(path, name):
                    actual = _file_size(path)
                    expected_sizes[name] = actual
                    completed_bytes += actual
                    continue

            partial = root / (name + ".part")
            expected = expected_sizes.get(name, 0)
            partial_already_verified = False
            if partial.is_file() and (expected == 0 or _file_size(partial) == expected):
                part_bytes = _file_size(partial)
                if part_bytes >= 1_000_000:
                    downloaded, total, fraction = current_totals(name, part_bytes)
                    emit_progress(
                        "verify",
                        file=name,
                        fileIndex=file_index,
                        fileCount=file_count,
                        bytesDownloaded=downloaded,
                        totalBytes=total,
                        fraction=round(fraction, 6),
                        detail=f"Verifying {name}…",
                    )
                if verified(partial, name):
                    partial_already_verified = True
                elif expected > 0:
                    partial.unlink(missing_ok=True)

            if not partial_already_verified:
                command = [CURL_BIN, "-q", "--fail", "--silent", "--show-error",
                           "--location", "--proto", "=https", "--retry", "3",
                           "--connect-timeout", "20", "--speed-limit", "1024", "--speed-time", "90",
                           "--output", str(partial),
                           f"https://huggingface.co/naklecha/caramel-2/resolve/{REVISION}/{name}"]
                rc = download_with_progress(command + ["--continue-at", "-"], name, file_index, partial)
                if rc == 33:  # Server refused a range request.
                    rc = download_with_progress(command, name, file_index, partial)
                if rc != 0:
                    raise subprocess.CalledProcessError(rc, command)

                part_bytes = _file_size(partial)
                downloaded, total, fraction = current_totals(name, part_bytes)
                emit_progress(
                    "verify",
                    file=name,
                    fileIndex=file_index,
                    fileCount=file_count,
                    bytesDownloaded=downloaded,
                    totalBytes=total,
                    fraction=round(fraction, 6),
                    detail=f"Verifying {name}…",
                )
                if not verified(partial, name):
                    partial.unlink(missing_ok=True)
                    raise ValueError(f"Caramel download verification failed for {name}")
            partial.replace(path)
            actual = _file_size(path)
            expected_sizes[name] = actual
            completed_bytes += actual

        emit_progress("warmup", detail="Verifying Caramel-2 runtime…")
        load_engine(root)
        (root / "ready").write_text(REVISION)
        emit_progress("ready", detail="Caramel-2 is ready.")
    except _InstallCancelled as exc:
        terminate_active()
        raise SystemExit(128 + exc.signum)
    finally:
        terminate_active()
        signal.signal(signal.SIGTERM, prev_sigterm)
        signal.signal(signal.SIGINT, prev_sigint)


def load_engine(root):
    # Execute only the verified source, never arbitrary modules from the weights directory.
    from types import ModuleType
    path = root / "caramel.py"
    source = path.read_bytes()
    if hashlib.sha256(source).hexdigest() != FILES[path.name]:
        raise ValueError("Unexpected Caramel runtime")
    module = ModuleType("caramel")
    module.__file__ = str(path)
    exec(compile(source, str(path), "exec"), module.__dict__)
    # The model accepts a parenthesized style prefix. Keep the vocabulary
    # local and fixed. Text from the clipboard never becomes a style prompt.
    module.STYLES.update({
        "conversational": "matter-of-fact, conversational and brisk",
        "casual": "speaking a little faster, casually",
        "plain": "speaking plainly at a brisk pace",
    })
    return module.CaramelEngine(root)


def chunks(model, request):
    import mlx.core as mx
    voice, tone, text = request["voice"], request["tone"], request["text"]
    if not text.strip() or len(text.encode()) > 1024:
        raise ValueError("Invalid phrase length")
    if voice not in ("female", "male") or tone not in ("normal", "conversational", "casual", "plain"):
        raise ValueError("Unknown voice or tone")
    state, pending = {}, []
    # Same streaming decoder as upstream, with the per-phrase tone exposed.
    for patch in model._patches(text, "caramel-2-" + voice, 697, 7, tone, "cosine125_180"):
        pending.append(patch)
        if len(pending) == 2:
            yield model.vocoder.decode(mx.concatenate(pending, axis=1), state)
            pending.clear()
    if pending:
        yield model.vocoder.decode(pending[0], state)


def serve(root):
    import numpy as np
    model = load_engine(root)
    src, dst = sys.stdin.buffer, sys.stdout.buffer

    def send(data):
        dst.write(struct.pack("<I", len(data)) + data)
        dst.flush()

    while select.select([src], [], [], 30)[0]:
        header = src.read(4)
        if len(header) != 4:
            return
        size, = struct.unpack("<I", header)
        if not 0 < size <= 32768:
            return
        gain = None
        for block in chunks(model, json.loads(src.read(size))):
            if not np.isfinite(block).all():
                return
            # Some styles are very soft. Use one conservative gain per phrase
            # so quiet syllables and pauses do not cause volume pumping.
            if gain is None:
                rms = float(np.sqrt(np.mean(np.square(block))))
                gain = min(2, max(0.75, 0.065 / max(0.001, rms)))
            audio = block * gain
            peaks = np.abs(audio) > 0.9
            audio[peaks] = np.sign(audio[peaks]) * (0.9 + 0.1 * np.tanh((np.abs(audio[peaks]) - 0.9) * 10))
            send(audio.astype("<f4").tobytes())
            if src.read(1) != b"\x01":
                break
        send(b"")


if __name__ == "__main__":
    os.umask(0o077)
    directory = Path(sys.argv[1])
    if sys.argv[2:] == ["--install"]:
        install(directory)
    else:
        serve(directory)
