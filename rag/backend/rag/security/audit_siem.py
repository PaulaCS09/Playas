import hashlib
import json
import os
import threading
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional
import httpx

AUDIT_LOG_PATH = os.getenv("AUDIT_LOG_PATH", "/tmp/atlas_immutable_audit.jsonl")
SIEM_WEBHOOK_URL = os.getenv("SIEM_WEBHOOK_URL", "")

class ImmutableAuditLedger:
    """
    Bitácora de auditoría inmutable basada en encadenamiento de hashes SHA-256
    y despachador de alertas de anomalías hacia sistemas SIEM.
    """

    def __init__(self, log_path: str = AUDIT_LOG_PATH):
        self.log_path = log_path
        self._lock = threading.Lock()
        self._anomaly_counters: Dict[str, int] = {}
        os.makedirs(os.path.dirname(self.log_path), exist_ok=True)
        if not os.path.exists(self.log_path):
            with open(self.log_path, "w", encoding="utf-8") as f:
                genesis = {
                    "index": 0,
                    "timestamp": datetime.now(timezone.utc).isoformat(),
                    "event_type": "GENESIS_BLOCK",
                    "prev_hash": "0" * 64,
                }
                genesis["record_hash"] = self._compute_hash(genesis)
                f.write(json.dumps(genesis, ensure_ascii=False) + "\n")

    @staticmethod
    def _compute_hash(record: Dict[str, Any]) -> str:
        payload = {k: v for k, v in record.items() if k != "record_hash"}
        canonical = json.dumps(payload, sort_keys=True, ensure_ascii=False)
        return hashlib.sha256(canonical.encode("utf-8")).hexdigest()

    def _get_last_record(self) -> Dict[str, Any]:
        with open(self.log_path, "r", encoding="utf-8") as f:
            lines = [line.strip() for line in f if line.strip()]
            return json.loads(lines[-1])

    def log_event(
        self,
        event_type: str,
        user_id: str,
        role: str,
        action: str,
        decision: str,
        query_sanitized: Optional[str] = None,
        retrieved_doc_ids: Optional[List[str]] = None,
        mip_levels: Optional[List[str]] = None,
        output_hash: Optional[str] = None,
        metadata: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        with self._lock:
            last = self._get_last_record()
            record = {
                "index": last["index"] + 1,
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "event_type": event_type,
                "user_id": user_id,
                "role": role,
                "action": action,
                "decision": decision,
                "query_sanitized": query_sanitized,
                "retrieved_doc_ids": retrieved_doc_ids or [],
                "mip_levels": mip_levels or [],
                "output_hash": output_hash,
                "metadata": metadata or {},
                "prev_hash": last["record_hash"],
            }
            record["record_hash"] = self._compute_hash(record)

            with open(self.log_path, "a", encoding="utf-8") as f:
                f.write(json.dumps(record, ensure_ascii=False) + "\n")

            if decision in {"DENY", "BLOCKED_INJECTION", "PII_EXFILTRATION_ATTEMPT"}:
                self._evaluate_anomaly_and_alert(record)

            return record

    def _evaluate_anomaly_and_alert(self, record: Dict[str, Any]) -> None:
        key = f"{record['user_id']}:{record['decision']}"
        self._anomaly_counters[key] = self._anomaly_counters.get(key, 0) + 1
        severity = 8 if self._anomaly_counters[key] >= 3 or record["decision"] == "BLOCKED_INJECTION" else 5

        cef_message = (
            f"CEF:0|ATLAS-RAG|SecurityAPI|1.0|{record['decision']}|"
            f"Evento de Seguridad RAG|{severity}|"
            f"suser={record['user_id']} role={record['role']} act={record['action']} "
            f"cs1={record['record_hash']} cs1Label=AuditHash"
        )

        if SIEM_WEBHOOK_URL:
            try:
                httpx.post(
                    SIEM_WEBHOOK_URL,
                    json={"cef": cef_message, "event": record},
                    timeout=2.0,
                )
            except Exception:
                pass

    def verify_integrity(self) -> Dict[str, Any]:
        with self._lock:
            with open(self.log_path, "r", encoding="utf-8") as f:
                lines = [json.loads(line) for line in f if line.strip()]

            for i in range(1, len(lines)):
                prev_rec = lines[i - 1]
                curr_rec = lines[i]
                if curr_rec["prev_hash"] != prev_rec["record_hash"]:
                    return {"valid": False, "corrupted_at_index": curr_rec["index"], "reason": "Broken prev_hash link"}
                if self._compute_hash(curr_rec) != curr_rec["record_hash"]:
                    return {"valid": False, "corrupted_at_index": curr_rec["index"], "reason": "Payload hash mismatch"}

            return {"valid": True, "total_records": len(lines), "latest_hash": lines[-1]["record_hash"]}

audit_ledger = ImmutableAuditLedger()
