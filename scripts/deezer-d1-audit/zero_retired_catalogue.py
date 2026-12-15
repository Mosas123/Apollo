#!/usr/bin/env python3
"""Fail closed on retired catalogue residue in the shipped source/resources and active build configuration."""
import re
import subprocess
from pathlib import Path

paths = subprocess.check_output(["git","ls-files","-z"]).decode().split("\0")
roots = ("Apollo/", "ApolloTube/", "Apollo.xcodeproj/", "languages/", ".github/workflows/")
text_ext = {".swift",".m",".mm",".h",".c",".cpp",".strings",".stringsdict",".xcstrings",".plist",".pbxproj",".xcconfig",".json",".yml",".yaml",".sh",".storyboard",".entitlements",".xml",".resolved",".xcworkspacedata"}
pattern = re.compile(r"spotify|scdn\.co", re.I)
obsolete = re.compile(r"\b(?:CatalogEnrichmentWorker|CatalogMerger|CanonicalTrack|AudioProviderRegistry|transferCatalogPause|continuingCatalogGeneration|catalogResolutionTask|catalogueCarrierSearchQueries|catalogueSharesPerformer|cataloguePerformerKey)\b")
findings = []
scanned = 0
for name in paths:
    if not name or not name.startswith(roots):
        continue
    if pattern.search(name):
        findings.append(f"{name}: retired provider path")
    p = Path(name)
    if p.suffix.lower() not in text_ext and p.name != "Package.resolved":
        continue
    raw = p.read_bytes()
    if raw.startswith((b"\xff\xfe",b"\xfe\xff")):
        data = raw.decode("utf-16")
    else:
        try:
            data = raw.decode("utf-8-sig")
        except UnicodeDecodeError:
            findings.append(f"{name}: could not inspect expected text")
            continue
    scanned += 1
    for i, line in enumerate(data.splitlines(),1):
        if pattern.search(line) or (p.suffix == ".swift" and obsolete.search(line)):
            findings.append(f"{name}:{i}: {line.strip()[:240]}")
print(f"Consolidated cleanup audit: {scanned} text files checked; {len(findings)} findings")
for item in findings:
    print(item)
if findings:
    raise SystemExit("FAIL: unresolved retired catalogue or known dead-code references")
print("PASS: no retired catalogue or known deleted symbols in scanned app/build files")
