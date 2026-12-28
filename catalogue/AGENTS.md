# Catalogue: agent brief

ADR 0010 (extensions speak JSON lines, Pilot draws) is the contract, with every amendment; manifest rules are `Sources/PilotCore/Extension.swift`.
A catalogue extension is one self-contained folder. Its programs are Python 3 stdlib only, `#!/usr/bin/env python3`, executable, and run on
macOS's own `/usr/bin/python3` (3.9); they print only protocol lines on stdout and never log item titles, clipboard text or secrets.
Licence: ideas only, never code, from Raycast, Vicinae, ClipBook or Alfred extensions.
The catalogue is `catalogue/`: `extensions/<id>/`, `themes/<id>/` (a theme pack) and `widgets/<id>/` (a widget, its program under the extension rules), one `index.json`.
Each extension's and widget's tests are `catalogue/tests/test_<id>.py` on its harness, shimming `open`, `pbcopy`, `pbpaste` and `gh`. After a change Pilot should offer, bump the
extension's `version` and run `python3 catalogue/scripts/build-index.py`. Once before landing: `python3 catalogue/scripts/check.py && python3 -m unittest discover -s catalogue/tests`,
and again with `PILOT_EXT_PYTHON=/usr/bin/python3`.
