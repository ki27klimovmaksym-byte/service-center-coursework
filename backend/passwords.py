import hashlib


def password_verifier(password: str, salt: bytes) -> bytes:
    return hashlib.scrypt(password.encode("ascii"), salt=salt, n=2**14, r=8, p=1, dklen=32)
