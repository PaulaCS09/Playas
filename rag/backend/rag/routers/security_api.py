import hashlib
from typing import Any, Dict, List
from fastapi import APIRouter, Depends, HTTPException, status
from rag.schemas.auth import (
    AuthTokenResponse,
    SecureDocumentIngestRequest,
    SecureRAGQueryRequest,
    UserLoginRequest,
    UserRegisterRequest,
)
from rag.security.audit_siem import audit_ledger
from rag.security.governance import MIPLevel, governance_guard
from rag.security.pii_sanitizer import pii_engine
from rag.security.rbac_auth import (
    UserIdentityContext,
    create_access_token,
    filter_documents_by_rbac_abac,
    pwd_context,
    resolve_user_identity,
)

router = APIRouter(prefix="/api/v1", tags=["Security & Governance"])

_users_store: Dict[str, Dict[str, Any]] = {}
_governed_docs_store: List[Dict[str, Any]] = []

@router.post("/auth/register", response_model=AuthTokenResponse, status_code=status.HTTP_201_CREATED)
async def register_user(payload: UserRegisterRequest):
    if payload.correo in _users_store:
        raise HTTPException(status_code=400, detail="El correo ya se encuentra registrado.")

    user_id = f"usr_{len(_users_store) + 1:04d}"
    hashed_pw = pwd_context.hash(payload.password)

    _users_store[payload.correo] = {
        "user_id": user_id,
        "nombre_completo": payload.nombre_completo,
        "correo": payload.correo,
        "cedula_enc": governance_guard.encrypt_at_rest(payload.cedula),
        "telefono_enc": governance_guard.encrypt_at_rest(payload.telefono),
        "hashed_password": hashed_pw,
        "role": payload.role,
        "department": payload.department,
    }

    token = create_access_token(user_id, pii_engine.mask_email(payload.correo), payload.role, payload.department)

    audit_ledger.log_event(
        event_type="USER_REGISTRATION",
        user_id=user_id,
        role=payload.role,
        action="POST /api/v1/auth/register",
        decision="ALLOW",
        metadata={"department": payload.department},
    )

    return AuthTokenResponse(
        access_token=token,
        user_id=user_id,
        nombre_completo=payload.nombre_completo,
        correo=payload.correo,
        role=payload.role,
    )

@router.post("/auth/login", response_model=AuthTokenResponse)
async def login_user(payload: UserLoginRequest):
    user = _users_store.get(payload.correo)
    if not user or not pwd_context.verify(payload.password, user["hashed_password"]):
        audit_ledger.log_event(
            event_type="AUTH_LOGIN_FAILED",
            user_id=pii_engine.mask_email(payload.correo),
            role="unknown",
            action="POST /api/v1/auth/login",
            decision="DENY",
        )
        raise HTTPException(status_code=401, detail="Credenciales inválidas.")

    token = create_access_token(
        user["user_id"],
        pii_engine.mask_email(user["correo"]),
        user["role"],
        user["department"],
    )

    audit_ledger.log_event(
        event_type="AUTH_LOGIN_SUCCESS",
        user_id=user["user_id"],
        role=user["role"],
        action="POST /api/v1/auth/login",
        decision="ALLOW",
    )

    return AuthTokenResponse(
        access_token=token,
        user_id=user["user_id"],
        nombre_completo=user["nombre_completo"],
        correo=user["correo"],
        role=user["role"],
    )

@router.post("/security/ingest")
async def secure_ingest_document(
    payload: SecureDocumentIngestRequest,
    identity: UserIdentityContext = Depends(resolve_user_identity),
):
    if identity.role not in {"admin", "gestor_ambiental"}:
        audit_ledger.log_event(
            event_type="DOCUMENT_INGESTION",
            user_id=identity.user_id,
            role=identity.role,
            action="POST /api/v1/security/ingest",
            decision="DENY",
        )
        raise HTTPException(status_code=403, detail="Privilegios insuficientes para indexar documentos.")

    try:
        prepared = governance_guard.validate_and_prepare_document_for_ingestion(
            doc_id=payload.doc_id,
            raw_content=payload.content,
            source_authority=payload.source_authority,
            doc_version=payload.doc_version,
            expected_sha256=payload.sha256_checksum,
            mip_level=MIPLevel(payload.mip_level),
            domain_index=payload.domain_index,
        )
        prepared["metadata"]["department"] = payload.department
        _governed_docs_store.append(
            {
                "doc_id": prepared["doc_id"],
                "content": prepared["clean_text_for_embedding"],
                "metadata": prepared["metadata"],
            }
        )

        audit_ledger.log_event(
            event_type="DOCUMENT_INGESTION",
            user_id=identity.user_id,
            role=identity.role,
            action="POST /api/v1/security/ingest",
            decision="ALLOW",
            retrieved_doc_ids=[payload.doc_id],
            mip_levels=[prepared["metadata"]["mip_label"]],
        )
        return {"status": "indexed", "doc_id": payload.doc_id, "governance": prepared["metadata"]}

    except ValueError as exc:
        audit_ledger.log_event(
            event_type="INGESTION_THREAT_BLOCKED",
            user_id=identity.user_id,
            role=identity.role,
            action="POST /api/v1/security/ingest",
            decision="BLOCKED_INJECTION",
            metadata={"reason": str(exc)},
        )
        raise HTTPException(status_code=400, detail=str(exc))

@router.post("/security/query")
async def secure_rag_query(
    payload: SecureRAGQueryRequest,
    identity: UserIdentityContext = Depends(resolve_user_identity),
):
    sanitized_query, _ = pii_engine.sanitize_text(payload.query)

    try:
        index_docs = [
            d for d in _governed_docs_store
            if d["metadata"].get("domain_index") == payload.domain_index
        ]
        authorized_docs = filter_documents_by_rbac_abac(identity, index_docs, payload.domain_index)
    except PermissionError as exc:
        audit_ledger.log_event(
            event_type="RAG_QUERY_ACCESS_DENIED",
            user_id=identity.user_id,
            role=identity.role,
            action="POST /api/v1/security/query",
            decision="DENY",
            query_sanitized=sanitized_query,
            metadata={"reason": str(exc)},
        )
        raise HTTPException(status_code=403, detail=str(exc))

    try:
        hardened_prompt = governance_guard.enforce_context_isolation_and_build_prompt(
            user_query=payload.query,
            authorized_docs=authorized_docs,
            max_allowed_mip=identity.max_mip,
        )
    except PermissionError as exc:
        audit_ledger.log_event(
            event_type="PROMPT_INJECTION_BLOCKED",
            user_id=identity.user_id,
            role=identity.role,
            action="POST /api/v1/security/query",
            decision="BLOCKED_INJECTION",
            query_sanitized=sanitized_query,
            metadata={"reason": str(exc)},
        )
        raise HTTPException(status_code=400, detail=str(exc))

    raw_model_response = (
        f"Respuesta generada bajo identidad '{identity.user_id}' (rol: {identity.role}) "
        f"usando {len(authorized_docs)} documento(s) autorizado(s) del índice '{payload.domain_index}'."
    )
    validated_output, _ = pii_engine.sanitize_text(raw_model_response)

    doc_ids = [d["doc_id"] for d in authorized_docs]
    mip_labels = list({d["metadata"]["mip_label"] for d in authorized_docs})

    audit_ledger.log_event(
        event_type="RAG_QUERY_EXECUTED",
        user_id=identity.user_id,
        role=identity.role,
        action="POST /api/v1/security/query",
        decision="ALLOW",
        query_sanitized=sanitized_query,
        retrieved_doc_ids=doc_ids,
        mip_levels=mip_labels,
        output_hash=hashlib.sha256(validated_output.encode("utf-8")).hexdigest(),
    )

    return {
        "answer": validated_output,
        "authorized_documents_count": len(authorized_docs),
        "security_context": {
            "user_id": identity.user_id,
            "role": identity.role,
            "max_mip": identity.max_mip.name,
            "index": payload.domain_index,
        },
        "hardened_prompt_preview": hardened_prompt,
    }

@router.get("/security/audit/verify")
async def verify_immutable_audit_chain(identity: UserIdentityContext = Depends(resolve_user_identity)):
    if identity.role != "admin":
        raise HTTPException(status_code=403, detail="Solo administradores pueden auditar la cadena criptográfica.")
    return audit_ledger.verify_integrity()
