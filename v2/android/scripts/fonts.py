"""Export the same offline typefaces and license texts as the iOS workspace."""
import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT.parent / "src/fonts"
MAIN = ROOT / "app/src/main"


def export(check):
    fonts = {
        "MonaSans.ttf": "mona_sans",
        "Oswald.ttf": "oswald",
        "families/BebasNeue-Regular.ttf": "bebas_neue",
        "families/Manrope.ttf": "manrope",
        "families/Outfit.ttf": "outfit",
        "families/Sora.ttf": "sora",
        "families/SpaceGrotesk.ttf": "space_grotesk",
    }
    for weight in ("Regular", "Medium", "SemiBold", "Bold"):
        fonts[f"families/BarlowCondensed-{weight}.ttf"] = "barlow_condensed_" + weight.lower()
    if set(SOURCE.rglob("*.ttf")) != {SOURCE / name for name in fonts}:
        raise SystemExit("Review the mobile font catalog before exporting.")
    targets = {name: MAIN / "res/font" / (resource + ".ttf") for name, resource in fonts.items()}
    targets.update({"LICENSE.txt": MAIN / "assets/fonts/LICENSE.txt",
                    "families/OFL.txt": MAIN / "assets/fonts/OFL.txt"})
    for name, target in targets.items():
        data = (SOURCE / name).read_bytes()
        if check:
            if not target.is_file() or target.read_bytes() != data:
                raise SystemExit("Re-export Android font resource " + target.name)
        else:
            target.parent.mkdir(exist_ok=True)
            target.write_bytes(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    export(parser.parse_args().check)
