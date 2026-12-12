"""Exercise the preview dependency check against isolated, deliberately regressed inputs."""

from pathlib import Path
import runpy
import tempfile
import unittest


CHECK = runpy.run_path(str(Path(__file__).resolve().parents[1] / "check-free-source.py"))


class FreeSourceTests(unittest.TestCase):
    def test_missing_app_and_payment_dependencies_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for item in CHECK["SURFACES"]:
                path = root / item
                if path.suffix:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.touch()
                else:
                    path.mkdir(parents=True, exist_ok=True)
            check = CHECK["violations"]
            self.assertEqual([], list(check(root)))
            for relative, body in (
                ("windows/src/bridge.cpp", "sc_commercial_grant_verify_v1()"),
                ("android/app/build.gradle.kts", 'implementation("com.huawei.hms:iap")'),
                ("mac/Sources/Purchase.swift", "import StoreKit"),
                ("ipados/App/Config.json", "/v1/grants/refresh"),
                ("harmony/entry/src/main/View.ets", "import iap from '@kit.IAPKit'"),
                ("linux/src/payment.rs", "CommercialAccess"),
            ):
                with self.subTest(relative=relative):
                    p = root / relative
                    p.write_text(body, encoding="utf-8")
                    self.assertEqual([relative], list(check(root)))
                    p.write_text("", encoding="utf-8")
            (root / "mac/Package.swift").unlink()
            self.assertEqual(["missing mac/Package.swift"], list(check(root)))


if __name__ == "__main__":
    unittest.main()
