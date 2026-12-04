#!/usr/bin/env python3
"""Read-only PR gate. Exit 0: verified, 1: failed, 2: evidence unavailable.

Requires authenticated gh; Orca inbox supplies shared-account lane provenance.
An unavailable Orca receipt requires Patrol's manual comparison, not a pass.
This snapshot does not merge or eliminate changes after the final API read.

PR body: Author-Lane: <lane> <term_8hex>
Reviewer comment (entire body): Independent-Review: lane=<lane>
handle=<term_8hex> head=<40hex> verdict=clean|changes (one line).
Send that same line through Orca from the reviewing lane. --base overrides the
expected base for explicit historical audits; it does not infer a merge target.
"""

import argparse
import json
import os
import re
import subprocess
import sys


REPO = "chainapsis/vizor-offline-wallet-poc"
DEFAULT_BASE = "rowan/vault-v0.0.3-prep-20261204"
CODEX_LOGIN = "chatgpt-codex-connector[bot]"
SHA = r"[0-9a-f]{40}"
LANE = r"[A-Za-z0-9_-]+"
HANDLE = r"term_[0-9a-f]{8}"
AUTHOR = re.compile(rf"Author-Lane: ({LANE}) ({HANDLE})")
RECEIPT = re.compile(
    rf"Independent-Review: lane=({LANE}) handle=({HANDLE}) "
    rf"head=({SHA}) verdict=(clean|changes)"
)
STATE = re.compile(r"<!-- codex-review-state:v1 (.*?) -->", re.DOTALL)
THREAD_QUERY = """
query($number: Int!, $cursor: String) {
  repository(owner: "chainapsis", name: "vizor-offline-wallet-poc") {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $cursor) {
        nodes { id isResolved }
        pageInfo { hasNextPage endCursor }
      }
    }
  }
}
"""


class EvidenceError(Exception):
    """Missing or incomplete source data cannot satisfy a gate."""


def run_json(command):
    try:
        result = subprocess.run(
            command, check=True, capture_output=True, text=True, timeout=60,
        )
        return json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        # Do not echo API bodies, auth diagnostics or arbitrary review text.
        raise EvidenceError(f"{command[0]} request failed ({type(error).__name__})") from error


def require(condition, message):
    if not condition:
        raise EvidenceError(message)


def read_pr(number):
    pr = run_json(["gh", "api", "--hostname", "github.com", f"repos/{REPO}/pulls/{number}"])
    require(isinstance(pr, dict) and pr.get("number") == number, "missing PR metadata")
    require(isinstance(pr.get("head"), dict) and isinstance(pr.get("base"), dict), "missing PR refs")
    require(isinstance(pr["head"].get("sha"), str) and re.fullmatch(SHA, pr["head"]["sha"]), "invalid PR head")
    require(isinstance(pr["base"].get("ref"), str) and pr["base"]["ref"], "missing PR base")
    require(pr.get("body") is None or isinstance(pr.get("body"), str), "invalid PR body")
    return {"head": pr["head"]["sha"], "base": pr["base"]["ref"], "body": pr.get("body") or ""}


def read_comments(number):
    pages = run_json([
        "gh", "api", "--hostname", "github.com", "--paginate", "--slurp",
        f"repos/{REPO}/issues/{number}/comments?per_page=100",
    ])
    require(isinstance(pages, list) and pages, "missing comment pages")
    comments = []
    for page in pages:
        require(isinstance(page, list), "incomplete comment page")
        for comment in page:
            require(isinstance(comment, dict), "invalid comment")
            require(type(comment.get("id")) is int and isinstance(comment.get("body"), str), "incomplete comment")
            require(isinstance(comment.get("updated_at"), str) and comment["updated_at"], "missing comment timestamp")
            require(isinstance(comment.get("user"), dict), "missing comment author")
            comments.append(comment)
    return comments


def read_threads(number):
    threads, seen_cursors, seen_ids, cursor = [], set(), set(), None
    while True:
        command = [
            "gh", "api", "--hostname", "github.com", "graphql",
            "-f", f"query={THREAD_QUERY}", "-F", f"number={number}",
        ]
        if cursor is not None:
            command += ["-f", f"cursor={cursor}"]
        data = run_json(command)
        require(isinstance(data, dict) and not data.get("errors"), "GraphQL thread query failed")
        try:
            page = data["data"]["repository"]["pullRequest"]["reviewThreads"]
            nodes, info = page["nodes"], page["pageInfo"]
            more, end = info["hasNextPage"], info["endCursor"]
        except (KeyError, TypeError) as error:
            raise EvidenceError("missing reviewThreads/pageInfo") from error
        require(isinstance(nodes, list) and type(more) is bool, "incomplete thread page")
        for node in nodes:
            require(isinstance(node, dict) and isinstance(node.get("id"), str), "missing thread id")
            require(type(node.get("isResolved")) is bool, "missing thread resolution")
            require(node["id"] not in seen_ids, "duplicate thread across pages")
            seen_ids.add(node["id"])
            threads.append(node)
        if not more:
            return threads
        require(isinstance(end, str) and end and end not in seen_cursors, "thread pagination did not advance")
        seen_cursors.add(end)
        cursor = end


def check(ok, detail):
    return {"ok": bool(ok), "detail": detail}


def codex_check(comments, head):
    summaries = [c for c in comments if c["user"].get("login") == CODEX_LOGIN
                 and c["user"].get("type") == "Bot" and "codex-review-state:v1" in c["body"]]
    if not summaries:
        return check(False, "missing trusted Codex machine-state comment; reactions/short receipts are insufficient")
    latest = max(summaries, key=lambda c: (c["updated_at"], c["id"]))
    matches = STATE.findall(latest["body"])
    try:
        require(len(matches) == 1, "ambiguous Codex state")
        state = json.loads(matches[0])
        require(isinstance(state, dict), "invalid Codex state")
        code = state.get("code_review")
        require(isinstance(code, dict), "missing code review")
        clean = (code.get("commit_sha") == head and code.get("status") == "completed"
                 and code.get("has_any_findings") is False
                 and code.get("has_unresolved_findings") is False)
        security = state.get("security_review")
        if isinstance(security, dict) and security.get("commit_sha") == head:
            clean = clean and (security.get("status") == "completed"
                               and security.get("has_any_findings") is False
                               and security.get("has_unresolved_findings") is False)
    except (EvidenceError, ValueError):
        return check(False, "latest trusted Codex state is malformed")
    return check(clean, f"Codex comment {latest['id']}: " + (
        "completed, exact head, no findings" if clean else "stale, incomplete or reports findings"))


def author_identity(body):
    authors = [AUTHOR.fullmatch(line.strip()) for line in body.splitlines()]
    authors = [match for match in authors if match]
    return authors[0].groups() if len(authors) == 1 else None


def lane_check(comments, body, head):
    author = author_identity(body)
    if author is None:
        return check(False, "require exactly one Author-Lane: <lane> <term_8hex> line"), []
    author_lane, author_handle = author
    latest = {}
    for comment in sorted(comments, key=lambda c: (c["updated_at"], c["id"])):
        match = RECEIPT.fullmatch(comment["body"].strip())
        if match:
            lane, handle, sha, verdict = match.groups()
            latest[(lane.lower(), handle)] = {
                "lane": lane, "handle": handle, "head": sha, "verdict": verdict,
                "line": comment["body"].strip(), "comment_id": comment["id"],
            }
    current = [r for r in latest.values() if r["head"] == head
               and r["lane"].lower() != author_lane.lower() and r["handle"] != author_handle]
    if any(r["verdict"] == "changes" for r in current):
        return check(False, "independent exact-head receipt requests changes"), []
    clean = [r for r in current if r["verdict"] == "clean"]
    return check(bool(clean), "independent exact-head clean receipt present" if clean else
                 "missing independent exact-head clean receipt (author prose, stale or self-review do not qualify)"), clean


def orca_cli():
    if os.environ.get("ORCA_CLI_COMMAND"):
        return os.environ["ORCA_CLI_COMMAND"]
    if os.environ.get("ORCA_DEV_REPO_ROOT"):
        return "orca-dev"
    if sys.platform.startswith("linux") and not os.environ.get("ORCA_TERMINAL_HANDLE"):
        return "orca-ide"
    return "orca"


def verify_provenance(receipts, author):
    """Use each reviewer's latest original decision; an old match is not approval."""
    try:
        data = run_json([orca_cli(), "orchestration", "inbox", "--full", "--limit", "1000", "--json"])
        require(isinstance(data, dict) and data.get("ok") is True, "Orca inbox unavailable")
        messages = data["result"]["messages"]
        require(isinstance(messages, list), "missing Orca messages")
        author_lane, author_handle = author
        head = receipts[0]["head"]
        latest = {}
        for message in messages:
            if not isinstance(message, dict):
                continue
            sender, body = message.get("from_handle"), message.get("body")
            if (not isinstance(sender, str) or not re.fullmatch(
                    r"term_[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", sender)
                    or not isinstance(body, str)):
                continue
            matches = [RECEIPT.fullmatch(line.strip()) for line in body.splitlines()]
            matches = [match for match in matches if match]
            for match in matches:
                lane, handle, sha, verdict = match.groups()
                key = (lane.lower(), handle, sha)
                # Scan every independent decision for this head, including a
                # reviewer whose GitHub receipt is absent. Other PRs stay out.
                if (sha != head or sender[:13] != handle
                        or lane.lower() == author_lane.lower() or handle == author_handle):
                    continue
                require(len(matches) == 1, "ambiguous Orca review receipt")
                require(type(message.get("sequence")) is int and message["sequence"] > 0,
                        "missing authoritative Orca message sequence")
                require(isinstance(message.get("id"), str) and message["id"], "missing Orca message id")
                previous = latest.get(key)
                if previous and previous["sequence"] == message["sequence"]:
                    require(previous["id"] == message["id"], "ambiguous Orca message ordering")
                if previous is None or message["sequence"] > previous["sequence"]:
                    latest[key] = dict(message, line=match[0], head=sha, verdict=verdict)
        confirmed = None
        for message in latest.values():
            if message["verdict"] == "changes":
                return check(False, f"Orca {message['id']}: latest original reviewer decision requests changes")
        for receipt in receipts:
            message = latest.get((receipt["lane"].lower(), receipt["handle"], receipt["head"]))
            if message is None:
                continue
            if message["line"] == receipt["line"]:
                confirmed = message["id"]
        if confirmed:
            return check(True, f"Orca {confirmed} matches latest reviewer sender and exact receipt")
    except (EvidenceError, KeyError, TypeError):
        pass
    return check(False, "MANUAL REQUIRED: Patrol must compare this receipt with the same-head review from its original Orca sender; unavailable/unstructured/older-than-1000 records are not a pass")


def inspect(number, base):
    before = read_pr(number)
    comments, threads = read_comments(number), read_threads(number)
    lane, receipts = lane_check(comments, before["body"], before["head"])
    checks = {
        "base": check(before["base"] == base, f"actual={before['base']} expected={base}"),
        "codex": codex_check(comments, before["head"]),
        "threads": check(all(t["isResolved"] for t in threads),
                         f"{sum(not t['isResolved'] for t in threads)} unresolved / {len(threads)} threads"),
        "independent": lane,
    }
    provenance = verify_provenance(receipts, author_identity(before["body"])) if receipts else check(False, "no qualifying receipt to verify")
    require(read_pr(number) == before, "PR head, base or author-lane declaration changed during inspection; rerun")
    github_ok = all(item["ok"] for item in checks.values())
    exit_code = 1 if not github_ok else (0 if provenance["ok"] else 2)
    return {
        "repository": REPO, "pr": number, "head": before["head"], "base": before["base"],
        "checks": checks, "provenance": provenance, "exit_code": exit_code,
        "note": "Read-only snapshot; does not merge. Recheck at merge time.",
    }


def positive_number(value):
    if not value.isascii() or not value.isdigit() or int(value) < 1:
        raise argparse.ArgumentTypeError("PR must be a positive integer")
    return int(value)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pr", type=positive_number)
    parser.add_argument("--base", default=DEFAULT_BASE, help="expected base (default: current prep branch)")
    parser.add_argument("--json", action="store_true", help="emit structured check results")
    args = parser.parse_args(argv)
    try:
        result = inspect(args.pr, args.base)
    except EvidenceError as error:
        result = {"repository": REPO, "pr": args.pr, "error": str(error), "exit_code": 2}
    if args.json:
        print(json.dumps(result, indent=2))
    elif "error" in result:
        print(f"UNVERIFIED: {result['error']}")
    else:
        print(f"PR #{args.pr} head={result['head']}")
        for name, item in result["checks"].items():
            print(f"{'PASS' if item['ok'] else 'FAIL'} {name}: {item['detail']}")
        item = result["provenance"]
        print(f"{'PASS' if item['ok'] else 'UNVERIFIED'} provenance: {item['detail']}")
        print(result["note"])
    return result["exit_code"]


if __name__ == "__main__":
    sys.exit(main())
