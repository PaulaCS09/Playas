import hashlib
import json
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.requests import Request
from starlette.responses import Response
from rag.security.pii_sanitizer import pii_engine
from rag.security.audit_siem import audit_ledger
from rag.security.rbac_auth import current_user_ctx

AUTH_ISSUANCE_PATHS = {"/api/v1/auth/register", "/api/v1/auth/login"}

class APISecurityShieldMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request: Request, call_next):
        response = await call_next(request)

        response.headers["Strict-Transport-Security"] = "max-age=63072000; includeSubDomains; preload"
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["Cache-Control"] = "no-store"

        content_type = response.headers.get("content-type", "")
        if "application/json" in content_type:
            body_chunks = [chunk async for chunk in response.body_iterator]
            raw_bytes = b"".join(body_chunks)

            try:
                decoded_str = raw_bytes.decode("utf-8")
                parsed_json = json.loads(decoded_str)

                issued_token = None
                if request.url.path in AUTH_ISSUANCE_PATHS and isinstance(parsed_json, dict):
                    issued_token = parsed_json.get("access_token")

                sanitized_json, pii_detected = pii_engine.sanitize_payload(parsed_json)

                if issued_token and isinstance(sanitized_json, dict):
                    sanitized_json["access_token"] = issued_token

                final_body = json.dumps(sanitized_json, ensure_ascii=False).encode("utf-8")

                if pii_detected and request.url.path not in AUTH_ISSUANCE_PATHS:
                    user_ctx = current_user_ctx.get()
                    audit_ledger.log_event(
                        event_type="OUTPUT_PII_VALIDATION",
                        user_id=user_ctx.user_id if user_ctx else "anonymous",
                        role=user_ctx.role if user_ctx else "ciudadano",
                        action=f"{request.method} {request.url.path}",
                        decision="PII_EXFILTRATION_ATTEMPT",
                        output_hash=hashlib.sha256(final_body).hexdigest(),
                        metadata={"redacted_entities": pii_detected},
                    )

                headers = dict(response.headers)
                headers["content-length"] = str(len(final_body))
                return Response(
                    content=final_body,
                    status_code=response.status_code,
                    headers=headers,
                    media_type="application/json",
                )
            except Exception:
                return Response(
                    content=raw_bytes,
                    status_code=response.status_code,
                    headers=dict(response.headers),
                    media_type="application/json",
                )

        return response
