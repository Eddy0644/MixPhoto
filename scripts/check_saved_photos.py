"""Inspect the actual simulator photo library, independently of app success labels."""
import json
import sqlite3
import sys
from pathlib import Path

mode, device = sys.argv[1:]
database = Path.home() / "Library/Developer/CoreSimulator/Devices" / device / "data/Media/PhotoData/Photos.sqlite"
with sqlite3.connect(f"file:{database}?mode=ro", uri=True) as connection:
    rows = connection.execute("SELECT ZUUID, ZWIDTH, ZHEIGHT FROM ZASSET WHERE ZTRASHEDSTATE = 0 ORDER BY ZUUID").fetchall()
snapshot = Path("build/photos-before.json")
if mode == "before":
    # New iOS simulators also contain Apple's bundled sample photos.
    assert any(row[1:] == (800, 600) for row in rows), "First fixture missing"
    assert any(row[1:] == (600, 800) for row in rows), "Second fixture missing"
    snapshot.write_text(json.dumps(rows))
else:
    before = json.loads(snapshot.read_text())
    assert all(tuple(row) in rows for row in before), "An original was removed or changed"
    originals = {row[0] for row in before}
    created = [row for row in rows if row[0] not in originals]
    assert len(created) == 2, f"Expected two saved collages, got {created}"
    assert all(max(row[1:]) >= 1024 and max(row[1:]) <= 4096 for row in created), created
    print(f"Verified: all {len(before)} original assets retained, 2 real collages added:", created)
