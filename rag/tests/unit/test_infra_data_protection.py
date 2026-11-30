"""Protección de los datos persistentes de la infraestructura (ADR-005, D1).

Comprobación estática de los .tf: los recursos que guardan datos que no se
reconstruyen solos deben conservar ``prevent_destroy = true``, para que ningún
``destroy`` ni reemplazo accidental llegue a ejecutarse. No se ejecuta
Terraform ni AWS.
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[3]

PROTECTED_RESOURCES = [
    pytest.param(
        "rag/infrastructure/efs.tf",
        "aws_efs_file_system",
        "postgres",
        id="efs-postgres",
    ),
    pytest.param(
        "vector-infraestructura/chromadb.tf",
        "aws_instance",
        "chromadb",
        id="ec2-chromadb",
    ),
    pytest.param(
        "vector-infraestructura/ollama.tf",
        "aws_instance",
        "ollama",
        id="ec2-ollama",
    ),
    pytest.param(
        "ingesta/infrastructure/s3.tf",
        "aws_s3_bucket",
        "data",
        id="s3-datos",
    ),
]


def _strip_comments(text: str) -> str:
    """Quita comentarios ``#`` y ``//`` de línea completa o al final de línea
    (estos .tf no tienen esas secuencias dentro de cadenas)."""
    return "\n".join(re.split(r"\s(?:#|//)|^\s*(?:#|//)", line)[0] for line in text.splitlines())


def _resource_block(text: str, rtype: str, name: str) -> str:
    match = re.search(rf'resource\s+"{rtype}"\s+"{name}"\s*\{{', text)
    assert match, f'No se encontró resource "{rtype}" "{name}"'
    depth = 0
    for idx in range(match.end() - 1, len(text)):
        if text[idx] == "{":
            depth += 1
        elif text[idx] == "}":
            depth -= 1
            if depth == 0:
                return text[match.start() : idx + 1]
    raise AssertionError(f'Bloque sin cerrar en resource "{rtype}" "{name}"')


@pytest.mark.parametrize(("path", "rtype", "name"), PROTECTED_RESOURCES)
def test_persistent_data_resources_keep_prevent_destroy(path: str, rtype: str, name: str) -> None:
    text = _strip_comments((REPO_ROOT / path).read_text(encoding="utf-8"))
    block = _resource_block(text, rtype, name)
    lifecycle = re.search(r"lifecycle\s*\{[^}]*\}", block)
    assert lifecycle, f"{path}: {rtype}.{name} no tiene bloque lifecycle"
    assert re.search(r"prevent_destroy\s*=\s*true\b", lifecycle.group(0)), (
        f"{path}: {rtype}.{name} debe conservar prevent_destroy = true"
    )


def test_comment_does_not_count_as_protection() -> None:
    """Un ``prevent_destroy`` comentado no debe contar como protección."""
    text = _strip_comments(
        'resource "aws_s3_bucket" "data" {\n  lifecycle {\n    # prevent_destroy = true\n  }\n}\n'
    )
    block = _resource_block(text, "aws_s3_bucket", "data")
    assert not re.search(r"prevent_destroy\s*=\s*true", block)


# S4: un cambio de AMI o de user_data reemplazaría las EC2 de vector (y con
# ellas los datos de ChromaDB y los modelos de Ollama); con prevent_destroy el
# plan fallaría. Terraform debe ignorar esos dos atributos.
VECTOR_INSTANCES = [
    pytest.param("vector-infraestructura/chromadb.tf", "chromadb", id="ec2-chromadb"),
    pytest.param("vector-infraestructura/ollama.tf", "ollama", id="ec2-ollama"),
]


def _ignore_changes(block: str) -> set[str] | None:
    lifecycle = re.search(r"lifecycle\s*\{[^}]*\}", block)
    if not lifecycle:
        return None
    match = re.search(r"ignore_changes\s*=\s*\[([^\]]*)\]", lifecycle.group(0))
    if not match:
        return None
    return {item.strip() for item in match.group(1).split(",") if item.strip()}


@pytest.mark.parametrize(("path", "name"), VECTOR_INSTANCES)
def test_vector_instances_ignore_ami_and_user_data(path: str, name: str) -> None:
    text = _strip_comments((REPO_ROOT / path).read_text(encoding="utf-8"))
    block = _resource_block(text, "aws_instance", name)
    ignored = _ignore_changes(block)
    assert ignored is not None, f"{path}: aws_instance.{name} sin lifecycle.ignore_changes"
    assert {"ami", "user_data"} <= ignored, (
        f"{path}: aws_instance.{name} debe ignorar ami y user_data (tiene {sorted(ignored)})"
    )


@pytest.mark.parametrize(
    ("body", "expected"),
    [
        pytest.param("ignore_changes = [user_data, ami]", {"ami", "user_data"}, id="orden-inverso"),
        pytest.param(
            "ignore_changes = [\n  ami,\n  user_data,\n]", {"ami", "user_data"}, id="multilinea"
        ),
        pytest.param("# ignore_changes = [ami, user_data]", None, id="comentado"),
        pytest.param("ignore_changes = [ami]", {"ami"}, id="solo-ami"),
    ],
)
def test_ignore_changes_parser(body: str, expected: set[str] | None) -> None:
    text = _strip_comments(
        f'resource "aws_instance" "x" {{\n  lifecycle {{\n    prevent_destroy = true\n    {body}\n  }}\n}}\n'
    )
    assert _ignore_changes(_resource_block(text, "aws_instance", "x")) == expected


# I2: los discos raíz de las EC2 vectoriales guardan los datos de ChromaDB y los
# modelos de Ollama; deben estar cifrados.
def _root_device_encrypted(block: str) -> bool:
    root = re.search(r"root_block_device\s*\{[^}]*\}", block)
    return bool(root and re.search(r"^\s*encrypted\s*=\s*true\b", root.group(0), re.MULTILINE))


@pytest.mark.parametrize(("path", "name"), VECTOR_INSTANCES)
def test_vector_instances_encrypt_root_volume(path: str, name: str) -> None:
    text = _strip_comments((REPO_ROOT / path).read_text(encoding="utf-8"))
    block = _resource_block(text, "aws_instance", name)
    assert _root_device_encrypted(block), (
        f"{path}: aws_instance.{name} debe tener root_block_device con encrypted = true"
    )


@pytest.mark.parametrize(
    ("body", "expected"),
    [
        pytest.param("encrypted = true", True, id="cifrado"),
        pytest.param("encrypted = false", False, id="desactivado"),
        pytest.param("volume_size = 20", False, id="ausente"),
        pytest.param("# encrypted = true", False, id="comentado"),
        pytest.param("volume_size = 20 # encrypted = true", False, id="comentado-al-final"),
    ],
)
def test_root_encryption_parser(body: str, expected: bool) -> None:
    text = _strip_comments(
        f'resource "aws_instance" "x" {{\n  root_block_device {{\n    {body}\n  }}\n}}\n'
    )
    assert _root_device_encrypted(_resource_block(text, "aws_instance", "x")) is expected


def test_encrypted_outside_root_block_does_not_count() -> None:
    text = _strip_comments(
        'resource "aws_instance" "x" {\n  encrypted = true\n  root_block_device {\n'
        "    volume_size = 20\n  }\n}\n"
    )
    assert not _root_device_encrypted(_resource_block(text, "aws_instance", "x"))


# economica: EC2 única con disco de datos persistente. Comprobación estática de
# economica/*.tf (sin Terraform ni AWS).
ECONOMICA_DIR = REPO_ROOT / "economica"


def _economica_tf() -> str:
    return "\n".join(
        _strip_comments(p.read_text(encoding="utf-8")) for p in sorted(ECONOMICA_DIR.glob("*.tf"))
    )


def test_economica_data_volume_keeps_prevent_destroy() -> None:
    block = _resource_block(_economica_tf(), "aws_ebs_volume", "data")
    lifecycle = re.search(r"lifecycle\s*\{[^}]*\}", block)
    assert lifecycle, "economica: aws_ebs_volume.data no tiene bloque lifecycle"
    assert re.search(r"prevent_destroy\s*=\s*true\b", lifecycle.group(0))


FORBIDDEN_ECONOMICA_RESOURCES = [
    pytest.param(r"aws_eip\w*", id="eip"),
    pytest.param(r"aws_iam_\w+", id="iam"),
    pytest.param(r"aws_s3_bucket\w*", id="s3"),
    pytest.param(r"aws_ssm_parameter", id="ssm-parameter-resource"),
]


@pytest.mark.parametrize("pattern", FORBIDDEN_ECONOMICA_RESOURCES)
def test_economica_creates_no_eip_iam_s3_or_ssm_parameter(pattern: str) -> None:
    text = _economica_tf()
    assert not re.search(rf'^\s*resource\s+"{pattern}"', text, flags=re.M)
    # El data source de SSM (AMI) sí está permitido.
    assert re.search(r'^\s*data\s+"aws_ssm_parameter"\s+"al2023_ami"', text, flags=re.M)


def test_economica_forbidden_resource_detection_is_not_vacuous() -> None:
    sample = 'data "aws_ssm_parameter" "a" {}\nresource "aws_iam_role" "r" {}\n'
    assert re.search(r'^\s*resource\s+"aws_iam_\w+"', sample, flags=re.M)
    assert not re.search(r'^\s*resource\s+"aws_ssm_parameter"', sample, flags=re.M)


def test_economica_instance_has_no_key_name() -> None:
    block = _resource_block(_economica_tf(), "aws_instance", "app")
    assert not re.search(r"^\s*key_name\b", block, flags=re.M)


def test_economica_instance_ignores_ami_and_user_data() -> None:
    block = _resource_block(_economica_tf(), "aws_instance", "app")
    ignored = _ignore_changes(block)
    assert ignored is not None, "economica: aws_instance.app sin lifecycle.ignore_changes"
    assert {"ami", "user_data"} <= ignored


def test_economica_root_and_data_volumes_are_encrypted() -> None:
    text = _economica_tf()
    assert _root_device_encrypted(_resource_block(text, "aws_instance", "app"))
    data = _resource_block(text, "aws_ebs_volume", "data")
    assert re.search(r"^\s*encrypted\s*=\s*true\b", data, flags=re.M)
