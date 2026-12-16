// Public synthetic cancellation contract inputs. Native lifecycle proof is separate.
const independentScanCancelTable = <String, dynamic>{
  "purpose": "public synthetic planning table; not executed evidence",
  "request_id":
      "1111111111111111111111111111111111111111111111111111111111111111",
  "cases": [
    {
      "state": "no owner or fully drained",
      "reply": {
        "version": 1,
        "id":
            "1111111111111111111111111111111111111111111111111111111111111111",
        "status": "absent",
        "retained": false,
      },
    },
    {
      "state": "initial scan or candidate cancelled",
      "reply": {
        "version": 1,
        "id":
            "1111111111111111111111111111111111111111111111111111111111111111",
        "status": "revoked",
        "retained": false,
      },
    },
    {
      "state": "replacement aborted before commit; exact predecessor survives",
      "reply": {
        "version": 1,
        "id":
            "1111111111111111111111111111111111111111111111111111111111111111",
        "status": "revoked",
        "retained": true,
      },
    },
    {
      "state": "repeat exact settled abort with valid bounded predecessor association",
      "reply": {
        "version": 1,
        "id":
            "1111111111111111111111111111111111111111111111111111111111111111",
        "status": "absent",
        "retained": true,
      },
    },
    {
      "state": "committed undelivered owner closed by exact original scan",
      "reply": {
        "version": 1,
        "id":
            "1111111111111111111111111111111111111111111111111111111111111111",
        "status": "revoked",
        "retained": false,
      },
    },
    {
      "state": "repeat after committed undelivered owner fully drained",
      "reply": {
        "version": 1,
        "id":
            "1111111111111111111111111111111111111111111111111111111111111111",
        "status": "absent",
        "retained": false,
      },
    },
  ],
  "uncertain_cleanup":
      "existing typed failure; no successful retained assertion",
  "invalid_reply_mutations": [
    "missing retained",
    "extra key",
    "retained null",
    "retained integer",
    "retained string",
    "wrong id",
    "wrong version",
    "unknown status",
  ],
  "association_controls": [
    "next intake expires repeat retention",
    "owner retirement expires repeat retention",
    "wrong alias cannot borrow response",
    "stale storage owner cannot retain",
    "local prior state cannot override reply",
  ],
};
