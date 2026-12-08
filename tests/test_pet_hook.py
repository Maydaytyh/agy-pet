import concurrent.futures
import fcntl
import http.server
import json
import os
import stat
import subprocess
import sys
import tempfile
import threading
import time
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

    def run_hook(self, payload: dict, extra_env: dict = None) -> dict:
        env = os.environ.copy()
        env["AGYPET_HOOK_DIR"] = str(self.hook_dir)
        env.pop("ANTIGRAVITY_LS_ADDRESS", None)
        env.pop("ANTIGRAVITY_CSRF_TOKEN", None)
        if extra_env:
            env.update(extra_env)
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

    def test_pre_invocation_and_stop_lifecycle_and_0600_perms(self):
        transcript = Path(self.tmp.name) / "transcript.jsonl"
        transcript.write_text(
            json.dumps({
                "type": "USER_INPUT",
                "content": "<USER_REQUEST>\nRefactor the authentication token refresh pipeline\n</USER_REQUEST>",
            }) + "\n",
            encoding="utf-8",
        )

        out1 = self.run_hook({
            "hookEventName": "PreInvocation",
            "conversationId": "conv-123",
            "workspacePaths": ["/tmp/demo-repo"],
            "transcriptPath": str(transcript),
            "lastUserInput": "ok",
        })
        self.assertEqual(out1, {"injectSteps": []})
        st1 = self.read_state()
        self.assertEqual(st1["schemaVersion"], 1)
        self.assertEqual(st1["state"], "working")
        self.assertEqual(len(st1["recent"]), 1)
        self.assertEqual(st1["recent"][0]["status"], "working")
        self.assertTrue(st1["recent"][0]["visible"])
        self.assertEqual(st1["recent"][0]["project"], "demo-repo")
        self.assertFalse(st1["recent"][0]["query"].endswith("…"))
        self.assertIn("Refactor", st1["recent"][0]["query"])

        mode = stat.S_IMODE(self.state_file.stat().st_mode)
        self.assertEqual(mode, 0o600)

        # Second PreInvocation for same working session must deduplicate (no state rewrite)
        mtime_before = self.state_file.stat().st_mtime_ns
        out_dup = self.run_hook({
            "hookEventName": "PreInvocation",
            "conversationId": "conv-123",
            "lastUserInput": "step 2",
        })
        self.assertEqual(out_dup, {"injectSteps": []})
        self.assertEqual(self.state_file.stat().st_mtime_ns, mtime_before)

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

    def test_corrupt_and_non_dict_state_file_recovery(self):
        # Non-dict valid JSON (e.g. list) must not poison subsequent hook runs
        self.state_file.write_text('["not", "a", "dict"]', encoding="utf-8")
        out = self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": True,
            "conversationId": "conv-recover-1",
            "lastUserInput": "Recover from list json",
        })
        self.assertEqual(out, {"decision": "allow"})
        self.assertEqual(self.read_state()["recent"][0]["conversationId"], "conv-recover-1")

        # Truncated/corrupt JSON must also recover cleanly
        self.state_file.write_text("{corrupt json", encoding="utf-8")
        out2 = self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": True,
            "conversationId": "conv-recover-2",
            "lastUserInput": "Recover from corrupt json",
        })
        self.assertEqual(out2, {"decision": "allow"})
        self.assertEqual(self.read_state()["recent"][0]["conversationId"], "conv-recover-2")

    def test_concurrent_hook_writes_lose_no_events(self):
        def worker(i: int):
            return self.run_hook({
                "hookEventName": "Stop",
                "terminationReason": "NO_TOOL_CALL",
                "fullyIdle": True,
                "conversationId": f"conv-par-{i}",
                "lastUserInput": f"Parallel task number {i}",
            })

        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            results = list(pool.map(worker, range(8)))

        for r in results:
            self.assertEqual(r, {"decision": "allow"})

        st = self.read_state()
        ids = {item["conversationId"] for item in st["recent"]}
        self.assertEqual(len(ids), 8)
        self.assertEqual(st["eventSeq"], 8)

    def test_lock_timeout_still_returns_valid_json(self):
        lock_file = self.hook_dir / ".pet-state.lock"
        fd = os.open(str(lock_file), os.O_RDWR | os.O_CREAT, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            t0 = time.monotonic()
            out = self.run_hook({
                "hookEventName": "Stop",
                "terminationReason": "NO_TOOL_CALL",
                "fullyIdle": True,
                "conversationId": "conv-locked",
                "lastUserInput": "Should timeout cleanly",
            })
            elapsed = time.monotonic() - t0
            self.assertEqual(out, {"decision": "allow"})
            self.assertLess(elapsed, 3.0)
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

    def test_subagent_conversation_is_skipped(self):
        class MockHandler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                resp = json.dumps({
                    "id": "conv-sub",
                    "metadata": {"parentConversationId": "conv-parent"},
                    "annotations": {"title": "Subagent Task"},
                }).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(resp)

            def log_message(self, format, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), MockHandler)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            out = self.run_hook(
                {
                    "hookEventName": "Stop",
                    "terminationReason": "NO_TOOL_CALL",
                    "fullyIdle": True,
                    "conversationId": "conv-sub",
                    "lastUserInput": "Internal subagent prompt",
                },
                extra_env={
                    "ANTIGRAVITY_LS_ADDRESS": f"127.0.0.1:{port}",
                    "ANTIGRAVITY_CSRF_TOKEN": "test-token",
                },
            )
            self.assertEqual(out, {"decision": "allow"})
            self.assertFalse(self.state_file.exists())
        finally:
            server.shutdown()
            server.server_close()

    def test_remote_url_rejects_unsafe_instance_id(self):
        (self.hook_dir / "notify-config.json").write_text(
            json.dumps({"remoteInstanceId": "evil.com/../../pwn"}), encoding="utf-8"
        )
        self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": True,
            "conversationId": "conv-safe",
            "lastUserInput": "Test remote url validation",
        })
        self.assertIsNone(self.read_state()["recent"][0]["remoteURL"])

    def test_system_only_subagent_transcript_is_skipped_without_ls_env(self):
        sub_transcript = Path(self.tmp.name) / "sub_transcript.jsonl"
        sub_transcript.write_text(
            json.dumps({
                "step_index": 0,
                "source": "SYSTEM",
                "type": "SYSTEM_MESSAGE",
                "content": "Delegated subagent prompt",
            }) + "\n",
            encoding="utf-8",
        )
        out = self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": True,
            "conversationId": "conv-sub-transcript",
            "transcriptPath": str(sub_transcript),
            "lastUserInput": "",
        })
        self.assertEqual(out, {"decision": "allow"})
        self.assertFalse(self.state_file.exists())

    def test_branched_conversation_sets_is_branch_flag(self):
        branch_transcript = Path(self.tmp.name) / "branch_transcript.jsonl"
        branch_transcript.write_text(
            json.dumps({
                "step_index": 42,
                "source": "USER_EXPLICIT",
                "type": "USER_INPUT",
                "content": "<USER_REQUEST>\nQuick side question from step 42\n</USER_REQUEST>",
            }) + "\n",
            encoding="utf-8",
        )
        out = self.run_hook({
            "hookEventName": "Stop",
            "terminationReason": "NO_TOOL_CALL",
            "fullyIdle": True,
            "conversationId": "conv-branch-42",
            "transcriptPath": str(branch_transcript),
            "lastUserInput": "Quick side question from step 42",
        })
        self.assertEqual(out, {"decision": "allow"})
        st = self.read_state()
        self.assertTrue(st["recent"][0]["isBranch"])


if __name__ == "__main__":
    unittest.main()
