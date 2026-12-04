#!/usr/bin/env python3
"""Exercise missing/stale evidence, pagination and the shared-account boundary."""

import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location(
    "merge_gate", Path(__file__).with_name("check-pr-merge-gate.py"),
)
GATE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GATE)
HEAD, OLD = "a" * 40, "b" * 40
AUTHOR = "Author-Lane: Patrol term_6dfbb8df"
AUTHOR_ID = ("Patrol", "term_6dfbb8df")
RECEIPT = f"Independent-Review: lane=Root handle=term_d867234c head={HEAD} verdict=clean"
SENDER = "term_d867234c-8406-435d-bb12-33125e71b681"


def comment(body, number=1, *, bot=False):
    return {"id": number, "body": body, "updated_at": f"2026-12-04T12:{number:02d}:00Z",
            "user": {"login": GATE.CODEX_LOGIN if bot else "piatoss3612", "type": "Bot" if bot else "User"}}


def summary(**overrides):
    code = {"commit_sha": HEAD, "status": "completed", "has_any_findings": False,
            "has_unresolved_findings": False}
    code.update(overrides)
    state = {"code_review": code, "security_review": {"commit_sha": None, "status": None}}
    return comment("<!-- codex-review-state:v1 " + json.dumps(state) + " -->", bot=True)


def thread_page(nodes, more=False, cursor=None):
    return {"data": {"repository": {"pullRequest": {"reviewThreads": {
        "nodes": nodes, "pageInfo": {"hasNextPage": more, "endCursor": cursor},
    }}}}}


class CodexTests(unittest.TestCase):
    def test_exact_completed_clean_state_passes(self):
        self.assertTrue(GATE.codex_check([summary()], HEAD)["ok"])

    def test_missing_stale_running_findings_and_null_do_not_pass(self):
        cases = [[], [summary(commit_sha=OLD)], [summary(status="running")],
                 [summary(has_any_findings=True)], [summary(has_unresolved_findings=True)],
                 [summary(has_any_findings=None)], [summary(has_any_findings="false")]]
        for comments in cases:
            with self.subTest(comments=comments):
                self.assertFalse(GATE.codex_check(comments, HEAD)["ok"])

    def test_spoofed_bot_login_and_short_receipt_are_not_evidence(self):
        forged = summary()
        forged["user"]["type"] = "User"
        for comments in [[forged], [comment("<!-- codex-review-receipt:v1 --> Reviewed commit: aaaaaaaaaa", bot=True)]]:
            self.assertFalse(GATE.codex_check(comments, HEAD)["ok"])

    def test_newer_running_or_malformed_summary_invalidates_old_clean_state(self):
        for body in [summary(status="running")["body"], "<!-- codex-review-state:v1 {} -->",
                     "<!-- codex-review-state:v1 [null] -->", "<!-- codex-review-state:v1 broken -->"]:
            self.assertFalse(GATE.codex_check([summary(), comment(body, 2, bot=True)], HEAD)["ok"])

    def test_active_same_head_security_review_must_also_be_clean(self):
        original = summary()
        for security in [{"commit_sha": HEAD, "status": "running"},
                         {"commit_sha": HEAD, "status": None, "has_any_findings": True,
                          "has_unresolved_findings": True},
                         {"commit_sha": HEAD, "status": None},
                         {"commit_sha": HEAD, "status": "completed", "has_any_findings": True},
                         {"commit_sha": OLD, "status": "completed"}]:
            state = json.loads(GATE.STATE.search(original["body"])[1])
            state["security_review"] = security
            item = comment("<!-- codex-review-state:v1 " + json.dumps(state) + " -->", bot=True)
            self.assertEqual(GATE.codex_check([item], HEAD)["ok"], security["commit_sha"] == OLD)


class LaneTests(unittest.TestCase):
    def test_shared_github_account_different_lane_can_supply_receipt(self):
        result, receipts = GATE.lane_check([comment(RECEIPT)], AUTHOR, HEAD)
        self.assertTrue(result["ok"])
        self.assertEqual(receipts[0]["handle"], "term_d867234c")

    def test_missing_author_missing_receipt_stale_self_and_quoted_receipts_fail(self):
        cases = [("", RECEIPT), (AUTHOR + "\n" + AUTHOR, RECEIPT), (AUTHOR, "Reviewed independently; clean"),
                 (AUTHOR, RECEIPT.replace(HEAD, OLD)), (AUTHOR, RECEIPT.replace("Root", "Patrol")),
                 (AUTHOR, RECEIPT.replace("Root", "PATROL")),
                 (AUTHOR, RECEIPT.replace("term_d867234c", "term_6dfbb8df")),
                 (AUTHOR, "```\n" + RECEIPT + "\n```"), (AUTHOR, "> " + RECEIPT)]
        for author, body in cases:
            with self.subTest(author=author, body=body):
                self.assertFalse(GATE.lane_check([comment(body)], author, HEAD)[0]["ok"])

    def test_later_changes_blocks_previous_clean_and_another_clean_reviewer(self):
        other = RECEIPT.replace("Root", "Android").replace("term_d867234c", "term_7f823b9c")
        comments = [comment(RECEIPT), comment(RECEIPT.replace("clean", "changes"), 2), comment(other, 3)]
        self.assertFalse(GATE.lane_check(comments, AUTHOR, HEAD)[0]["ok"])

    def test_later_clean_replaces_changes_for_the_same_reviewer(self):
        comments = [comment(RECEIPT.replace("clean", "changes")), comment(RECEIPT, 2)]
        self.assertTrue(GATE.lane_check(comments, AUTHOR, HEAD)[0]["ok"])

    def test_newer_stale_receipt_is_not_replaced_by_an_older_clean_receipt(self):
        comments = [comment(RECEIPT), comment(RECEIPT.replace(HEAD, OLD), 2)]
        self.assertFalse(GATE.lane_check(comments, AUTHOR, HEAD)[0]["ok"])


class SourceTests(unittest.TestCase):
    def test_comment_pagination_slurps_all_pages_including_empty(self):
        with patch.object(GATE, "run_json", return_value=[[summary()], [comment(RECEIPT)], []]) as run:
            self.assertEqual(len(GATE.read_comments(167)), 2)
        self.assertIn("--paginate", run.call_args.args[0])
        self.assertIn("--slurp", run.call_args.args[0])

    def test_missing_comment_pages_are_not_an_empty_list(self):
        for data in [None, [], {}, [None], [[{}]]]:
            with self.subTest(data=data), patch.object(GATE, "run_json", return_value=data):
                with self.assertRaises(GATE.EvidenceError):
                    GATE.read_comments(167)

    def test_thread_pagination_includes_unresolved_second_page(self):
        pages = [thread_page([{"id": "one", "isResolved": True}], True, "next"),
                 thread_page([{"id": "two", "isResolved": False}])]
        with patch.object(GATE, "run_json", side_effect=pages) as run:
            threads = GATE.read_threads(167)
        self.assertFalse(threads[1]["isResolved"])
        self.assertIn("cursor=next", run.call_args.args[0])

    def test_missing_partial_error_and_nonadvancing_thread_pages_fail(self):
        for pages in [[{}], [thread_page([{"id": "one"}])],
                      [dict(thread_page([]), errors=[{"message": "partial"}])],
                      [thread_page([], True)],
                      [thread_page([], True, "x"), thread_page([], True, "x")],
                      [thread_page([{"id": "one", "isResolved": True}], True, "x"),
                       thread_page([{"id": "one", "isResolved": True}])]]:
            with self.subTest(pages=pages), patch.object(GATE, "run_json", side_effect=pages):
                with self.assertRaises(GATE.EvidenceError):
                    GATE.read_threads(167)

    def test_orca_sender_must_match_not_a_handle_written_in_body(self):
        receipts = GATE.lane_check([comment(RECEIPT)], AUTHOR, HEAD)[1]
        for sender, body, expected in [(SENDER, RECEIPT, True),
                                       ("term_6dfbb8df-afe7-407d-b85d-599989474ac6", RECEIPT, False),
                                       (SENDER, RECEIPT.replace(HEAD, OLD), False)]:
            data = {"ok": True, "result": {"messages": [{"id": "msg_original", "sequence": 10,
                    "from_handle": sender, "body": body}]}}
            with self.subTest(sender=sender, body=body), patch.object(GATE, "run_json", return_value=data):
                self.assertEqual(GATE.verify_provenance(receipts, AUTHOR_ID)["ok"], expected)

    def test_unavailable_orca_never_confirms_provenance(self):
        with patch.object(GATE, "run_json", side_effect=GATE.EvidenceError("unavailable")):
            self.assertFalse(GATE.verify_provenance([{}], AUTHOR_ID)["ok"])

    def test_newer_original_sender_revocation_cannot_reuse_older_clean_receipt(self):
        receipts = GATE.lane_check([comment(RECEIPT)], AUTHOR, HEAD)[1]
        messages = [{"id": "msg_new", "sequence": 20, "from_handle": SENDER,
                     "body": RECEIPT.replace("clean", "changes")},
                    {"id": "msg_old", "sequence": 10, "from_handle": SENDER, "body": RECEIPT}]
        for order in [messages, list(reversed(messages))]:
            data = {"ok": True, "result": {"messages": order}}
            with self.subTest(order=order), patch.object(GATE, "run_json", return_value=data):
                self.assertFalse(GATE.verify_provenance(receipts, AUTHOR_ID)["ok"])

    def test_unrelated_head_does_not_supersede_original_review_for_this_head(self):
        receipts = GATE.lane_check([comment(RECEIPT)], AUTHOR, HEAD)[1]
        data = {"ok": True, "result": {"messages": [
            {"id": "msg_new", "sequence": 20, "from_handle": SENDER, "body": RECEIPT.replace(HEAD, OLD)},
            {"id": "msg_old", "sequence": 10, "from_handle": SENDER, "body": RECEIPT},
        ]}}
        with patch.object(GATE, "run_json", return_value=data):
            self.assertTrue(GATE.verify_provenance(receipts, AUTHOR_ID)["ok"])

    def test_fresh_original_clean_can_supersede_changes_but_missing_sequence_cannot(self):
        receipts = GATE.lane_check([comment(RECEIPT)], AUTHOR, HEAD)[1]
        messages = [{"id": "msg_old", "sequence": 10, "from_handle": SENDER,
                     "body": RECEIPT.replace("clean", "changes")},
                    {"id": "msg_new", "sequence": 20, "from_handle": SENDER, "body": RECEIPT}]
        data = {"ok": True, "result": {"messages": messages}}
        with patch.object(GATE, "run_json", return_value=data):
            self.assertTrue(GATE.verify_provenance(receipts, AUTHOR_ID)["ok"])
            del messages[0]["sequence"]
            self.assertFalse(GATE.verify_provenance(receipts, AUTHOR_ID)["ok"])

    def test_orca_cli_honors_host_selection_and_avoids_linux_screen_reader(self):
        cases = [({"ORCA_CLI_COMMAND": "/opt/Orca CLI/orca"}, "linux", "/opt/Orca CLI/orca"),
                 ({"ORCA_DEV_REPO_ROOT": "/dev"}, "darwin", "orca-dev"),
                 ({}, "linux", "orca-ide"),
                 ({"ORCA_TERMINAL_HANDLE": "term_owned"}, "linux", "orca"),
                 ({}, "darwin", "orca")]
        for env, platform, expected in cases:
            with self.subTest(env=env, platform=platform), patch.dict(GATE.os.environ, env, clear=True), \
                    patch.object(GATE.sys, "platform", platform):
                self.assertEqual(GATE.orca_cli(), expected)

    def test_authors_own_original_decision_is_excluded_by_either_identity(self):
        receipts = GATE.lane_check([comment(RECEIPT)], AUTHOR, HEAD)[1]
        for lane, handle in [("Patrol", "term_6dfbb8df"), ("Alias", "term_6dfbb8df"),
                             ("Patrol", "term_7f823b9c")]:
            author_line = f"Independent-Review: lane={lane} handle={handle} head={HEAD} verdict=changes"
            sender = ("term_6dfbb8df-afe7-407d-b85d-599989474ac6" if handle == "term_6dfbb8df"
                      else "term_7f823b9c-0aea-48ec-a164-4487f7e4caf3")
            data = {"ok": True, "result": {"messages": [
                {"id": "root", "sequence": 10, "from_handle": SENDER, "body": RECEIPT},
                {"id": "author", "sequence": 20, "from_handle": sender, "body": author_line},
            ]}}
            with self.subTest(lane=lane, handle=handle), patch.object(GATE, "run_json", return_value=data):
                self.assertTrue(GATE.verify_provenance(receipts, AUTHOR_ID)["ok"])

    def test_subprocess_uses_argument_array_and_redacts_errors(self):
        with patch.object(GATE.subprocess, "run", side_effect=subprocess.CalledProcessError(1, "gh", stderr="PRIVATE DATA")) as run:
            with self.assertRaises(GATE.EvidenceError) as error:
                GATE.run_json(["gh", "api", "endpoint"])
        self.assertNotIn("PRIVATE DATA", str(error.exception))
        self.assertNotIn("shell", run.call_args.kwargs)


class IntegratedGateTests(unittest.TestCase):
    def inspect(self, *, base=GATE.DEFAULT_BASE, comments=None, threads=None, provenance=True, after=None):
        pr = {"head": HEAD, "base": base, "body": AUTHOR}
        with patch.object(GATE, "read_pr", side_effect=[pr, after or copy.deepcopy(pr)]), \
                patch.object(GATE, "read_comments", return_value=comments if comments is not None else [summary(), comment(RECEIPT, 2)]), \
                patch.object(GATE, "read_threads", return_value=threads or []), \
                patch.object(GATE, "verify_provenance", return_value=GATE.check(provenance, "original inbox evidence")):
            return GATE.inspect(167, GATE.DEFAULT_BASE)

    def test_complete_gate_exits_zero(self):
        self.assertEqual(self.inspect()["exit_code"], 0)

    def test_wrong_base_unresolved_thread_and_missing_receipt_exit_one(self):
        for args in [{"base": "develop"}, {"threads": [{"id": "one", "isResolved": False}]},
                     {"comments": [summary()]}]:
            with self.subTest(args=args):
                self.assertEqual(self.inspect(**args)["exit_code"], 1)

    def test_unverified_provenance_exits_two_even_with_all_github_checks_passed(self):
        self.assertEqual(self.inspect(provenance=False)["exit_code"], 2)

    def test_complete_inspect_rejects_clean_github_receipt_revoked_in_orca(self):
        pr = {"head": HEAD, "base": GATE.DEFAULT_BASE, "body": AUTHOR}
        data = {"ok": True, "result": {"messages": [
            {"id": "msg_new", "sequence": 20, "from_handle": SENDER,
             "body": RECEIPT.replace("clean", "changes")},
            {"id": "msg_old", "sequence": 10, "from_handle": SENDER, "body": RECEIPT},
        ]}}
        with patch.object(GATE, "read_pr", return_value=pr), \
                patch.object(GATE, "read_comments", return_value=[summary(), comment(RECEIPT, 2)]), \
                patch.object(GATE, "read_threads", return_value=[]), \
                patch.object(GATE, "run_json", return_value=data):
            self.assertEqual(GATE.inspect(167, GATE.DEFAULT_BASE)["exit_code"], 2)

    def test_complete_inspect_does_not_erase_revocation_when_reviewer_reviews_another_pr(self):
        pr = {"head": HEAD, "base": GATE.DEFAULT_BASE, "body": AUTHOR}
        android = RECEIPT.replace("Root", "Android").replace("term_d867234c", "term_7f823b9c")
        messages = [
            {"id": "root_old", "sequence": 10, "from_handle": SENDER, "body": RECEIPT},
            {"id": "android", "sequence": 15, "from_handle": "term_7f823b9c-0aea-48ec-a164-4487f7e4caf3", "body": android},
            {"id": "root_changes", "sequence": 20, "from_handle": SENDER, "body": RECEIPT.replace("clean", "changes")},
            {"id": "root_other_pr", "sequence": 30, "from_handle": SENDER, "body": RECEIPT.replace(HEAD, OLD)},
        ]
        with patch.object(GATE, "read_pr", return_value=pr), \
                patch.object(GATE, "read_comments", return_value=[summary(), comment(RECEIPT, 2), comment(android, 3)]), \
                patch.object(GATE, "read_threads", return_value=[]), \
                patch.object(GATE, "run_json", return_value={"ok": True, "result": {"messages": messages}}):
            self.assertEqual(GATE.inspect(167, GATE.DEFAULT_BASE)["exit_code"], 2)

    def test_original_independent_changes_blocks_without_a_github_clean_candidate(self):
        pr = {"head": HEAD, "base": GATE.DEFAULT_BASE, "body": AUTHOR}
        android = RECEIPT.replace("Root", "Android").replace("term_d867234c", "term_7f823b9c")
        messages = [
            {"id": "android", "sequence": 15, "from_handle": "term_7f823b9c-0aea-48ec-a164-4487f7e4caf3", "body": android},
            {"id": "root_changes", "sequence": 20, "from_handle": SENDER, "body": RECEIPT.replace("clean", "changes")},
        ]
        with patch.object(GATE, "read_pr", return_value=pr), \
                patch.object(GATE, "read_comments", return_value=[summary(), comment(android, 3)]), \
                patch.object(GATE, "read_threads", return_value=[]), \
                patch.object(GATE, "run_json", return_value={"ok": True, "result": {"messages": messages}}):
            self.assertEqual(GATE.inspect(167, GATE.DEFAULT_BASE)["exit_code"], 2)

    def test_head_base_or_author_declaration_changes_abort_the_snapshot(self):
        for key, value in [("head", OLD), ("base", "develop"), ("body", AUTHOR + " altered")]:
            after = {"head": HEAD, "base": GATE.DEFAULT_BASE, "body": AUTHOR}
            after[key] = value
            with self.subTest(key=key), self.assertRaises(GATE.EvidenceError):
                self.inspect(after=after)

    def test_cli_json_error_is_nonzero_and_does_not_claim_a_pass(self):
        output = io.StringIO()
        with patch.object(GATE, "inspect", side_effect=GATE.EvidenceError("API unavailable")), contextlib.redirect_stdout(output):
            self.assertEqual(GATE.main(["167", "--json"]), 2)
        self.assertEqual(json.loads(output.getvalue())["exit_code"], 2)


if __name__ == "__main__":
    unittest.main()
