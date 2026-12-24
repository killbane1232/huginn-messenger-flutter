#!/usr/bin/env python3
"""Fail closed if a production artifact cannot update the previous production install."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
CONTRACT = json.loads((ROOT / 'release/compatibility.json').read_text())

def run(*command):
    return subprocess.check_output(command, text=True, stderr=subprocess.STDOUT)

def verify_certificates(certificates):
    fingerprints = [hashlib.sha256(certificate).hexdigest() for certificate in certificates]
    expected = CONTRACT['android_certificate_sha256']
    if fingerprints != [expected]:
        raise SystemExit(f'Production certificate mismatch: expected {expected}, observed {fingerprints}')
    return fingerprints[0]

def android(apk, tools):
    badging = run(str(tools / 'aapt'), 'dump', 'badging', str(apk))
    package = re.search(r"package: name='([^']+)' versionCode='(\d+)'", badging)
    if not package or package[1] != CONTRACT['android_application_id']:
        raise SystemExit('Android applicationId does not match the production release')
    if int(package[2]) <= CONTRACT['android_previous_version_code']:
        raise SystemExit('Android versionCode must increase over the installed release')
    # Hash the actual DER certificate; human-readable signer labels vary by SDK.
    output = run(str(tools / 'apksigner'), 'verify', '--print-certs-pem', str(apk))
    certificates = [base64.b64decode(pem) for pem in re.findall(
        r'-----BEGIN CERTIFICATE-----\s*(.*?)\s*-----END CERTIFICATE-----', output, re.S)]
    fingerprint = verify_certificates(certificates)
    print(json.dumps({'applicationId': package[1], 'versionCode': int(package[2]), 'certificate_sha256': fingerprint}))

def verify_architectures(executable):
    # Apple cctools and LLVM lipo disagree on the argument list of -verify_arch.
    # Both support listing the slices, regardless of their order.
    slices = run('xcrun', 'lipo', '-archs', str(executable)).split()
    if not {'arm64', 'x86_64'}.issubset(slices):
        raise SystemExit(f'Expected a universal macOS executable, got {slices}')
    return slices

def macos(app):
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    if info['CFBundleIdentifier'] != CONTRACT['macos_bundle_id']:
        raise SystemExit('macOS bundle ID does not match the production release')
    if int(info['CFBundleVersion']) <= CONTRACT['minimum_previous_build_number']:
        raise SystemExit('macOS build number must increase over the installed release')
    slices = verify_architectures(app / 'Contents/MacOS' / info['CFBundleExecutable'])
    run('codesign', '--verify', '--deep', '--strict', '--all-architectures', str(app))
    signature = run('codesign', '--display', '--verbose=4', str(app))
    if 'Signature=adhoc' not in signature or 'TeamIdentifier=not set' not in signature:
        raise SystemExit('macOS signing mode differs from the current ad-hoc release')
    print(json.dumps({'bundleId': info['CFBundleIdentifier'], 'build': info['CFBundleVersion'], 'signature': 'adhoc', 'architectures': slices}))

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--apk', type=Path)
    group.add_argument('--macos-app', type=Path)
    group.add_argument('--certificate', type=Path, help='DER release certificate exported by keytool')
    parser.add_argument('--android-tools', type=Path)
    args = parser.parse_args()
    if args.apk:
        tools = args.android_tools
        if tools is None:
            sdk = Path(os.environ.get('ANDROID_HOME') or os.environ['ANDROID_SDK_ROOT'])
            tools = max((sdk / 'build-tools').iterdir(), key=lambda p: tuple(int(n) for n in re.findall(r'\d+', p.name)))
        android(args.apk, tools)
    elif args.macos_app:
        macos(args.macos_app)
    else:
        print(json.dumps({'certificate_sha256': verify_certificates([args.certificate.read_bytes()])}))

if __name__ == '__main__':
    main()
