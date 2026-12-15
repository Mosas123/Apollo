#!/usr/bin/env python3
"""Verify the current app's renderer dependency graph; historical docs excluded."""
import re
import subprocess
import sys
from pathlib import Path

def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)

def source_gate():
    tracked = run("git", "ls-files", "--", "Apollo", "ApolloTube", "Apollo.xcodeproj").splitlines()
    forbidden = re.compile(r"\b(?:Libmpv|MPVKit|mpv_[A-Za-z0-9_]+|withMpv|MpvVideoView|MpvVideoUIView|bypassApolo|apoloBetaEnabled|apoloRadioBetaEnabled|apoloPodcastsBetaEnabled|combineVideoAndAudio|resolveMuxedURL|resolveVideoOnlyURL|resolveVideoStream)\b|edl://", re.I)
    hits = []
    scanned = 0
    for name in tracked:
        path = Path(name)
        if path.suffix not in {".swift", ".pbxproj", ".resolved"}:
            continue
        scanned += 1
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            # Historical descriptive comments are not executable renderer dependencies.
            if path.suffix == ".swift" and line.lstrip().startswith("//"):
                continue
            if forbidden.search(line):
                hits.append(f"{name}:{number}: {line.strip()}")
    if Path("Apollo/Audio/VideoPlayerView.swift").exists():
        hits.append("old renderer view remains")
    if hits:
        raise SystemExit("\n".join(hits))
    print(f"AUDIO_ONLY_SOURCE_PASS files={scanned}")

def binary_gate(app):
    app = Path(app)
    assert app.is_dir(), app
    binary_count = 0
    bad = re.compile(r"\bmpv_[A-Za-z0-9_]+\b|_mpv_[A-Za-z0-9_]+\b|libmpv|mpvkit", re.I)
    for p in app.rglob("*"):
        if p.is_symlink() or not p.is_file():
            continue
        if bad.search(p.name):
            raise SystemExit(f"retired renderer file: {p}")
        if "Mach-O" not in run("file", "-b", str(p)):
            continue
        binary_count += 1
        deps = run("otool", "-L", str(p))
        symbols = run("xcrun", "nm", "-m", str(p))
        if bad.search(deps) or bad.search(symbols):
            raise SystemExit(f"retired renderer dependency/symbol: {p}")
    assert binary_count > 0, "no Mach-O binary inspected"
    print(f"AUDIO_ONLY_BINARY_PASS mach_o={binary_count}")

if __name__ == "__main__":
    source_gate()
    if len(sys.argv) == 2:
        binary_gate(sys.argv[1])
