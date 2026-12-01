import os
from contextvars import ContextVar
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional, Set
import jwt
from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from passlib.context import CryptContext
from rag.security.governance import MIPLevel

JWT_SECRET = os.getenv("ATLAS_JWT_SECRET", "atlas-jwt-super-secret-key-2026-v1!-v1!")
JWT_ALGORITHM = "HS256"

pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")
bearer_scheme = HTTPBearer(auto_error=False)

@dataclass(frozen=True)
class UserIdentityContext:
    user_id: str
    email_masked: str
    role: str
    department: str
    max_mip: MIPLevel
    allowed_indices: Set[str]

current_user_ctx: ContextVar[Optional[UserIdentityContext]] = ContextVar("current_user_ctx", default=None)

ROLE_POLICY_MATRIX: Dict[str, Dict[str, Any]] = {
    "ciudadano": {
        "max_mip": MIPLevel.PUBLIC,
        "allowed_indices": {"index_public_regulations"},
    },
    "investigador": {
        "max_mip": MIPLevel.INTERNAL,
        "allowed_indices": {"index_public_regulations", "index_technical_studies"},
    },
    "gestor_ambiental": {
        "max_mip": MIPLevel.CONFIDENTIAL,
        "allowed_indices": {"index_public_regulations", "index_technical_studies", "index_operational_management"},
    },
    "admin": {
        "max_mip": MIPLevel.RESTRICTED,
        "allowed_indices": {
            "index_public_regulations",
            "index_technical_studies",
            "index_operational_management",
            "index_restricted_governance",
        },
    },
}

def create_access_token(user_id: str, email: str, role: str, department: str = "general") -> str:
    if role not in ROLE_POLICY_MATRIX:
        role = "ciudadano"
    expire = datetime.now(timezone.utc) + timedelta(hours=4)
    payload = {
        "sub": user_id,
        "email": email,
        "role": role,
        "department": department,
        "exp": expire,
    }
    return jwt.encode(payload, JWT_SECRET, algorithm=JWT_ALGORITHM)

def resolve_user_identity(
    request: Request,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(bearer_scheme),
) -> UserIdentityContext:
    if not credentials or not credentials.credentials:
        identity = UserIdentityContext(
            user_id="anonymous",
            email_masked="anon***@public",
            role="ciudadano",
            department="publico",
            max_mip=MIPLevel.PUBLIC,
            allowed_indices=ROLE_POLICY_MATRIX["ciudadano"]["allowed_indices"],
        )
        current_user_ctx.set(identity)
        return identity

    try:
        payload = jwt.decode(credentials.credentials, JWT_SECRET, algorithms=[JWT_ALGORITHM])
        role = payload.get("role", "ciudadano")
        policy = ROLE_POLICY_MATRIX.get(role, ROLE_POLICY_MATRIX["ciudadano"])
        identity = UserIdentityContext(
            user_id=str(payload["sub"]),
            email_masked=str(payload.get("email", "")),
            role=role,
            department=str(payload.get("department", "general")),
            max_mip=policy["max_mip"],
            allowed_indices=policy["allowed_indices"],
        )
        current_user_ctx.set(identity)
        return identity
    except jwt.PyJWTError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token de identidad inválido o expirado.",
        )

def filter_documents_by_rbac_abac(
    identity: UserIdentityContext,
    candidate_docs: List[Dict[str, Any]],
    requested_index: str,
) -> List[Dict[str, Any]]:
    if requested_index not in identity.allowed_indices:
        raise PermissionError(
            f"Acceso denegado (Mínimo Privilegio): el rol '{identity.role}' no tiene permiso sobre el índice '{requested_index}'."
        )

    authorized: List[Dict[str, Any]] = []
    for doc in candidate_docs:
        meta = doc.get("metadata", {})
        doc_mip = int(meta.get("mip_level", MIPLevel.PUBLIC))
        doc_dept = meta.get("department", "general")

        if doc_mip > int(identity.max_mip):
            continue

        if doc_mip >= int(MIPLevel.CONFIDENTIAL) and identity.role != "admin":
            if doc_dept != "general" and doc_dept != identity.department:
                continue

        authorized.append(doc)

    return authorized
