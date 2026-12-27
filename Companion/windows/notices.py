"""Collect the redistributable notices and the signing library alongside an offline build."""
from importlib.metadata import distributions
from pathlib import Path
import json
import subprocess
import sys
import zipfile

out = Path("build/Windows")
metadata = json.loads(subprocess.check_output([
    "cargo", "metadata", "--locked", "--all-features", "--format-version", "1",
    "--filter-platform", "x86_64-pc-windows-msvc", "--manifest-path", "Companion/windows/Cargo.toml",
]))
with zipfile.ZipFile(out / "Licences-et-sources.zip", "w", zipfile.ZIP_DEFLATED, strict_timestamps=False) as z:
    deps = []
    for package in metadata["packages"]:
        source = Path(package["manifest_path"]).parent
        name = package["name"] + "-" + package["version"]
        deps.append("  ".join([name, package["license"] or "", package["repository"] or ""]))
        for f in source.iterdir():
            if f.is_file() and f.name.lower().startswith(("license", "licence", "copyright", "notice", "copying")):
                z.write(f, "Rust/" + name + "/" + f.name)
        if package["name"] == "apple-codesign-quick":
            for f in source.rglob("*"):
                if f.is_file() and not f.name.startswith(".cargo"):
                    z.write(f, "Sources/" + name + "/" + f.relative_to(source).as_posix())
    z.writestr("Rust/dependencies.txt", "\n".join(sorted(deps)))
    for package in distributions():
        for f in package.files or []:
            if f.name.lower().startswith(("license", "licence", "copyright", "notice", "copying")):
                full = Path(package.locate_file(f))
                if full.is_file():
                    z.write(full, "Python/" + package.name + "/" + str(f).replace("\\", "/").replace("../", ""))
    for f in (Path(sys.base_prefix) / "LICENSE.txt", Path(sys.base_prefix) / "tcl/tk8.6/license.terms",
              Path(sys.base_prefix) / "tcl/tcl8.6/license.terms"):
        if f.is_file():
            z.write(f, "Python/" + f.relative_to(sys.base_prefix).as_posix())
    for f in (Path("Docs/LGPL-2.1.txt"), Path("Docs/ZIPFoundation.txt"), Path("Docs/Windows.md")):
        z.write(f)
    for filename in ("build_windows.ps1","engine.py","server.py","windows_app.py","windows_engine.py",
                     "windows/Cargo.toml","windows/Cargo.lock","windows/src/main.rs","windows/src/mobile.rs","windows/src/identity.rs","windows/src/gui.rs","windows/src/ipa.rs","windows/build.rs","windows/test_windows.py",
                     "windows/notices.py","windows/requirements.txt"):
        z.write("Companion/" + filename, "Sources/Companion/" + filename)
