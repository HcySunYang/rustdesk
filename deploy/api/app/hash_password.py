"""CLI utility to generate VR_ADMIN_PASSWORD_HASH safely without CLI positional password args."""

from __future__ import annotations

import argparse
import getpass
import sys

from app.security import (
    DEFAULT_PBKDF2_ITERATIONS,
    DEFAULT_SCRYPT_N,
    DEFAULT_SCRYPT_R,
    DEFAULT_SCRYPT_P,
    MIN_PBKDF2_ITERATIONS,
    hash_password_pbkdf2,
    hash_password_scrypt,
)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python3 -m app.hash_password",
        description="Generate a VR_ADMIN_PASSWORD_HASH using getpass or --stdin (never CLI args).",
    )
    parser.add_argument(
        "--stdin",
        action="store_true",
        help="Read password from stdin (one line, trailing newline stripped).",
    )
    parser.add_argument(
        "--algorithm",
        choices=("pbkdf2_sha256", "scrypt"),
        default="pbkdf2_sha256",
        help="KDF algorithm (default: pbkdf2_sha256).",
    )
    parser.add_argument(
        "--iterations",
        type=int,
        default=DEFAULT_PBKDF2_ITERATIONS,
        help=f"PBKDF2 iterations (>= {MIN_PBKDF2_ITERATIONS}, default: {DEFAULT_PBKDF2_ITERATIONS}).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args, unknown = parser.parse_known_args(argv)
    if unknown:
        print(
            "Error: positional or unknown arguments are not accepted. "
            "Never pass passwords on the command line; use interactive prompt or --stdin.",
            file=sys.stderr,
        )
        return 2

    if args.stdin:
        raw = sys.stdin.readline()
        password = raw.rstrip("\r\n")
    else:
        password = getpass.getpass("Password: ")
        confirm = getpass.getpass("Confirm password: ")
        if password != confirm:
            print("Error: passwords do not match.", file=sys.stderr)
            return 1

    if not password:
        print("Error: password must not be empty.", file=sys.stderr)
        return 1

    try:
        if args.algorithm == "pbkdf2_sha256":
            encoded = hash_password_pbkdf2(password, iterations=args.iterations)
        else:
            encoded = hash_password_scrypt(
                password, n=DEFAULT_SCRYPT_N, r=DEFAULT_SCRYPT_R, p=DEFAULT_SCRYPT_P
            )
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    print(encoded)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
