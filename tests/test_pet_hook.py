import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
HOOK_SCRIPT = REPO_ROOT / "hooks" / "pet-hook.py"


class PetHookTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.hook_dir = Path(self.tmp.name) / "hooks"
        self.hook_dir.mkdir(parents=True, exist_ok=True)
        self.state_file = self.hook_dir / "pet-state.json"

    def tearDown(self):
        self.tmp.cleanup()

    def run_hook(self, payload: dict) -> dict:
        env = os.environ.copy()
        env["AGYPET_HOOK_DIR"] = str(self.hook_dir)
        env.pop("ANTIGRAVITY_LS_ADDRESS", None)
        env.pop("ANTIGRAVITY_CSRF_TOKEN", None)
        proc = subprocess.run(
            [sys.executable, str(HOOK_SCRIPT)],
            input=json.dumps(payload),
            text=True,
            capture_output=True,
            env=env,
            check=True,
        )
        return json.loads(proc.stdout.strip())

    def read_state(self) -> dict:
        return json.loads(self.state_file.read_text(encoding="utf-8"))

    def test_pre_invocation_and_stop_lifecycle(self):
        transcript = Path(self.tmp.name) / "transcript.jsonl"
        transcript.write_text(
            json.dumps({
                "type": "USER_INPUT",
                "content": "<USER_REQUEST>\nRefactor the authentication token refresh pipeline\n</USER_REQUEST>",
            }) + "\n",
            encoding="utf-8",
        )

        # 1. PreInvocation sets working pill
        out1 = self.run_hook({
            "hookEventName": "PreInvocation",
            "conversationId": "conv-123",
            "workspacePaths": ["/tmp/demo-repo"],
            "transcriptPath": str(transcript),
            "lastUserInput": "ok",
        })
        self.assertEqual(out1, {"injectSteps": []})
        st1 = self.read_state()
        self.assertEqual(st1["state"], "working")
        self.assertEqual(len(st1["recent"]), 1)
        self.assertEqual(st1["recent"][0]["status"], "working")
        self.assertTrue(st1["recent"][0]["visible"])
        self.assertEqual(st1["recent"][0]["project"], "demo-repo")
        # Query must never end with an ellipsis and must come from stable first prompt
        self.assertFalse(st1["recent"][0]["query"].endswith("…"))
        self.assertIn("Refactor", st1["recent"][0]["query"])

        # 2. Stop marks pill done & increments eventSeq
        out2 = self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": True,
            "conversationId": "conv-123",
            "workspacePaths": ["/tmp/demo-repo"],
            "transcriptPath": str(transcript),
            "lastUserInput": "ok",
        })
        self.assertEqual(out2, {"decision": "allow"})
        st2 = self.read_state()
        self.assertEqual(st2["state"], "done")
        self.assertEqual(st2["eventSeq"], 1)
        self.assertEqual(st2["recent"][0]["status"], "done")
        self.assertTrue(st2["recent"][0]["unread"])
        self.assertTrue(st2["recent"][0]["visible"])

    def test_user_canceled_hides_working_pill(self):
        self.run_hook({
            "hookEventName": "PreInvocation",
            "conversationId": "conv-cancel",
            "lastUserInput": "Run long integration test suite",
        })
        out = self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "USER_CANCELED",
            "fullyIdle": True,
            "conversationId": "conv-cancel",
        })
        self.assertEqual(out, {"decision": "allow"})
        st = self.read_state()
        self.assertEqual(st["state"], "idle")
        self.assertFalse(st["recent"][0]["visible"])
        self.assertFalse(st["recent"][0]["unread"])

    def test_not_fully_idle_stop_is_ignored(self):
        self.run_hook({
            "hookEventName": "PreInvocation",
            "conversationId": "conv-bg",
            "lastUserInput": "Start background build",
        })
        out = self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": False,
            "conversationId": "conv-bg",
        })
        self.assertEqual(out, {"decision": "allow"})
        st = self.read_state()
        self.assertEqual(st["state"], "working")
        self.assertEqual(st["eventSeq"], 0)

    def test_long_cjk_query_has_no_trailing_ellipsis(self):
        long_prompt = "这是一个非常非常长而且包含了很多具体业务背景细节的中文提问用来测试搜索词截断逻辑是否正常"
        self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": True,
            "conversationId": "conv-cjk",
            "lastUserInput": long_prompt,
        })
        st = self.read_state()
        q = st["recent"][0]["query"]
        self.assertFalse(q.endswith("…"))
        self.assertTrue(long_prompt.startswith(q))
        self.assertLessEqual(len(q), 24)


if __name__ == "__main__":
    unittest.main()
