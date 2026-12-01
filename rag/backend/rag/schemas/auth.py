from pydantic import BaseModel, EmailStr, Field

class UserRegisterRequest(BaseModel):
    nombre_completo: str = Field(..., min_length=3, max_length=100)
    correo: EmailStr
    cedula: str = Field(..., pattern=r"^\d{7,10}$")
    telefono: str = Field(..., pattern=r"^\+?\d{10,12}$")
    password: str = Field(..., min_length=8)
    role: str = Field(default="ciudadano", pattern=r"^(ciudadano|investigador|gestor_ambiental|admin)$")
    department: str = Field(default="general", max_length=50)

class UserLoginRequest(BaseModel):
    correo: EmailStr
    password: str

class AuthTokenResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    user_id: str
    nombre_completo: str
    correo: str
    role: str

class SecureDocumentIngestRequest(BaseModel):
    doc_id: str
    content: str
    source_authority: str
    doc_version: str
    sha256_checksum: str
    mip_level: int = Field(default=1, ge=1, le=4)
    domain_index: str = Field(default="index_public_regulations")
    department: str = Field(default="general")

class SecureRAGQueryRequest(BaseModel):
    query: str = Field(..., min_length=2, max_length=2000)
    domain_index: str = Field(default="index_public_regulations")
