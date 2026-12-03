"""APK signature classification, with external SDK commands isolated."""
import argparse
import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
from unittest import mock
import zipfile


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("apk_verifier", ROOT / "scripts/verify_android_apk.py")
verifier = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verifier)
MISSING_MANIFEST = "DOES NOT VERIFY\nERROR: Missing META-INF/MANIFEST.MF\n"

# Real output shapes captured from a local rotation rehearsal (stand-in
# keys, build-tools apksigner): a dual-signed package prints one signer
# per SDK range, and the lineage reads back root-first with capabilities.
OLD_DIGEST = "04e73736c48d1baa314e768f31be86ef2ae9c46a703f46ca85c6ff9550d7d08c"
NEW_DIGEST = "36d93207bb1c7bb7635814ecaf86ac11a6f9514f37909d74b1f403ff04fe420e"
ROTATED_VERIFY_OUTPUT = """Verifies
Verified using v1 scheme (JAR signing): false
Verified using v2 scheme (APK Signature Scheme v2): true
Verified using v3 scheme (APK Signature Scheme v3): true
Verified using v3.1 scheme (APK Signature Scheme v3.1): true
Verified using v4 scheme (APK Signature Scheme v4): false
Verified for SourceStamp: false
Number of signers: 1
Signer (minSdkVersion=33, maxSdkVersion=2147483647) certificate DN: CN=Prep New Key
Signer (minSdkVersion=33, maxSdkVersion=2147483647) certificate SHA-256 digest: 36d93207bb1c7bb7635814ecaf86ac11a6f9514f37909d74b1f403ff04fe420e
Signer (minSdkVersion=24, maxSdkVersion=32) certificate DN: CN=Prep Old Key
Signer (minSdkVersion=24, maxSdkVersion=32) certificate SHA-256 digest: 04e73736c48d1baa314e768f31be86ef2ae9c46a703f46ca85c6ff9550d7d08c
"""
ROTATED_LINEAGE_OUTPUT = """Signer #1 in lineage certificate DN: CN=Prep Old Key
Signer #1 in lineage certificate SHA-256 digest: 04e73736c48d1baa314e768f31be86ef2ae9c46a703f46ca85c6ff9550d7d08c
Has installed data capability: true
Has shared UID capability    : true
Has permission capability    : true
Has rollback capability      : false
Has auth capability          : true
Signer #2 in lineage certificate DN: CN=Prep New Key
Signer #2 in lineage certificate SHA-256 digest: 36d93207bb1c7bb7635814ecaf86ac11a6f9514f37909d74b1f403ff04fe420e
Has installed data capability: true
Has shared UID capability    : true
Has permission capability    : true
Has rollback capability      : false
Has auth capability          : true
"""


class SignatureClassificationTest(unittest.TestCase):
    def run_verifier(self, output=MISSING_MANIFEST, material=None, abi=None,
                     fixture_abi=None, chaquopy=False,
                     lineage_from=None, lineage_output=None):
        with tempfile.TemporaryDirectory(prefix="fqapp-apk-signature-") as temporary:
            root = Path(temporary)
            apk = root / "fixture.apk"
            verify_abi = abi or "arm64-v8a"
            required = verifier.REQUIRED_LIBRARIES_BY_ABI[fixture_abi or verify_abi]
            with zipfile.ZipFile(apk, "w") as archive:
                for name in required:
                    archive.writestr(name, b"native fixture; ELF checker is isolated")
                if chaquopy:
                    archive.writestr(
                        f"assets/chaquopy/bootstrap-native/{verify_abi}/_bz2.cpython-311.so",
                        b"chaquopy fixture")
                if material == "v1":
                    archive.writestr("META-INF/CERT.SF", b"broken signature fixture")
            if material == "v2":
                raw = apk.read_bytes()
                with zipfile.ZipFile(apk) as archive:
                    central = archive.start_dir
                # Even an invalid block must not be treated as unsigned.
                block = struct.pack("<Q", 24) * 2 + b"APK Sig Block 42"
                raw = bytearray(raw[:central] + block + raw[central:])
                struct.pack_into("<I", raw, len(raw) - 22 + 16, central + len(block))
                apk.write_bytes(raw)
            tools = root / "tools"
            (tools / "lib").mkdir(parents=True)
            (tools / "lib/apksigner.jar").touch()
            report_dir = root / "report"
            report_dir.mkdir()
            args = argparse.Namespace(apk=str(apk), build_tools=str(tools),
                                      abi=verify_abi,
                                      allow_unsigned=True, expected_signer_sha256=None,
                                      expected_version_name=None,
                                      expected_lineage_from_sha256=None)
            if lineage_from is not None:
                args.allow_unsigned = False
                args.expected_signer_sha256 = NEW_DIGEST
                args.expected_lineage_from_sha256 = lineage_from
            report = {"checks": {}}

            def command(_arguments, _directory, name, **_kwargs):
                if name == "apksigner.log":
                    return output
                if name == "apksigner-lineage.log":
                    return lineage_output
                if name == "aapt-badging.log":
                    return "package: name='com.fanren.yingshi' versionCode='127' versionName='1.0.122'\n"
                return "fixture SDK command succeeded\n"

            with mock.patch.object(verifier, "executable", return_value="fixture-tool"), \
                    mock.patch.object(verifier, "run_logged", side_effect=command):
                verifier.verify(args, report_dir, report)
            return report

    def test_gradle_unsigned_missing_manifest_is_recognized(self):
        report = self.run_verifier()
        self.assertEqual(report["status"], "passed")
        self.assertFalse(report["signature"]["signed"])

    def test_chaquopy_asset_libraries_are_allowed(self):
        report = self.run_verifier(chaquopy=True)
        self.assertEqual(report["status"], "passed")

    def test_armeabi_v7a_apk_verifies_with_its_own_abi(self):
        report = self.run_verifier(abi="armeabi-v7a")
        self.assertEqual(report["status"], "passed")
        self.assertEqual(report["abi"], "armeabi-v7a")

    def test_arm64_apk_rejected_under_armeabi_v7a(self):
        # An ARM64 APK verified as 32-bit must fail: its native libraries
        # live under lib/arm64-v8a, not lib/armeabi-v7a.
        with self.assertRaises(verifier.VerificationError):
            self.run_verifier(abi="armeabi-v7a", fixture_abi="arm64-v8a")

    def test_missing_manifest_does_not_hide_broken_v1_signature(self):
        with self.assertRaises(verifier.VerificationError):
            self.run_verifier(material="v1")

    def test_missing_manifest_does_not_hide_broken_signing_block(self):
        with self.assertRaises(verifier.VerificationError):
            self.run_verifier(material="v2")

    def test_unknown_diagnostics_do_not_mean_unsigned(self):
        for output in ["", "DOES NOT VERIFY\nERROR: digest mismatch\n",
                       MISSING_MANIFEST + "ERROR: malformed signing block\n"]:
            with self.subTest(output=output), self.assertRaises(verifier.VerificationError):
                self.run_verifier(output=output)


class RotationSignatureTest(unittest.TestCase):
    """The v3 lineage assertions, driven through the same mocked harness."""

    def run_rotation(self, output=ROTATED_VERIFY_OUTPUT,
                     lineage_output=ROTATED_LINEAGE_OUTPUT, lineage_from=OLD_DIGEST):
        harness = SignatureClassificationTest(methodName="run")
        return harness.run_verifier(output=output, lineage_from=lineage_from,
                                    lineage_output=lineage_output)

    def test_rotation_package_passes(self):
        report = self.run_rotation()
        self.assertEqual(report["status"], "passed")
        self.assertEqual(report["checks"]["lineage"], "passed")
        self.assertEqual(report["checks"]["signature_schemes"], "passed")
        self.assertEqual(report["signature"]["lineage_certificate_sha256"],
                         [OLD_DIGEST, NEW_DIGEST])
        self.assertEqual(report["signature"]["certificate_sha256"],
                         sorted([OLD_DIGEST, NEW_DIGEST]))
        self.assertTrue(report["signature"]["schemes"]["v3"])
        self.assertTrue(report["signature"]["schemes"]["v3.1"])

    def test_rotation_reversed_lineage_is_rejected(self):
        reversed_output = ROTATED_LINEAGE_OUTPUT.replace(OLD_DIGEST, "@OLD@") \
            .replace(NEW_DIGEST, OLD_DIGEST).replace("@OLD@", NEW_DIGEST)
        with self.assertRaises(verifier.VerificationError):
            self.run_rotation(lineage_output=reversed_output)

    def test_rotation_without_v31_is_rejected(self):
        output = ROTATED_VERIFY_OUTPUT.replace(
            "Verified using v3.1 scheme (APK Signature Scheme v3.1): true",
            "Verified using v3.1 scheme (APK Signature Scheme v3.1): false")
        with self.assertRaises(verifier.VerificationError):
            self.run_rotation(output=output)

    def test_rotation_with_wrong_range_split_is_rejected(self):
        output = ROTATED_VERIFY_OUTPUT.replace("minSdkVersion=33", "minSdkVersion=28")
        with self.assertRaises(verifier.VerificationError):
            self.run_rotation(output=output)

    def test_certificate_digests_reads_per_range_signers(self):
        self.assertEqual(verifier.certificate_digests(ROTATED_VERIFY_OUTPUT),
                         sorted([OLD_DIGEST, NEW_DIGEST]))

    def test_signer_sdk_ranges_keep_print_order(self):
        self.assertEqual(verifier.signer_sdk_ranges(ROTATED_VERIFY_OUTPUT),
                         [(33, 2147483647, NEW_DIGEST), (24, 32, OLD_DIGEST)])

    def test_verified_schemes_distinguishes_v3_from_v31(self):
        schemes = verifier.verified_schemes(
            "Verified using v3 scheme (APK Signature Scheme v3): true\n"
            "Verified using v3.1 scheme (APK Signature Scheme v3.1): false\n")
        self.assertEqual(schemes, {"v3": True, "v3.1": False})

    def test_lineage_digests_keep_chain_order(self):
        self.assertEqual(verifier.lineage_digests(ROTATED_LINEAGE_OUTPUT),
                         [OLD_DIGEST, NEW_DIGEST])


if __name__ == "__main__":
    unittest.main()
