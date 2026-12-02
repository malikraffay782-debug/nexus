"""Golden checks for soft/NDC projection vectors (shared with Dart tests)."""
from __future__ import annotations

import json
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GOLDEN = ROOT / "golden" / "projection.json"
SCENE_DRAW = ROOT.parent / "assets" / "runtime" / "scene_draw.py"


class ProjectionGoldenTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = json.loads(GOLDEN.read_text(encoding="utf-8"))
        # Load pure helpers from scene_draw without executing draw path.
        import importlib.util

        spec = importlib.util.spec_from_file_location("scene_draw", SCENE_DRAW)
        mod = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(mod)
        cls.sd = mod
        assert getattr(mod, "SCENE_DRAW_VERSION", 0) >= 3

    def test_visibility_and_vectors(self):
        cam = self.data["camera"]
        stage = self.data["stage"]
        eps = float(self.data.get("epsilon", 1e-4))
        params = (
            float(cam["cx"]),
            float(cam["cy"]),
            float(cam["cz"]),
            float(cam["fov"]),
            float(cam["near"]),
            float(cam["far"]),
        )
        w = float(stage["width"])
        h = float(stage["height"])
        for case in self.data["cases"]:
            with self.subTest(case["name"]):
                sx, sy, vis, scale = self.sd._project_xy(
                    float(case["x"]),
                    float(case["y"]),
                    float(case["z"]),
                    w,
                    h,
                    params,
                    case["mode"],
                )
                self.assertEqual(vis, case["expect_visible"], case["name"])
                if not case["expect_visible"]:
                    continue
                self.assertAlmostEqual(sx, float(case["expect_sx"]), delta=eps)
                self.assertAlmostEqual(sy, float(case["expect_sy"]), delta=eps)
                self.assertAlmostEqual(
                    scale, float(case["expect_scale"]), delta=eps
                )

    def test_visible_node_still_matches(self):
        """Legacy center-sample visibility helper stays consistent."""
        cam = self.data["camera"]
        stage = self.data["stage"]
        params = (
            float(cam["cx"]),
            float(cam["cy"]),
            float(cam["cz"]),
            float(cam["fov"]),
            float(cam["near"]),
            float(cam["far"]),
        )
        w = float(stage["width"])
        h = float(stage["height"])
        for case in self.data["cases"]:
            with self.subTest(case["name"]):
                node = {
                    "x": case["x"] - 1,
                    "y": case["y"] - 1,
                    "w": 2,
                    "h": 2,
                    "z": case["z"],
                    "type": "sprite",
                }
                vis = self.sd._visible_node(node, w, h, params, case["mode"])
                self.assertEqual(vis, case["expect_visible"], case["name"])


if __name__ == "__main__":
    unittest.main()
