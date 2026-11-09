"""Dedicated widget token generation and constant-time verification."""

from __future__ import annotations

import hashlib
import hmac
import re
import secrets

# 32 random bytes -> 256 bits of entropy, hex encoded.
TOKEN_BYTES = 32
TOKEN_PATTERN = re.compile(r"^[A-Za-z0-9_-]{43,128}$")
SHA256_PATTERN = re.compile(r"^[0-9a-f]{64}$")


def generate_token() -> str:
    """Return a fresh 256-bit token. Only caller output, never persisted."""
    return secrets.token_hex(TOKEN_BYTES)


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def is_well_formed_token(token: str) -> bool:
    return isinstance(token, str) and TOKEN_PATTERN.match(token) is not None


def is_sha256_hex(value: str) -> bool:
    return isinstance(value, str) and SHA256_PATTERN.match(value) is not None


def token_matches(presented: str, expected_sha256: str) -> bool:
    """Compare a presented token with a stored SHA-256 hash.

    Hashing then comparing fixed-length digests keeps the comparison constant
    time and avoids storing the plaintext token on disk.
    """
    if not is_sha256_hex(expected_sha256):
        return False
    if not isinstance(presented, str) or not presented:
        return False
    return hmac.compare_digest(hash_token(presented), expected_sha256)
