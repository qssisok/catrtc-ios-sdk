"""Stage a local CocoaPods and SwiftPM consumer of the tuned LiveKit binding.

Supply the directory with CatRTC's unpacked LiveKitWebRTC and RustLiveKitFFI
dependencies, the LiveKit.xcframework from build_livekit.rb, and a fresh output
path. The normal remote manifests keep using the published tuned binding.
"""
import argparse
from pathlib import Path
import plistlib
import re
import shutil


def stage(binaries, livekit, output):
    root = Path(__file__).resolve().parents[1]
    manifest = (root / "Package.swift").read_text()
    spec = (root / "CatRTCKit.podspec").read_text()
    frameworks = [livekit, binaries / "LiveKitWebRTC.xcframework",
                  binaries / "RustLiveKitFFI.xcframework"]
    for fw in frameworks:
        info = plistlib.loads((fw / "Info.plist").read_bytes())
        targets = set()
        for item in info["AvailableLibraries"]:
            targets.add((item["SupportedPlatform"], item.get("SupportedPlatformVariant")))
            binary = fw / item["LibraryIdentifier"] / item["LibraryPath"]
            if not binary.exists():
                raise ValueError(f"Missing framework {binary}")
            if fw == livekit:
                interfaces = list((binary / "Modules/LiveKit.swiftmodule").glob("*.swiftinterface"))
                if not interfaces or not all("catrtcPrepareRoomAudio()" in p.read_text() for p in interfaces):
                    raise ValueError(f"Missing room audio API in {binary}")
        if not {("ios", None), ("ios", "simulator"), ("macos", None)} <= targets:
            raise ValueError(f"Incomplete platform support in {fw}")
        manifest, count = re.subn(
            rf'\.binaryTarget\(\s*name: "{fw.stem}",\s*url: "[^"]+",\s*checksum: "[^"]+"\s*\)',
            f'.binaryTarget(name: "{fw.stem}", path: "{fw.name}")', manifest)
        if count != 1:
            raise ValueError(f"Unexpected package definition for {fw.stem}")
    source = 'path: "Sources"'
    dependency = "s.dependency 'CatRTCBindingLiveKit', '= 2.21.0.4'"
    if manifest.count(source) != 1 or spec.count(dependency) != 1:
        raise ValueError("Unexpected SDK manifest")
    spec = spec.replace(dependency, "s.vendored_frameworks = " +
                        ", ".join(f"'{fw.name}'" for fw in frameworks))
    output.mkdir(parents=True)
    for name in ("Sources", "Voice", "Tests"):
        shutil.copytree(root / name, output / name, ignore=shutil.ignore_patterns(".DS_Store"))
    for fw in frameworks:
        shutil.copytree(fw, output / fw.name, symlinks=True)
    shutil.copyfile(root / "LICENSE", output / "LICENSE")
    shutil.copyfile(root / "Native/WebRTC-LICENSE", output / "WebRTC-LICENSE")
    (output / "Package.swift").write_text(manifest)
    (output / "CatRTCKit.podspec").write_text(spec)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binaries", type=Path)
    parser.add_argument("livekit", type=Path)
    parser.add_argument("output", type=Path)
    stage(**vars(parser.parse_args()))
