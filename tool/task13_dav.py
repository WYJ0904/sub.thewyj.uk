"""Loopback-only integration fixture. Needs pinned WsgiDAV 4.4.1 and OpenSSL."""
import io
import json
import os
import secrets
import shutil
import ssl
import subprocess
import sys
import tempfile
import threading
from pathlib import Path
from wsgiref.simple_server import WSGIRequestHandler, make_server

# Allow running cleanly with pinned isolated directory when not on PYTHONPATH.
_EXTRA_PY_PATHS = [
    os.environ.get("TASK13_DAV_PYTHONPATH", ""),
    r"C:\dev\wyj-ref13-dav",
]
for _p in _EXTRA_PY_PATHS:
    if _p and os.path.isdir(_p) and _p not in sys.path:
        sys.path.insert(0, _p)

from wsgidav.wsgidav_app import WsgiDAVApp  # noqa: E402


def _find_openssl() -> str:
    env_bin = os.environ.get("TASK13_OPENSSL", "")
    if env_bin and os.path.isfile(env_bin):
        return env_bin
    found = shutil.which("openssl")
    if found:
        return found
    for candidate in (
        r"C:\Program Files\Git\usr\bin\openssl.exe",
        r"C:\Program Files\Git\mingw64\bin\openssl.exe",
        r"C:\Program Files\OpenSSL-Win64\bin\openssl.exe",
    ):
        if os.path.isfile(candidate):
            return candidate
    raise FileNotFoundError("openssl executable not found; set TASK13_OPENSSL")


class Quiet(WSGIRequestHandler):
    def log_message(self, *args):
        pass


openssl_bin = _find_openssl()
with tempfile.TemporaryDirectory(prefix="wyj-dav-") as temp:
    folder = Path(temp, "dav")
    folder.mkdir()
    password = secrets.token_hex(18)
    key, cert = Path(temp, "key.pem"), Path(temp, "cert.pem")
    subprocess.run(
        [
            openssl_bin,
            "req",
            "-x509",
            "-newkey",
            "ec",
            "-pkeyopt",
            "ec_paramgen_curve:prime256v1",
            "-nodes",
            "-subj",
            "/CN=localhost",
            "-days",
            "1",
            "-addext",
            "subjectAltName=IP:127.0.0.1",
            "-keyout",
            str(key),
            "-out",
            str(cert),
        ],
        check=True,
        stderr=subprocess.DEVNULL,
    )
    app = WsgiDAVApp(
        {
            "provider_mapping": {"/": str(folder)},
            "verbose": 0,
            "simple_dc": {"user_mapping": {"*": {"fixture": {"password": password}}}},
            "http_authenticator": {
                "default_to_digest": False,
                "accept_digest": False,
                "accept_basic": True,
            },
            "logging": {"enable": False},
        }
    )
    fault = ""

    def handle(env, start):
        length = int(env.get("CONTENT_LENGTH") or 0)
        if length > 32 * 1024 * 1024:
            start("413 Payload Too Large", [("Content-Length", "0")])
            return [b""]
        env["wsgi.input"] = io.BytesIO(env["wsgi.input"].read(length))
        if env["REQUEST_METHOD"] == fault:
            start("503 Service Unavailable", [("Content-Length", "0")])
            return [b""]
        return app(env, start)

    server = make_server("127.0.0.1", 0, handle, handler_class=Quiet)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(str(cert), str(key))
    server.socket = ctx.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(
        json.dumps(
            dict(
                port=server.server_port,
                cert=str(cert),
                password=password,
                root=str(folder),
            )
        ),
        flush=True,
    )
    for line in sys.stdin:
        fault = line.strip()
        if fault == "exit":
            break
        print("ok", flush=True)
    server.shutdown()
    server.server_close()
