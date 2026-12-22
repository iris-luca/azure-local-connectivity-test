"""Builds Test-AzLocalConnectivity.ps1 from the parts in src/.

    python build.py            writes it
    python build.py --check    writes nothing, and fails when the script does not fit src/
"""
import pathlib
import sys

VERSION, DATE = "1.0.0", "22 December 2026"
HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE / "Test-AzLocalConnectivity.ps1"


def read(path):
    return path.read_text(encoding="utf-8-sig").replace("\r\n", "\n")


def build():
    parts = sorted((HERE / "src").glob("*.ps1"))
    text = "\n\n".join(read(part).rstrip("\n") for part in parts) + "\n"
    for number, line in enumerate(text.split("\n"), 1):
        if any(ord(c) > 126 or ord(c) < 32 for c in line):
            sys.exit(f"the script must be plain ASCII: line {number}")
        if len(line) > 160:
            sys.exit(f"line {number} of the script has {len(line)} characters")
    if f"version {VERSION}, {DATE}" not in text or text.count(VERSION) < 3:
        sys.exit("the script names another version")
    return text


text = build()
if "--check" in sys.argv:
    if not OUT.exists() or read(OUT) != text:
        sys.exit(f"{OUT.name} does not fit src/: run python build.py")
    print(f"{OUT.name} fits src/")
else:
    OUT.write_text(text, encoding="ascii", newline="\r\n")
    print(f"{OUT.name}: {text.count(chr(10))} lines")
