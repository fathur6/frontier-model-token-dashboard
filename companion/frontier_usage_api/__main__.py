"""Command line entry point: init, serve, check and rotate-token."""

from __future__ import annotations

import argparse
import json
import logging
import os
import signal
import subprocess
import sys
from typing import Any, Dict, List, Optional

from . import __version__
from .config import (
    DEFAULT_CONFIG_PATH,
    ConfigError,
    base_document,
    load_config,
    validate_config,
    write_private_json,
    _expand,
)
from .projection import cache_summary
from .server import create_server
from .token import generate_token, hash_token

LOGGER = logging.getLogger("frontier_usage_api")


def _read_json(path: str) -> Dict[str, Any]:
    resolved = _expand(path)
    try:
        with open(resolved, "r", encoding="utf-8") as handle:
            document = json.load(handle)
    except (OSError, ValueError):
        raise ConfigError("configuration file is not readable JSON")
    if not isinstance(document, dict):
        raise ConfigError("configuration must be a JSON object")
    return document


def _print_token(token: str) -> None:
    print("")
    print("Widget token (shown once; paste it into Scriptable, do not share it):")
    print(token)
    print("")
    print("Only its SHA-256 digest is stored in the configuration file.")


def command_init(args: argparse.Namespace) -> int:
    path = _expand(args.config)
    if os.path.exists(path) and not args.force:
        raise ConfigError(
            "configuration already exists at %s; use rotate-token or --force" % path
        )
    document = base_document(bind_address=args.bind, port=args.port)
    token = generate_token()
    document["tokenSha256"] = hash_token(token)
    if args.cache:
        document["cachePath"] = args.cache
    validated = validate_config(document)
    write_private_json(document, path)
    print("Created %s (owner-only, mode 600)." % path)
    print("Bind: %s:%d (%s)" % (
        validated.bind_address,
        validated.port,
        "LAN enabled" if validated.allow_lan else "loopback only",
    ))
    _print_token(token)
    print("Next: create a TLS certificate for the LAN address, set bindAddress,")
    print("allowLan, allowedClients and tls in the config, then run `check`.")
    return 0


def command_rotate_token(args: argparse.Namespace) -> int:
    path = _expand(args.config)
    document = _read_json(path)
    token = generate_token()
    document["tokenSha256"] = hash_token(token)
    validate_config(document)
    write_private_json(document, path)
    print("Updated tokenSha256 in %s (mode 600)." % path)
    _print_token(token)
    print("Existing widgets keep their cached readings until the token is updated.")
    return 0


def _certificate_summary(cert_file: str) -> str:
    openssl = "/usr/bin/openssl"
    if not os.path.exists(openssl):
        return "certificate: present (expiry unavailable)"
    try:
        result = subprocess.run(
            [openssl, "x509", "-enddate", "-noout", "-in", cert_file],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return "certificate: present (expiry unavailable)"
    output = (result.stdout or "").strip()
    if result.returncode != 0 or not output.startswith("notAfter="):
        return "certificate: present (expiry unreadable)"
    return "certificate: %s" % output.replace("notAfter=", "expires ", 1)


def command_check(args: argparse.Namespace) -> int:
    config = load_config(args.config)
    print("config: %s (owner-only)" % config.source_path)
    print(
        "bind: %s:%d (%s)"
        % (
            config.bind_address,
            config.port,
            "LAN enabled, allowedClients=%s" % ",".join(config.allowed_clients)
            if config.allow_lan
            else "loopback only",
        )
    )
    print("token: configured (SHA-256 digest only)")
    print("cache: %s" % config.cache_path)
    print("staleness threshold: %d seconds" % config.stale_after_seconds)
    if config.tls:
        print("tls: %s" % _certificate_summary(config.tls.cert_file))
        print("tls key: %s (owner-only)" % config.tls.key_file)
    else:
        print("tls: not configured (loopback HTTP only)")
    print(cache_summary(config.cache_path, config.max_cache_bytes))
    print("companion version: %s" % __version__)
    return 0


def command_serve(args: argparse.Namespace) -> int:
    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
    )
    config = load_config(args.config)
    server = create_server(config)
    scheme = "https" if config.tls else "http"
    LOGGER.info(
        "listening on %s://%s:%d (%s)",
        scheme,
        config.bind_address,
        config.port,
        "LAN enabled" if config.allow_lan else "loopback only",
    )
    LOGGER.info("serving one read-only endpoint: GET /v1/usage")

    def _stop(signum: int, frame: Optional[Any]) -> None:  # noqa: ARG001
        LOGGER.info("shutting down")
        # shutdown() must run outside the serve_forever thread.
        import threading

        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)
    try:
        server.serve_forever(poll_interval=0.5)
    finally:
        server.server_close()
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python3 -m frontier_usage_api",
        description=(
            "Read-only local companion for the Frontier Model Token Dashboard. "
            "It never contacts a provider."
        ),
    )
    parser.add_argument("--version", action="version", version=__version__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    init = subparsers.add_parser("init", help="create a private configuration and token")
    init.add_argument("--config", default=DEFAULT_CONFIG_PATH)
    init.add_argument("--bind", default="127.0.0.1")
    init.add_argument("--port", type=int, default=8787)
    init.add_argument("--cache", default=None, help="override the dashboard cache path")
    init.add_argument("--force", action="store_true", help="overwrite an existing config")
    init.set_defaults(handler=command_init)

    serve = subparsers.add_parser("serve", help="run the API")
    serve.add_argument("--config", default=DEFAULT_CONFIG_PATH)
    serve.add_argument("--verbose", action="store_true")
    serve.set_defaults(handler=command_serve)

    check = subparsers.add_parser("check", help="validate configuration and cache state")
    check.add_argument("--config", default=DEFAULT_CONFIG_PATH)
    check.set_defaults(handler=command_check)

    rotate = subparsers.add_parser("rotate-token", help="replace the widget token")
    rotate.add_argument("--config", default=DEFAULT_CONFIG_PATH)
    rotate.set_defaults(handler=command_rotate_token)
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.handler(args))
    except ConfigError as error:
        print("error: %s" % error, file=sys.stderr)
        return 2
    except OSError as error:
        detail = getattr(error, "strerror", None) or type(error).__name__
        print("error: %s" % detail, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 0


if __name__ == "__main__":
    sys.exit(main())
