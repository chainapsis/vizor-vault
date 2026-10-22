#!/usr/bin/env python3
"""Append native path mappings after Cargo has resolved its compiler flags."""

import os
from pathlib import Path
import sys


def remap_flags(source_root, environment):
    cargo_home = environment.get("CARGO_HOME") or str(Path.home() / ".cargo")
    mappings = {}
    for original, destination in (
        (source_root, "/vizor-offline/source"), (cargo_home, "/cargo")
    ):
        path = Path(original).absolute()
        for candidate in (path, path.resolve()):
            mappings[str(candidate)] = destination

    # rustc applies the last matching mapping; keep a nested root more specific.
    flags = []
    for original in sorted(mappings, key=lambda value: (len(value), value)):
        flags.extend(("--remap-path-prefix", original + "=" + mappings[original]))
    return flags


def main():
    if len(sys.argv) < 2:
        raise SystemExit("Cargo must supply the compiler command")
    root = Path(__file__).absolute().parents[1]
    command = sys.argv[1:] + remap_flags(root, os.environ)
    inherited = os.environ.get("VAULT_NATIVE_INHERITED_RUSTC_WRAPPER")
    if inherited:
        if Path(inherited).absolute() == Path(__file__).absolute():
            raise SystemExit("The native compiler wrapper cannot wrap itself")
        command.insert(0, inherited)
    os.execvpe(command[0], command, os.environ)


if __name__ == "__main__":
    main()
