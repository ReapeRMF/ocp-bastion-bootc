"""Enforce /home/box/shared-docs/policies/do-not-publish.md across the entire repo."""

from __future__ import annotations

import re
from pathlib import Path

BANNED_LITERALS = [
    "dstratfo",
    "setofkings",
    "mirrorpull",
    "mirrorpush",
    "edge-vault-id",
    "edge-vault.pass",
    "firewalker",
    "192.168.41.",
]

BANNED_REGEXES = [
    re.compile(r"BEGIN [A-Z ]*PRIVATE KEY"),
    re.compile(r"\b192\.168\.\d+\.\d+\b"),
    re.compile(r"\b172\.(1[6-9]|2\d|3[01])\.\d+\.\d+\b"),
    re.compile(r"@redhat\.com\b", re.IGNORECASE),
    re.compile(r"@gmail\.com\b", re.IGNORECASE),
]


def test_zero_do_not_publish_violations(repo_root: Path) -> None:
    violations: list[str] = []
    for path in sorted(repo_root.rglob("*")):
        if not path.is_file():
            continue
        if ".git" in path.parts or ".pytest_cache" in path.parts or "__pycache__" in path.parts:
            continue
        if path.name == "test_do_not_publish.py":
            continue
        text = path.read_text(encoding="utf-8", errors="ignore")
        rel = path.relative_to(repo_root)
        for lit in BANNED_LITERALS:
            if lit.lower() in text.lower():
                violations.append(f"{rel}: contains banned literal {lit!r}")
        for regex in BANNED_REGEXES:
            if regex.search(text):
                violations.append(f"{rel}: matches banned pattern {regex.pattern!r}")

    assert not violations, "do-not-publish violations found:\n" + "\n".join(violations)
