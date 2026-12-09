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
            {"kind": "primary", "used": 0, "resetEpoch": None, "durationMins": 300},
            {"kind": "secondary", "used": 17, "resetEpoch": 1796238072, "durationMins": 10080},
        ])

    def test_missing_or_invalid_percent_is_not_zero(self):
        self.assertEqual(usage.codex_windows({"rateLimits": {"primary": {"usedPercent": True},
                                                            "secondary": {"usedPercent": -1}}}), [])


class CodexAccountTest(unittest.TestCase):
    def test_identity_separates_accounts_and_named_workspaces(self):
        def key(email, workspace=None, plan="pro", account_id="one"):
            identity = usage.codex_identity({"account": {"type": "chatgpt", "email": email,
                                                          "workspaceName": workspace, "planType": plan}})
            return usage.codex_account_key(identity, {"accountId": account_id})

        self.assertEqual(key(" USER@example.com "), key("user@example.com", plan="plus"))
        self.assertNotEqual(key("user@example.com"), key("other@example.com"))
        self.assertEqual(key("user@example.com", "Work"), key("user@example.com", "Renamed"))
        self.assertNotEqual(key("user@example.com", "Work"), key("user@example.com", "Work", account_id="two"))
        self.assertIsNone(key(None))
        self.assertIsNone(key("user@example.com", account_id=None))
        self.assertIsNone(usage.codex_identity({"account": {"type": "apiKey"}}))


class GrokUsageTest(unittest.TestCase):
    def test_ansi_rendered_weekly_limit(self):
        raw = "\x1b[2K Weekly limit (SuperGrok)││\x1b[32m██░░\x1b[0m5%││Resets: December 2, 23:10│"
        self.assertEqual(usage.grok_windows(raw), [
            {"kind": "weekly", "used": 5, "resetText": "December 2, 23:10", "durationMins": 10080},
        ])

    def test_does_not_accept_unrelated_percentage(self):
        self.assertEqual(usage.grok_windows("MCP (0/1)   Context: 55%"), [])


class CodexResetCreditsTest(unittest.TestCase):
    def test_missing_is_unknown_but_explicit_zero_is_known(self):
        self.assertIsNone(usage.codex_reset_credits({}))
        self.assertIsNone(usage.codex_reset_credits({"rateLimitResetCredits": None}))
        self.assertEqual(usage.codex_reset_credits({"rateLimitResetCredits": {"availableCount": 0}}),
                         {"availableCount": 0, "deadlines": [], "noExpiryCount": 0})

    def test_preserves_count_when_deadline_details_are_partial(self):
        def credit(identifier, expiry, status="available", kind="codexRateLimits"):
            return {"id": identifier, "status": status, "resetType": kind, "expiresAt": expiry}

        detail = {"availableCount": 4, "credits": [
            credit("next", 1796256000), credit("next", 1796256000),
            credit("later", 1798860000), credit("none", None),
            credit("redeemed", 1796100000, status="redeemed"), credit("other", None, kind="unknown"),
        ]}
        self.assertEqual(usage.codex_reset_credits({"rateLimitResetCredits": detail}),
                         {"availableCount": 4, "deadlines": [1796256000, 1798860000], "noExpiryCount": 1})


if __name__ == "__main__":
    unittest.main()
