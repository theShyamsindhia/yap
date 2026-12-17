"""Install Cloudy's pinned Caramel-2 assets or stream local 48 kHz audio to Yap."""
import hashlib
import json
import os
from pathlib import Path
import select
import struct
import sys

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


def verified(path, name):
    if not path.is_file():
        return False
    with path.open("rb") as src:
        return hashlib.file_digest(src, "sha256").hexdigest() == FILES[name]


def install(root):
    import subprocess
    for name in FILES:
        path = root / name
        if verified(path, name):
            continue
        partial = root / (name + ".part")
        if not verified(partial, name):
            command = ["/usr/bin/curl", "-q", "--fail", "--silent", "--show-error",
                       "--location", "--proto", "=https", "--retry", "3",
                       "--connect-timeout", "20", "--speed-limit", "1024", "--speed-time", "90",
                       "--output", str(partial),
                       f"https://huggingface.co/naklecha/caramel-2/resolve/{REVISION}/{name}"]
            result = subprocess.run(command + ["--continue-at", "-"])
            if result.returncode == 33:  # Server refused a range request.
                subprocess.run(command, check=True)
            else:
                result.check_returncode()
        if not verified(partial, name):
            partial.unlink(missing_ok=True)
            raise ValueError("Caramel download verification failed")
        partial.replace(path)
    load_engine(root)
    (root / "ready").write_text(REVISION)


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
