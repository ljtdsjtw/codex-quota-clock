"""Synthetic guard input tests. No process discovery, signals, or user configuration."""
import math
import unittest
from unittest.mock import Mock

import quota_guard as guard


class SampleValidation(unittest.TestCase):
    now = 1_800_000_000
    window = {"usedPercent": 99, "resetsAt": now + 600, "windowDurationMins": 10080}

    def sample(self, when=None, **params):
        result = {"accountId": "synthetic", "rateLimits": {"primary": dict(self.window, **params)}}
        return {"checkedAt": self.now if when is None else when, "result": result}

    def test_old_or_future_samples_never_reach_actions(self):
        for delta in [-31, -30, 1, float("nan"), float("inf"), "0", None, False]:
            with self.subTest(delta=delta):
                data = self.sample()
                data["checkedAt"] = self.now + delta if type(delta) in (int, float) else delta
                with self.assertRaises(ValueError):
                    guard.fresh_result(data, self.now)

    def test_crossover_between_fetch_and_action(self):
        data = self.sample(resetsAt=self.now + 1)
        self.assertEqual(guard.fresh_result(data, self.now), data["result"])
        with self.assertRaises(ValueError):
            guard.fresh_result(data, self.now + 1)

    def test_age_limit_exclusive(self):
        data = self.sample()
        self.assertEqual(guard.fresh_result(data, self.now + 29.99), data["result"])
        with self.assertRaises(ValueError):
            guard.fresh_result(data, self.now + 30)

    def test_malformed_ignored(self):
        cases = [None, {}, [], "payload", {"checkedAt": self.now, "result": None}]
        for extra in ({"rateLimits": "text"}, {"rateLimits": {"secondary": []}},
                      {"rateLimitsByLimitId": {"codex": []}}, {"accountId": "  "}, {"accountId": 1}):
            data = self.sample()
            data["result"].update(extra)
            cases.append(data)
        for value in (None, True, False, -0.1, 100.1, math.inf, math.nan, "99"):
            cases.append(self.sample(usedPercent=value))
        for obj in cases:
            with self.subTest(sample=obj):
                with self.assertRaises(ValueError):
                    guard.fresh_result(obj, self.now)

    def test_conflicting_windows_fail_before_scan(self):
        state, scan, stop, save = {}, Mock(), Mock(), Mock()
        for extra in ({"usedPercent": 12}, {"resetsAt": self.now + 599}, {"usedPercent": True}):
            result = self.sample()["result"]
            result["rateLimits"]["secondary"] = dict(self.window, **extra)
            with self.assertRaises(ValueError):
                guard.observe(state, result, self.now, scan, stop, save)
        scan.assert_not_called()
        stop.assert_not_called()
        save.assert_not_called()
        self.assertFalse(state)

    def test_identical_windows(self):
        result = self.sample()["result"]
        result["rateLimits"]["secondary"] = dict(self.window)
        account, remaining, reset = guard.weekly_quota(result, self.now)
        self.assertEqual((len(account), remaining, reset), (64, 1, self.now + 600))

    def test_do_not_interpret_unknown_products(self):
        for primary_id in [None, "other"]:
            data = self.sample()
            data["result"]["rateLimits"].update(limitId=primary_id)
            data["result"]["rateLimitsByLimitId"] = {"other": {"primary": self.window}}
            with self.assertRaises(ValueError):
                guard.fresh_result(data, self.now)


if __name__ == "__main__":
    unittest.main()
