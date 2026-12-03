import base64
import hashlib
import importlib.util
import io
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
        package = package or "package: name='com.example.huginn_messenger' versionCode='61'"
        certificates = self.pem if certificates is None else certificates
        with patch.object(compatibility, 'CONTRACT', self.contract), patch.object(compatibility, 'run', side_effect=[package, certificates]) as run, redirect_stdout(io.StringIO()):
            compatibility.android(Path('fixture.apk'), Path('/sdk'))
            self.assertIn('--print-certs-pem', run.call_args.args)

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
            self.verify_apk("package: name='com.example.huginn_messenger.rns' versionCode='61'")

    def test_rejects_non_increasing_version_code(self):
        with self.assertRaisesRegex(SystemExit, 'versionCode'):
            self.verify_apk("package: name='com.example.huginn_messenger' versionCode='60'")


if __name__ == '__main__':
    unittest.main()
