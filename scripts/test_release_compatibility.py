import base64
import hashlib
import importlib.util
import io
import plistlib
import re
import xml.etree.ElementTree as ET
from contextlib import redirect_stdout
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('compatibility', Path(__file__).with_name('verify-release-compatibility.py'))
compatibility = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compatibility)


class ReleaseCompatibilityTests(unittest.TestCase):
    def setUp(self):
        self.certificate = b'fixture production certificate DER'
        self.contract = dict(compatibility.CONTRACT, android_certificate_sha256=hashlib.sha256(self.certificate).hexdigest())
        self.pem = '-----BEGIN CERTIFICATE-----\n' + base64.b64encode(self.certificate).decode() + '\n-----END CERTIFICATE-----\n'

    def verify_apk(self, package=None, certificates=None):
        code = self.contract["android_previous_version_code"] + 1
        package = package or f"package: name='com.example.huginn_messenger' versionCode='{code}'"
        certificates = self.pem if certificates is None else certificates
        with patch.object(compatibility, 'CONTRACT', self.contract), patch.object(compatibility, 'run', side_effect=[package, certificates]) as run, redirect_stdout(io.StringIO()):
            compatibility.android(Path('fixture.apk'), Path('/sdk'))
            self.assertIn('--print-certs-pem', run.call_args.args)

    def test_release_metadata(self):
        root = compatibility.ROOT
        contract = compatibility.CONTRACT
        manifest = ET.parse(root / "android/AndroidManifest.xml").getroot()
        android = "{http://schemas.android.com/apk/res/android}"
        self.assertEqual(manifest.attrib["package"], contract["android_application_id"])
        build = int(manifest.attrib[android + "versionCode"])
        self.assertGreater(build, contract["android_previous_version_code"])
        version = re.search(r'^version = "([^"]+)"', (root / "crates/mobile/Cargo.toml").read_text(), re.M)[1]
        self.assertEqual(manifest.attrib[android + "versionName"], version)
        for os in ["ios", "macos"]:
            info = plistlib.loads((root / os / "Info.plist").read_bytes())
            self.assertEqual(info["CFBundleIdentifier"], contract[os + "_bundle_id"])
            self.assertEqual(info["CFBundleShortVersionString"], version)
            self.assertGreater(int(info["CFBundleVersion"]), contract["minimum_previous_build_number"])
            self.assertEqual(info["CFBundleExecutable"], "huginn_messenger")
        rights = plistlib.loads((root / "macos/Release.entitlements").read_bytes())
        for right in ("app-sandbox", "network.client", "network.server", "files.user-selected.read-write"):
            self.assertTrue(rights["com.apple.security." + right])

    def test_universal_macos_accepts_either_slice_order(self):
        for result in ('arm64 x86_64', 'x86_64 arm64'):
            with patch.object(compatibility, 'run', return_value=result) as run:
                compatibility.verify_architectures(Path('a path/Huginn'))
                run.assert_called_once_with('xcrun', 'lipo', '-archs', 'a path/Huginn')

    def test_macos_rejects_thin_or_incompatible_slice(self):
        for result in ('arm64', 'x86_64', 'arm64e x86_64', ''):
            with patch.object(compatibility, 'run', return_value=result), self.assertRaises(SystemExit):
                compatibility.verify_architectures(Path('Huginn'))

    def test_hashes_certificate_without_depending_on_signer_labels(self):
        self.verify_apk(certificates='Signer information in an SDK-specific format\n' + self.pem)

    def test_rejects_missing_or_multiple_certificates(self):
        for output in ['', self.pem * 2]:
            with self.subTest(output=output), self.assertRaisesRegex(SystemExit, 'certificate mismatch'):
                self.verify_apk(certificates=output)

    def test_rejects_different_certificate(self):
        with patch.object(compatibility, 'CONTRACT', self.contract), self.assertRaisesRegex(SystemExit, 'certificate mismatch'):
            compatibility.verify_certificates([b'different certificate'])

    def test_rejects_isolated_application_id(self):
        with self.assertRaisesRegex(SystemExit, 'applicationId'):
            code = self.contract["android_previous_version_code"] + 1
            self.verify_apk(f"package: name='com.example.huginn_messenger.rns' versionCode='{code}'")

    def test_rejects_non_increasing_version_code(self):
        with self.assertRaisesRegex(SystemExit, 'versionCode'):
            code = self.contract["android_previous_version_code"]
            self.verify_apk(f"package: name='com.example.huginn_messenger' versionCode='{code}'")


if __name__ == '__main__':
    unittest.main()
