"""Stage verified Homebrew arm64_sequoia bottles without changing the host installation."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import subprocess
import shutil
import sys
import tempfile


def verify(path, digest):
    return path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest


def unpack(item):
    name, (version, digest) = item
    archive = cache / digest
    if not verify(archive, digest):
        url = f"https://ghcr.io/v2/homebrew/core/{name.replace('@', '/')}/blobs/sha256:{digest}"
        with tempfile.TemporaryDirectory(dir=cache) as stage:
            temp = Path(stage) / digest
            subprocess.run(["curl", "-fsSL", "--retry", "3", "-H", "Authorization: Bearer QQ==",
                            "-o", str(temp), url], check=True)
            if not verify(temp, digest):
                raise ValueError(f"Invalid SHA-256 for {name}")
            temp.replace(archive)
    subprocess.run(["tar", "-xf", str(archive), "-C", str(root)], check=True)
    (root / "opt" / name).symlink_to(Path("..") / name / version)


cache = Path.home() / "Library/Caches/MSvn/bottles"
cache.mkdir(parents=True, exist_ok=True)
root = Path(sys.argv[1]) / "MSvnBottles"
if root.exists():
    shutil.rmtree(root)
(root / "opt").mkdir(parents=True)
manifest = Path(__file__).with_name("arm64-sequoia.json")
with ThreadPoolExecutor(max_workers=4) as workers:
    list(workers.map(unpack, json.loads(manifest.read_text()).items()))
