"""Prepare the pinned LiveKit source trees for build_livekit.rb (Python 3.12+).

Pass two codeload archives and a new staging directory. Use refs/tags/2.21.0
of livekit/client-sdk-swift and refs/tags/0.13.4 of livekit/livekit-ffi-xcframework.
The Opt-in API lives in the binding, never in a runtime hook on the host.
"""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tarfile


def unpack(archive, expected, destination):
    with archive.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != expected:
            raise ValueError(f"Unexpected SHA-256 for {archive.name}")
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r:gz") as source:
            source.extractall(destination, filter="data")


def keep_ios26_screen_capture(sources):
    """Use the Xcode 26 ReplayKit path for iOS, even when building with Xcode 27."""
    # MacOSScreenCapturer.swift also imports the module outside its macOS class.
    # Preserve macOS and Catalyst, and keep the public useScreenCaptureKit option.
    guard = "canImport(ScreenCaptureKit)"
    for file, count in {
        "Track/Capturers/MacOSScreenCapturer.swift": 1,
        "Track/Capturers/IOSScreenCapturer.swift": 1,
        "Track/Capturers/ScreenCapturer.swift": 1,
        "TrackPublications/LocalTrackPublication.swift": 1,
        "Participant/LocalParticipant.swift": 2,
    }.items():
        path = sources / file
        text = path.read_text()
        if text.count(guard) != count:
            raise ValueError(f"Unexpected screen capture guards in {file}")
        path.write_text(text.replace(guard, "(!os(iOS) || targetEnvironment(macCatalyst)) && " + guard))


def prepare(client, ffi, output):
    output.mkdir(parents=True)
    unpack(client, "3678dce99a4474e98bccbb7e4ee43dff86d7cfe20c2af028ebd95fbcaab32485", output)
    unpack(ffi, "dbff9b00e4b13f2d10c0b29685483c5c54a24cf8a1ea809bf86901e839fb3df0", output)
    patch = Path(__file__).resolve().with_name("livekit-room.patch")
    subprocess.run(["patch", "-p1", "-F", "0", "-i", str(patch)],
                   cwd=output / "client-sdk-swift-2.21.0", check=True)
    keep_ios26_screen_capture(output / "client-sdk-swift-2.21.0/Sources/LiveKit")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("client", type=Path)
    parser.add_argument("ffi", type=Path)
    parser.add_argument("output", type=Path)
    prepare(**vars(parser.parse_args()))
