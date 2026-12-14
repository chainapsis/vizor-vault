#!/usr/bin/env python3
"""Required-check execution evidence, independent of baseline equivalence."""

VALID_STATUSES = {"PASSED", "FAILED", "NOT_RUN"}


def build_report(expected, receipts):
    """Summarize normalized receipts; collectors validate raw artifacts first.

    Missing receipts remain visible even after an earlier command aborts. A
    baseline comparison is metadata, never a replacement for execution status.
    """
    unknown = set(receipts) - set(expected)
    if unknown:
        raise ValueError("receipts for unknown checks: " + ", ".join(sorted(unknown)))
    rows = {}
    for name, specification in expected.items():
        required = specification.get("required", True)
        if type(required) is not bool:
            raise ValueError("required must be a boolean: " + name)
        receipt = dict(receipts.get(name, {}))
        status = receipt.get("status", "NOT_RUN")
        if status not in VALID_STATUSES:
            raise ValueError("invalid check status: " + name)
        exit_code = receipt.get("exitCode")
        if exit_code is not None and type(exit_code) is not int:
            raise ValueError("exitCode must be an integer: " + name)
        # Keep observed child failures even if a collector or baseline claimed
        # success. Coverage may be NOT_RUN while its execution row is FAILED.
        if exit_code is not None and exit_code != 0:
            status = "FAILED"
        if status == "NOT_RUN":
            receipt.setdefault("reason", "no_invocation" if required else "not_selected")
        rows[name] = {**receipt, "required": required, "status": status}
        if not required:
            rows[name]["selectionReason"] = specification.get("selectionReason", "not_selected")
    failed = [name for name, row in rows.items() if row["required"] and row["status"] == "FAILED"]
    missing = [name for name, row in rows.items() if row["required"] and row["status"] == "NOT_RUN"]
    return {"checks": rows, "failedChecks": failed, "notRunChecks": missing,
            "complete": not failed and not missing}
