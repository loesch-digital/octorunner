"""Stage the static Pages site with the shared app screenshots."""

from pathlib import Path
import shutil
import sys


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    output = Path(sys.argv[1])
    shutil.copytree(root / "website", output)
    for filename in ("dashboard.png", "runner-pools.png"):
        shutil.copyfile(root / "docs/assets/app-screens" / filename, output / "assets" / filename)
