"""Package the pinned Chrome extension as a resource, without activating it."""

import hashlib
import io
import subprocess
import sys
import zipfile
from pathlib import Path

# Proton links to this ID from https://proton.me/pass/download. This pin covers
# the whole signed CRX3 file, not just its manifest. Verify the publisher and
# signature again before accepting a new release. Don't edit the manifest key:
# Proton Account uses the Web Store ID for external messaging.
EXTENSION = "ghmbeldphafepmbegfdlkpapadhbakde"
URL = (
    "https://clients2.google.com/service/update2/crx?response=redirect"
    f"&prodversion=156.0.8078.149&acceptformat=crx3&x=id%3D{EXTENSION}%26uc"
)
DIGEST = "9254e8f19f8fe028c92d073ff02fdcd376b1cdb782ecbfa1505691e32267f673"
CACHE = Path(".build/cef/proton-pass.crx")


def prepare(target):
    package = CACHE.read_bytes() if CACHE.is_file() else b""
    if hashlib.sha256(package).hexdigest() != DIGEST:
        package = subprocess.check_output(
            ["curl", "--proto", "=https", "-fsSL", "--max-time", "90", URL]
        )
        if hashlib.sha256(package).hexdigest() != DIGEST:
            sys.exit(
                "Unexpected Proton Pass package. Review the new release before changing the pin."
            )
        CACHE.write_bytes(package)

    # ZipFile accounts for the CRX prefix. Only ever extract the pinned bytes.
    target.mkdir()
    with zipfile.ZipFile(io.BytesIO(package)) as archive:
        archive.extractall(target)
    print("Verified Proton Pass 1.46.0 archive digest")


if __name__ == "__main__":
    prepare(Path(sys.argv[1]))
