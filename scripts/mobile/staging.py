"""Publish only the same bytes that went through artifact inspection."""
import hashlib
import os
from pathlib import Path
import shutil
import tempfile


def digest(file):
    result = hashlib.sha256()
    with file.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.digest()


def stage(source, destination, expected):
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        copy = Path(temp) / destination.name
        shutil.copyfile(source, copy)
        if digest(copy) != expected:
            raise ValueError("Artifact changed during inspection")
        os.link(copy, destination)
