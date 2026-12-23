"""Appine mode lives beside the root + LXC mode without changing it (docs/127; Kevin, #rungic 4030732b):
the release never rebuilds Appine and no Rungic package installs files from packages/appine."""
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]


def test_the_lxc_release_takes_nothing_from_appine():
    # covers: install.appine-mode/E4
    rebuilt = json.loads((ROOT / "release/packages.json").read_text())["rebuilt"]
    assert [name for name, entry in rebuilt.items()
            if "appine" in name or str(entry.get("source", "")).startswith("packages/appine")] == []
    for package in sorted(ROOT.glob("packaging/*/package.json")):
        paths = json.loads(package.read_text()).get("paths", [])
        assert [p for p in paths if p.startswith("packages/appine")] == [], package
