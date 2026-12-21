#!/usr/bin/env python3
"""Build the CatRTC iPhone slice and repackage the matching upstream simulator and Mac slices."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
TOOLS = 'https://codeload.github.com/webrtc-sdk/webrtc-build/tar.gz/53945b3'
TOOLS_SHA = '7303e3012fad928b23b27d4b78ccfc09b6856c9d8b54093c4f13a31b5e88e2fe'
UPSTREAM = 'https://github.com/livekit/webrtc-xcframework/releases/download/150.7871.10/LiveKitWebRTC.xcframework.zip'
BINARY_SHA = '8a521ec9ce843b143310c92260077717d3ddb4df82c21f3d99da92c455b7dd60'
COMMIT = '45da21b2e48019b9b7c4ef158e73aad7cfb7793e'


def run(*args, cwd=None):
    subprocess.run(list(args), check=True, cwd=cwd)


def checked_download(url, path, expected):
    if not path.is_file():
        run('curl', '-fsSL', '--retry', '2', url, '-o', path)
    with path.open('rb') as f:
        digest = hashlib.file_digest(f, 'sha256').hexdigest()
    if digest != expected:
        raise SystemExit('Checksum mismatch for ' + str(path))


def build(work, jobs):
    archive = work / 'scripts.tgz'
    checked_download(TOOLS, archive, TOOLS_SHA)
    tools = work / 'webrtc-build-53945b3'
    if not tools.exists():
        run('tar', '-xzf', archive, '-C', work)
    if 'WEBRTC_COMMIT=' + COMMIT not in (tools / 'VERSION').read_text().splitlines():
        raise SystemExit('Incompatible WebRTC version')
    prefix = tools / 'scripts/patches/apple_prefix.patch'
    patch = (ROOT / 'apple-music.patch').read_bytes()
    original = subprocess.check_output(['tar', '-xOf', archive,
                                         'webrtc-build-53945b3/scripts/patches/apple_prefix.patch'])
    prefix.write_bytes(original + b'\n' + patch)
    # Use Apple's linker so the device SDK's .tbd architectures are understood.
    driver = tools / 'scripts/build.py'
    data = subprocess.check_output(['tar', '-xOf', archive,
                                    'webrtc-build-53945b3/scripts/build.py']).decode()
    needle = 'apple_common_gn_args(ctx.debug), *platform_args,'
    if needle not in data:
        raise SystemExit('Unexpected Apple build driver')
    data = data.replace("'enable_stripping=true',", "'enable_stripping=false',")
    driver.write_text(data.replace(needle, "apple_common_gn_args(ctx.debug), 'use_lld=false', *platform_args,"))
    run(sys.executable, 'scripts/build.py', 'build', 'apple_prefixed', '--no-history',
        '--apple-slices', 'iOS-arm64-device', '--keep-out', '--jobs', str(jobs), cwd=tools)
    return tools / '_source/webrtc/src/out/apple_prefixed-release/iOS-arm64-device/LiveKitWebRTC.framework'


def pack(work, framework, output, upstream):
    checked_download(UPSTREAM, upstream, BINARY_SHA)
    binary = framework / 'LiveKitWebRTC'
    if not all(marker in binary.read_bytes() for marker in (b'CatRTCStereoCaptureV1', b'applyDelay:toSSRC:')):
        raise SystemExit('Missing stereo capture or receiver implementation')
    if output.exists():
        raise SystemExit('Choose a new output path')
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        base = Path(tmp)
        run('ditto', '-x', '-k', upstream, base)
        source = base / 'LiveKitWebRTC.xcframework'
        target = base / 'dist/LiveKitWebRTC.xcframework'
        target.mkdir(parents=True)
        info = plistlib.loads((source / 'Info.plist').read_bytes())
        ids = {'ios-arm64', 'ios-arm64_x86_64-simulator', 'macos-arm64_x86_64', 'ios-arm64_x86_64-maccatalyst'}
        libs = [lib for lib in info['AvailableLibraries'] if lib['LibraryIdentifier'] in ids]
        if len(libs) != len(ids):
            raise SystemExit('Unexpected XCFramework layout')
        for lib in libs:
            name = lib['LibraryIdentifier']
            lib.pop('DebugSymbolsPath', None)
            lib.pop('BitcodeSymbolMapsPath', None)
            path = Path(name) / lib['LibraryPath']
            original = source / path
            if name == 'ios-arm64':
                # Ensure the patched implementation remains a drop-in replacement.
                for part in ('Headers', 'Modules'):
                    run('diff', '-qr', original / part, framework / part)
                original = framework
            shutil.copytree(original, target / path, symlinks=True)
            if name == 'ios-arm64':
                # llvm-strip can leave LINKEDIT misaligned for the Apple linker.
                run('xcrun', 'strip', '-x', '-S', target / path / 'LiveKitWebRTC')
        info['AvailableLibraries'] = libs
        (target / 'Info.plist').write_bytes(plistlib.dumps(info))
        shutil.copy2(source / 'LICENSE', target)
        run('zip', '-qry', output, target.name, cwd=target.parent)
    with output.open('rb') as f:
        print(hashlib.file_digest(f, 'sha256').hexdigest(), output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work', type=Path, help='dedicated build directory, Python 3.11+ and Xcode required')
    parser.add_argument('--jobs', type=int, default=8)
    parser.add_argument('--built-framework', type=Path, help='previously built device framework')
    parser.add_argument('--upstream', type=Path, help='cached upstream zip')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    artifact = args.built_framework or build(work, args.jobs)
    pack(work, artifact, (args.output or work / 'LiveKitWebRTC.xcframework.zip').absolute(),
         args.upstream or work / 'upstream.zip')
