import unittest

import usage


class CodexLimitsTest(unittest.TestCase):
    def test_uses_only_the_codex_bucket_and_keeps_both_windows(self):
        result = {"rateLimits": {"primary": {"usedPercent": 99}}, "rateLimitsByLimitId": {
            "codex": {"primary": {"usedPercent": 0, "windowDurationMins": 300},
                      "secondary": {"usedPercent": 17, "windowDurationMins": 10080, "resetsAt": 1796238072}},
            "other": {"primary": {"usedPercent": 100}},
        }}
        self.assertEqual(usage.codex_windows(result), [
            {"label": "5 ч", "used": 0, "resetEpoch": None, "durationMins": 300},
            {"label": "7 дн.", "used": 17, "resetEpoch": 1796238072, "durationMins": 10080},
        ])

    def test_missing_or_invalid_percent_is_not_zero(self):
        self.assertEqual(usage.codex_windows({"rateLimits": {"primary": {"usedPercent": True},
                                                            "secondary": {"usedPercent": -1}}}), [])


class GrokUsageTest(unittest.TestCase):
    def test_ansi_rendered_weekly_limit(self):
        raw = "\x1b[2K Weekly limit (SuperGrok)││\x1b[32m██░░\x1b[0m5%││Resets: December 2, 23:10│"
        self.assertEqual(usage.grok_windows(raw), [
            {"label": "Неделя", "used": 5, "resetText": "December 2, 23:10", "durationMins": 10080},
        ])

    def test_does_not_accept_unrelated_percentage(self):
        self.assertEqual(usage.grok_windows("MCP (0/1)   Context: 55%"), [])


if __name__ == "__main__":
    unittest.main()
