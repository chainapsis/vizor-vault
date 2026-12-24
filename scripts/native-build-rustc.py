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


def cache_environment(source_root, environment):
    """Leave this checkout's path out of sccache's key, so checkouts share compiled crates.

    A crate that reads its own folder through env! keeps the path in its key. Otherwise it could
    be handed a build that points at another checkout's files.
    """
    path = Path(source_root).absolute()
    roots = dict.fromkeys((str(path), str(path.resolve())))
    return dict(environment, SCCACHE_BASEDIRS=os.pathsep.join(roots),
                SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS="CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH")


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
    os.execvpe(command[0], command, cache_environment(root, os.environ))


if __name__ == "__main__":
    main()
