import re
from typing import Any, Dict, List, Tuple

class PIISanitizerEngine:
    """
    Motor bidireccional de detección y redacción de Información Personal Identificable (PII)
    a nivel de API. Independiente de servicios externos o proveedores cloud.
    """

    SENSITIVE_KEYS = {
        "password", "hashed_password", "contrasena", "clave", "secret",
        "token", "access_token", "refresh_token", "api_key", "cedula",
        "documento", "dni", "cc", "nit", "pasaporte", "telefono",
        "celular", "movil", "direccion", "tarjeta", "cvv", "cuenta_bancaria"
    }

    PARTIAL_MASK_KEYS = {
        "correo", "email", "mail", "nombre", "nombre_completo",
        "full_name", "apellido", "apellidos", "usuario"
    }

    PATTERNS: List[Tuple[str, re.Pattern, str]] = [
        ("JWT_TOKEN", re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"), "[TOKEN_REDACTADO]"),
        ("EMAIL", re.compile(r"\b[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\b"), None),
        ("CREDIT_CARD", re.compile(r"\b(?:\d[ -]*?){13,16}\b"), "[TARJETA_REDACTADA]"),
        ("PHONE", re.compile(r"(?:\+57[\s-]?)?(?:3\d{2}|60[1-8])[\s-]?\d{3}[\s-]?\d{4}\b"), None),
        ("ID_PREFIXED", re.compile(r"\b(?:C\.?C\.?|NIT|T\.?I\.?|C\.?E\.?|cédula|cedula|documento|identificación)\s*(?:No\.?|N°|#|:)?\s*\d{1,3}(?:[.,]?\d{3}){1,3}(?:-\d)?\b", re.IGNORECASE), "[DOCUMENTO_REDACTADO]"),
        ("ID_RAW", re.compile(r"\b(?!19\d{2}\b|20\d{2}\b)\d{7,10}\b"), "[ID_REDACTADO]"),
        ("CONTEXT_NAME", re.compile(
            r"\b(?:Sr\.?|Sra\.?|Dr\.?|Dra\.?|Ing\.?|Abg\.?|ciudadano|ciudadana|solicitante|propietario|titular|usuario|nombre)\s*:?\s+([A-ZÁÉÍÓÚÑ][a-záéíóúñ]+(?:\s+[A-ZÁÉÍÓÚÑ][a-záéíóúñ]+){1,3})\b"
        ), "[NOMBRE_REDACTADO]"),
        ("ADDRESS", re.compile(
            r"\b(?:Calle|Cl\.?|Carrera|Cra\.?|Kr\.?|Avenida|Av\.?|Transversal|Tv\.?|Diagonal|Dg\.?)\s+\d+[A-Za-z]?\s*(?:#|No\.?|N°)?\s*\d+[A-Za-z]?(?:-\d+)?\b",
            re.IGNORECASE
        ), "[DIRECCION_REDACTADA]"),
    ]

    @staticmethod
    def mask_email(email: str) -> str:
        try:
            local, domain = email.split("@", 1)
            masked_local = f"{local[0]}***" if len(local) <= 2 else f"{local[0]}***{local[-1]}"
            return f"{masked_local}@{domain}"
        except ValueError:
            return "[EMAIL_REDACTADO]"

    @staticmethod
    def mask_phone(phone: str) -> str:
        digits = re.sub(r"\D", "", phone)
        return f"***-***-{digits[-4:]}" if len(digits) >= 4 else "[TELEFONO_REDACTADO]"

    @staticmethod
    def mask_name(name: str) -> str:
        parts = name.strip().split()
        return " ".join(f"{p[0]}***" for p in parts if p)

    def sanitize_text(self, text: str) -> Tuple[str, List[str]]:
        if not text or not isinstance(text, str):
            return text, []

        detected_types: List[str] = []
        sanitized = text

        for pii_type, pattern, static_replacement in self.PATTERNS:
            if pattern.search(sanitized):
                detected_types.append(pii_type)
                if pii_type == "EMAIL":
                    sanitized = pattern.sub(lambda m: self.mask_email(m.group(0)), sanitized)
                elif pii_type == "PHONE":
                    sanitized = pattern.sub(lambda m: self.mask_phone(m.group(0)), sanitized)
                elif pii_type == "CONTEXT_NAME":
                    sanitized = pattern.sub(
                        lambda m: m.group(0).replace(m.group(1), self.mask_name(m.group(1))),
                        sanitized
                    )
                else:
                    sanitized = pattern.sub(static_replacement, sanitized)

        return sanitized, list(set(detected_types))

    def sanitize_payload(self, data: Any) -> Tuple[Any, List[str]]:
        all_detected: List[str] = []

        if isinstance(data, dict):
            clean_dict: Dict[str, Any] = {}
            for key, value in data.items():
                key_lower = str(key).lower()
                if key_lower in self.SENSITIVE_KEYS:
                    clean_dict[key] = "********"
                    all_detected.append(f"KEY:{key_lower}")
                elif key_lower in self.PARTIAL_MASK_KEYS and isinstance(value, str):
                    if "correo" in key_lower or "email" in key_lower:
                        clean_dict[key] = self.mask_email(value)
                    else:
                        clean_dict[key] = self.mask_name(value)
                    all_detected.append(f"KEY:{key_lower}")
                else:
                    clean_val, sub_detected = self.sanitize_payload(value)
                    clean_dict[key] = clean_val
                    all_detected.extend(sub_detected)
            return clean_dict, list(set(all_detected))

        elif isinstance(data, list):
            clean_list = []
            for item in data:
                clean_item, sub_detected = self.sanitize_payload(item)
                clean_list.append(clean_item)
                all_detected.extend(sub_detected)
            return clean_list, list(set(all_detected))

        elif isinstance(data, str):
            return self.sanitize_text(data)

        return data, []

pii_engine = PIISanitizerEngine()
