import secrets
import re
from typing import Any

import bcrypt
from argon2 import PasswordHasher as Argon2PasswordHasher
from argon2.exceptions import InvalidHashError, VerificationError

argon2_hasher = Argon2PasswordHasher()


def verify_password(plain_password: str, stored_hash: str) -> bool:
    """Verify supported Argon2/bcrypt hashes; malformed and unsupported hashes fail closed."""
    if not plain_password or not stored_hash:
        return False
    try:
        if stored_hash.startswith("$argon2"):
            return argon2_hasher.verify(stored_hash, plain_password)
        if stored_hash.startswith(("$2a$", "$2b$", "$2y$")):
            return bcrypt.checkpw(plain_password.encode(), stored_hash.encode())
    except (ValueError, TypeError, InvalidHashError, VerificationError):
        return False
    return False


def new_csrf_token() -> str:
    return secrets.token_urlsafe(32)


def safe_internal_path(path: Any) -> str | None:
    if not isinstance(path, str):
        return None
    path = path.strip()
    if path.startswith("//") or not re.fullmatch(r"/?[A-Za-z0-9][A-Za-z0-9_./-]*", path):
        return None
    if any(segment in {".", ".."} for segment in path.split("/")):
        return None
    return path if path.startswith("/") else f"/{path}"
