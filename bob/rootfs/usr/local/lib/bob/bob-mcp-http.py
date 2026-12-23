#!/usr/bin/env python3
"""Zero-dependency HTTP/SSE bridge for Bob's stdio MCP server (bob-mcp.py).

Exposes:
  GET    /health                  Unauthenticated health check
  POST   /mcp                     MCP Streamable HTTP (stateless or Mcp-Session-Id)
  DELETE /mcp                     Close a Streamable HTTP session
  GET    /sse                     Legacy MCP HTTP+SSE stream
  POST   /messages?session_id=... Legacy MCP HTTP+SSE message endpoint

Security:
  - Always requires authentication (refuses to start if BOB_MCP_API_KEY is empty).
    Accepts `Authorization: Bearer <key>` or `?api_key=<key>` query parameter
    (for clients such as Home Assistant MCP that cannot set custom headers)
    using constant-time comparison on /mcp and /sse (never on /health).
  - Authorizes POST /messages with a valid 192-bit session_id or Bearer token.
  - Rejects requests bearing an Origin header not in BOB_MCP_ALLOWED_ORIGINS
    (403) and POST requests without Content-Type: application/json (415).
  - Strips BOB_MCP_API_KEY, SUPERVISOR_TOKEN, and HASSIO_TOKEN from child
    bob-mcp.py processes.
"""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import json
import os
import queue
import secrets
import signal
import subprocess
import sys
import threading
import time
from urllib.parse import parse_qs, urlsplit

MAX_BODY_BYTES = 16 * 1024 * 1024  # 16 MiB
MAX_SSE_SESSIONS = 32
MAX_HTTP_SESSIONS = 32
SESSION_IDLE_TTL = 3600  # seconds
SSE_KEEPALIVE_INTERVAL = 15  # seconds
REQUEST_TIMEOUT = 1800  # 30 min upper bound (bob-mcp enforces BOB_MCP_TIMEOUT)

LISTEN_HOST = os.environ.get("BOB_MCP_HTTP_HOST", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("BOB_MCP_HTTP_PORT", "18421"))
API_KEY = os.environ.get("BOB_MCP_API_KEY", "")
ALLOWED_ORIGINS = frozenset(
    origin.strip().rstrip("/").lower()
    for origin in os.environ.get("BOB_MCP_ALLOWED_ORIGINS", "").split(",")
    if origin.strip()
)
MCP_SCRIPT = os.environ.get("BOB_MCP_SCRIPT", "/usr/local/lib/bob/bob-mcp.py")
BOB_BIN = os.environ.get("BOB", "/usr/local/bin/bob")

STRIPPED_ENV_VARS = ("BOB_MCP_API_KEY", "SUPERVISOR_TOKEN", "HASSIO_TOKEN", "mcp_api_key", "BOB_MCP_ALLOWED_ORIGINS")


def log(msg):
    sys.stderr.write("[bob-mcp-http] %s\n" % msg)
    sys.stderr.flush()


def child_env():
    env = os.environ.copy()
    for key in STRIPPED_ENV_VARS:
        env.pop(key, None)
    return env


def detect_bob_version():
    try:
        out = subprocess.check_output(
            [BOB_BIN, "version"],
            env=child_env(),
            stderr=subprocess.DEVNULL,
            timeout=10,
        )
        lines = [line.strip() for line in out.decode("utf-8", "replace").splitlines() if line.strip()]
        return lines[0] if lines else "unknown"
    except Exception as exc:
        log("failed to detect bob version: %r" % (exc,))
        return "unknown"


BOB_VERSION = detect_bob_version()


def needs_reply(msg):
    return isinstance(msg, dict) and isinstance(msg.get("method"), str) and "id" in msg


def make_internal_error(rid, message):
    return {
        "jsonrpc": "2.0",
        "id": rid,
        "error": {"code": -32603, "message": message},
    }


class Waiter:
    """Collects optional progress notifications and the final JSON-RPC response."""

    def __init__(self, orig_ids, progress_tokens):
        # orig_ids: dict[internal_id, original_id]
        self.orig_ids = orig_ids
        self.progress_tokens = set(progress_tokens)
        self.events = queue.Queue()
        self.done = False
        self.response = None

    def put_progress(self, notif):
        self.events.put(("progress", notif))

    def finish(self, resp):
        if not self.done:
            self.done = True
            self.response = resp
            self.events.put(("response", resp))


class McpWorker:
    """Manages one bob-mcp.py stdio subprocess."""

    def __init__(self, sse_queue=None, name="worker"):
        self.sse_queue = sse_queue
        self.name = name
        self.lock = threading.Lock()
        self.write_lock = threading.Lock()
        self.closed = False
        self.next_id = 1
        self.pending = {}  # internal_id -> Waiter
        self.progress_map = {}  # progress_token -> Waiter
        self.last_used = time.monotonic()

        self.proc = subprocess.Popen(
            [sys.executable, MCP_SCRIPT],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=sys.stderr,
            env=child_env(),
            bufsize=0,
        )
        self.reader = threading.Thread(target=self._read_loop, daemon=True)
        self.reader.start()

    def alive(self):
        return not self.closed and self.proc.poll() is None

    def touch(self):
        self.last_used = time.monotonic()

    def _fail_all(self, message):
        with self.lock:
            waiters = list({id(w): w for w in self.pending.values()}.values())
            self.pending.clear()
            self.progress_map.clear()
        for w in waiters:
            if len(w.orig_ids) == 1:
                orig_id = next(iter(w.orig_ids.values()))
                w.finish(make_internal_error(orig_id, message))
            else:
                w.finish([make_internal_error(oid, message) for oid in w.orig_ids.values()])
        if self.sse_queue is not None:
            self.sse_queue.put(None)

    def _read_loop(self):
        try:
            for raw in iter(self.proc.stdout.readline, b""):
                line = raw.decode("utf-8", "replace").strip()
                if not line:
                    continue
                if self.sse_queue is not None:
                    self.sse_queue.put(line)
                    continue
                try:
                    msg = json.loads(line)
                except ValueError:
                    log("%s emitted invalid JSON line" % self.name)
                    continue
                self._dispatch_http(msg)
        except Exception as exc:
            if not self.closed:
                log("%s reader error: %r" % (self.name, exc))
        finally:
            rc = self.proc.poll()
            if not self.closed:
                log("%s exited unexpectedly (rc=%s)" % (self.name, rc))
            self._fail_all("bob-mcp worker exited (rc=%s)" % rc)

    def _dispatch_http(self, msg):
        if isinstance(msg, list):
            waiter = None
            with self.lock:
                for item in msg:
                    if isinstance(item, dict) and item.get("id") in self.pending:
                        waiter = self.pending.get(item["id"])
                        break
                if waiter is not None:
                    for iid in list(waiter.orig_ids):
                        self.pending.pop(iid, None)
                    for tok in list(waiter.progress_tokens):
                        if self.progress_map.get(tok) is waiter:
                            self.progress_map.pop(tok, None)
            if waiter is not None:
                restored = []
                for item in msg:
                    if isinstance(item, dict) and item.get("id") in waiter.orig_ids:
                        item = dict(item)
                        item["id"] = waiter.orig_ids[item["id"]]
                    restored.append(item)
                waiter.finish(restored)
            return

        if not isinstance(msg, dict):
            return

        # Notification (e.g. notifications/progress)
        if "id" not in msg:
            if msg.get("method") == "notifications/progress":
                params = msg.get("params") or {}
                tok = params.get("progressToken")
                with self.lock:
                    waiter = self.progress_map.get(tok)
                if waiter is not None:
                    waiter.put_progress(msg)
            return

        iid = msg.get("id")
        with self.lock:
            waiter = self.pending.get(iid)
            if waiter is not None:
                for k in list(waiter.orig_ids):
                    self.pending.pop(k, None)
                for tok in list(waiter.progress_tokens):
                    if self.progress_map.get(tok) is waiter:
                        self.progress_map.pop(tok, None)
        if waiter is not None:
            out = dict(msg)
            out["id"] = waiter.orig_ids[iid]
            waiter.finish(out)

    def send_sse(self, payload):
        self.touch()
        raw = (json.dumps(payload, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")
        with self.write_lock:
            if not self.alive():
                raise RuntimeError("MCP worker is not running")
            self.proc.stdin.write(raw)
            self.proc.stdin.flush()

    def send_http(self, payload):
        """Send a JSON-RPC request/notification/batch.

        Returns None for notification-only payloads, or a Waiter for requests.
        """
        self.touch()
        is_batch = isinstance(payload, list)
        items = payload if is_batch else [payload]

        orig_ids = {}
        progress_tokens = []
        rewritten = []
        with self.lock:
            if not self.alive():
                raise RuntimeError("MCP worker is not running")
            for item in items:
                if needs_reply(item):
                    iid = self.next_id
                    self.next_id += 1
                    orig_ids[iid] = item["id"]
                    new_item = dict(item)
                    new_item["id"] = iid
                    params = new_item.get("params")
                    if isinstance(params, dict):
                        meta = params.get("_meta")
                        if isinstance(meta, dict) and meta.get("progressToken") is not None:
                            tok = meta["progressToken"]
                            if isinstance(tok, (str, int, float)):
                                progress_tokens.append(tok)
                    rewritten.append(new_item)
                else:
                    rewritten.append(item)

            waiter = None
            if orig_ids:
                waiter = Waiter(orig_ids, progress_tokens)
                for iid in orig_ids:
                    self.pending[iid] = waiter
                for tok in progress_tokens:
                    self.progress_map[tok] = waiter

        wire_obj = rewritten if is_batch else rewritten[0]
        raw = (json.dumps(wire_obj, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")
        try:
            with self.write_lock:
                if not self.alive():
                    raise RuntimeError("MCP worker is not running")
                self.proc.stdin.write(raw)
                self.proc.stdin.flush()
        except Exception:
            if waiter is not None:
                with self.lock:
                    for iid in list(orig_ids):
                        self.pending.pop(iid, None)
                    for tok in progress_tokens:
                        if self.progress_map.get(tok) is waiter:
                            self.progress_map.pop(tok, None)
            raise
        return waiter

    def cancel_waiter(self, waiter):
        with self.lock:
            for iid in list(waiter.orig_ids):
                self.pending.pop(iid, None)
            for tok in list(waiter.progress_tokens):
                if self.progress_map.get(tok) is waiter:
                    self.progress_map.pop(tok, None)

    def close(self):
        with self.lock:
            if self.closed:
                return
            self.closed = True
        try:
            if self.proc.stdin:
                self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            try:
                self.proc.terminate()
                self.proc.wait(timeout=2)
            except (OSError, subprocess.TimeoutExpired):
                try:
                    self.proc.kill()
                except OSError:
                    pass
        self._fail_all("MCP session closed")


class SessionManager:
    def __init__(self):
        self.lock = threading.Lock()
        self.sse_sessions = {}  # sid -> (worker, queue)
        self.http_sessions = {}  # sid -> worker
        self.stateless_worker = None
        self.stopping = False

    def get_stateless(self):
        with self.lock:
            if self.stopping:
                raise RuntimeError("server is shutting down")
            if self.stateless_worker is None or not self.stateless_worker.alive():
                if self.stateless_worker is not None:
                    self.stateless_worker.close()
                self.stateless_worker = McpWorker(name="stateless")
            return self.stateless_worker

    def create_http_session(self):
        with self.lock:
            if self.stopping:
                raise RuntimeError("server is shutting down")
            if len(self.http_sessions) >= MAX_HTTP_SESSIONS:
                return None, None
            sid = secrets.token_urlsafe(24)
            worker = McpWorker(name="http-%s" % sid[:8])
            self.http_sessions[sid] = worker
            return sid, worker

    def get_http_session(self, sid):
        with self.lock:
            worker = self.http_sessions.get(sid)
            if worker is not None and not worker.alive():
                self.http_sessions.pop(sid, None)
                worker.close()
                return None
            return worker

    def delete_http_session(self, sid):
        with self.lock:
            worker = self.http_sessions.pop(sid, None)
        if worker is not None:
            worker.close()
            return True
        return False

    def create_sse_session(self):
        with self.lock:
            if self.stopping:
                raise RuntimeError("server is shutting down")
            if len(self.sse_sessions) >= MAX_SSE_SESSIONS:
                return None, None, None
            sid = secrets.token_urlsafe(24)
            q = queue.Queue()
            worker = McpWorker(sse_queue=q, name="sse-%s" % sid[:8])
            self.sse_sessions[sid] = (worker, q)
            return sid, worker, q

    def get_sse_session(self, sid):
        with self.lock:
            entry = self.sse_sessions.get(sid)
            if entry is None:
                return None
            worker, _ = entry
            if not worker.alive():
                self.sse_sessions.pop(sid, None)
                worker.close()
                return None
            return worker

    def delete_sse_session(self, sid):
        with self.lock:
            entry = self.sse_sessions.pop(sid, None)
        if entry is not None:
            entry[0].close()

    def sweep_idle(self):
        now = time.monotonic()
        stale = []
        with self.lock:
            for sid, worker in list(self.http_sessions.items()):
                if not worker.alive() or (now - worker.last_used > SESSION_IDLE_TTL):
                    stale.append(self.http_sessions.pop(sid))
        for worker in stale:
            worker.close()

    def close_all(self):
        with self.lock:
            self.stopping = True
            workers = []
            if self.stateless_worker is not None:
                workers.append(self.stateless_worker)
                self.stateless_worker = None
            workers.extend(self.http_sessions.values())
            self.http_sessions.clear()
            workers.extend(w for w, _ in self.sse_sessions.values())
            self.sse_sessions.clear()
        for worker in workers:
            worker.close()


SESSIONS = SessionManager()


def is_initialize_request(payload):
    if isinstance(payload, dict):
        return payload.get("method") == "initialize"
    if isinstance(payload, list):
        return any(isinstance(m, dict) and m.get("method") == "initialize" for m in payload)
    return False


def prefers_sse(accept_header):
    if not accept_header:
        return False
    lower = accept_header.lower()
    return "text/event-stream" in lower and "application/json" not in lower


class BridgeServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def server_bind(self):
        import socketserver

        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client_address):
        pass


class Handler(BaseHTTPRequestHandler):
    server_version = "bob-mcp-http"
    sys_version = ""
    protocol_version = "HTTP/1.1"
    timeout = REQUEST_TIMEOUT + 60

    def log_message(self, fmt, *args):
        pass

    def _send_json(self, code, obj, extra_headers=()):
        body = json.dumps(obj, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in extra_headers:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _send_empty(self, code, extra_headers=()):
        self.send_response(code)
        self.send_header("Content-Length", "0")
        self.send_header("Cache-Control", "no-store")
        for k, v in extra_headers:
            self.send_header(k, v)
        self.end_headers()

    def _has_valid_bearer(self):
        auth = self.headers.get("Authorization") or ""
        if not auth.startswith("Bearer "):
            return False
        token = auth[7:]
        return hmac.compare_digest(token.encode("utf-8"), API_KEY.encode("utf-8"))

    def _check_origin(self):
        origin = self.headers.get("Origin")
        if origin is None:
            return True
        norm = origin.strip().rstrip("/").lower()
        if norm in ALLOWED_ORIGINS:
            return True
        self._send_json(403, {"error": "Forbidden: Origin not allowed"})
        return False

    def _check_content_type(self):
        ct = self.headers.get("Content-Type") or ""
        ct_base = ct.split(";", 1)[0].strip().lower()
        if ct_base != "application/json":
            self._send_json(
                415,
                {"error": "Unsupported Media Type: Content-Type must be application/json"},
            )
            return False
        return True

    def _check_auth(self, query=None, allow_query=False):
        if not API_KEY:
            self._send_json(503, {"error": "Server authentication is not configured"})
            return False
        auth = self.headers.get("Authorization") or ""
        if auth:
            if not auth.startswith("Bearer "):
                self._send_json(
                    401,
                    {"error": "Unauthorized: Bearer token required"},
                    [("WWW-Authenticate", 'Bearer realm="bob-mcp"')],
                )
                return False
            token = auth[7:]
            if not hmac.compare_digest(token.encode("utf-8"), API_KEY.encode("utf-8")):
                self._send_json(
                    401,
                    {"error": "Unauthorized: invalid Bearer token"},
                    [("WWW-Authenticate", 'Bearer realm="bob-mcp"')],
                )
                return False
            return True
        if allow_query and query is not None:
            q_keys = query.get("api_key") or []
            if q_keys and q_keys[0]:
                if hmac.compare_digest(q_keys[0].encode("utf-8"), API_KEY.encode("utf-8")):
                    return True
                self._send_json(
                    401,
                    {"error": "Unauthorized: invalid api_key"},
                    [("WWW-Authenticate", 'Bearer realm="bob-mcp"')],
                )
                return False
        self._send_json(
            401,
            {"error": "Unauthorized: Bearer token or api_key query parameter required"},
            [("WWW-Authenticate", 'Bearer realm="bob-mcp"')],
        )
        return False

    def _read_json_body(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            chunks = []
            total = 0
            while True:
                line = self.rfile.readline(65536)
                if not line:
                    raise ValueError("unexpected EOF in chunked body")
                size_str = line.split(b";", 1)[0].strip()
                size = int(size_str, 16)
                if size == 0:
                    while True:
                        trailer = self.rfile.readline(65536)
                        if trailer in (b"", b"\r\n", b"\n"):
                            break
                    break
                total += size
                if total > MAX_BODY_BYTES:
                    raise OverflowError("request body too large")
                data = self.rfile.read(size)
                if len(data) != size:
                    raise ValueError("truncated chunk")
                self.rfile.read(2)  # CRLF
                chunks.append(data)
            raw = b"".join(chunks)
        else:
            cl = self.headers.get("Content-Length")
            if cl is None:
                raise ValueError("missing Content-Length")
            length = int(cl)
            if length <= 0:
                raise ValueError("empty request body")
            if length > MAX_BODY_BYTES:
                raise OverflowError("request body too large")
            raw = self.rfile.read(length)
            if len(raw) != length:
                raise ValueError("truncated request body")

        payload = json.loads(raw.decode("utf-8"))
        if isinstance(payload, dict):
            return payload
        if isinstance(payload, list) and len(payload) > 0:
            return payload
        raise ValueError("expected a JSON object or non-empty array")

    def _send_health(self):
        self._send_json(
            200,
            {
                "status": "ok",
                "service": "bob-mcp",
                "bob_version": BOB_VERSION,
                "auth_required": True,
            },
        )

    def do_GET(self):
        u = urlsplit(self.path)
        if u.path == "/health":
            self._send_health()
            return

        if not self._check_origin():
            return

        query = parse_qs(u.query)
        if u.path == "/sse":
            if not self._check_auth(query=query, allow_query=True):
                return
            self._handle_sse()
            return

        if u.path == "/mcp":
            if not self._check_auth(query=query, allow_query=True):
                return
            # No server-initiated unsolicited GET stream on /mcp
            self._send_json(405, {"error": "Method Not Allowed"}, [("Allow", "POST, DELETE")])
            return

        self._send_json(404, {"error": "Not found"})

    def do_HEAD(self):
        u = urlsplit(self.path)
        if u.path == "/health":
            self._send_health()
            return
        self._send_json(405, {"error": "Method Not Allowed"}, [("Allow", "GET, POST, DELETE")])

    def do_DELETE(self):
        u = urlsplit(self.path)
        if u.path != "/mcp":
            self._send_json(404, {"error": "Not found"})
            return
        if not self._check_origin():
            return
        if not self._check_auth(query=parse_qs(u.query), allow_query=True):
            return
        sid = self.headers.get("Mcp-Session-Id")
        if not sid:
            self._send_json(400, {"error": "Missing Mcp-Session-Id header"})
            return
        if SESSIONS.delete_http_session(sid):
            self._send_empty(204)
        else:
            self._send_json(404, {"error": "Unknown session"})

    def do_POST(self):
        u = urlsplit(self.path)
        if u.path == "/mcp":
            if not self._check_origin():
                return
            if not self._check_auth(query=parse_qs(u.query), allow_query=True):
                return
            if not self._check_content_type():
                return
            self._handle_mcp_post()
            return
        if u.path == "/messages":
            if not self._check_origin():
                return
            query = parse_qs(u.query)
            sid = (query.get("session_id") or [""])[0]
            if sid and SESSIONS.get_sse_session(sid) is not None:
                # Authorized by possession of a valid 192-bit SSE session_id
                if not self._check_content_type():
                    return
                self._handle_sse_post(query)
                return
            if self._has_valid_bearer():
                if not self._check_content_type():
                    return
                self._handle_sse_post(query)
                return
            if sid:
                self._send_json(404, {"error": "SSE session not found"})
                return
            self._send_json(
                401,
                {"error": "Unauthorized: Bearer token or valid session_id required"},
                [("WWW-Authenticate", 'Bearer realm="bob-mcp"')],
            )
            return
        self._send_json(404, {"error": "Not found"})

    def _handle_mcp_post(self):
        try:
            payload = self._read_json_body()
        except OverflowError as exc:
            self._send_json(413, {"error": str(exc)})
            return
        except (ValueError, UnicodeDecodeError) as exc:
            self._send_json(400, make_internal_error(None, "Invalid JSON request: %s" % exc))
            return

        sid = self.headers.get("Mcp-Session-Id")
        extra_headers = []
        created_sid = None

        if sid:
            worker = SESSIONS.get_http_session(sid)
            if worker is None:
                self._send_json(404, {"error": "Session not found or expired"})
                return
        elif is_initialize_request(payload):
            created_sid, worker = SESSIONS.create_http_session()
            if worker is None:
                self._send_json(503, {"error": "Too many active MCP sessions"})
                return
            extra_headers.append(("Mcp-Session-Id", created_sid))
        else:
            try:
                worker = SESSIONS.get_stateless()
            except RuntimeError as exc:
                self._send_json(503, {"error": str(exc)})
                return

        try:
            waiter = worker.send_http(payload)
        except Exception as exc:
            if created_sid:
                SESSIONS.delete_http_session(created_sid)
            self._send_json(502, make_internal_error(None, "Failed to reach bob-mcp: %s" % exc))
            return

        if waiter is None:
            self._send_empty(202, extra_headers)
            return

        if prefers_sse(self.headers.get("Accept", "")):
            self._stream_mcp_response(worker, waiter, extra_headers)
            return

        deadline = time.monotonic() + REQUEST_TIMEOUT
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                worker.cancel_waiter(waiter)
                self._send_json(504, make_internal_error(None, "Timed out waiting for bob-mcp"), extra_headers)
                return
            try:
                kind, data = waiter.events.get(timeout=min(remaining, 15))
            except queue.Empty:
                continue
            if kind == "response":
                self._send_json(200, data, extra_headers)
                return

    def _stream_mcp_response(self, worker, waiter, extra_headers):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Connection", "close")
        for k, v in extra_headers:
            self.send_header(k, v)
        self.end_headers()
        self.close_connection = True

        deadline = time.monotonic() + REQUEST_TIMEOUT
        try:
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    worker.cancel_waiter(waiter)
                    return
                try:
                    kind, data = waiter.events.get(timeout=min(remaining, SSE_KEEPALIVE_INTERVAL))
                except queue.Empty:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                    continue
                encoded = json.dumps(data, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
                self.wfile.write(b"event: message\ndata: " + encoded + b"\n\n")
                self.wfile.flush()
                if kind == "response":
                    return
        except OSError:
            worker.cancel_waiter(waiter)

    def _handle_sse(self):
        sid, worker, q = SESSIONS.create_sse_session()
        if sid is None:
            self._send_json(503, {"error": "Too many active SSE sessions"})
            return

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        try:
            endpoint_line = ("event: endpoint\ndata: /messages?session_id=%s\n\n" % sid).encode("utf-8")
            self.wfile.write(endpoint_line)
            self.wfile.flush()

            while True:
                try:
                    line = q.get(timeout=SSE_KEEPALIVE_INTERVAL)
                except queue.Empty:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                    continue
                if line is None:
                    return
                worker.touch()
                self.wfile.write(("event: message\ndata: %s\n\n" % line).encode("utf-8"))
                self.wfile.flush()
        except OSError:
            pass
        finally:
            SESSIONS.delete_sse_session(sid)

    def _handle_sse_post(self, query):
        sid = (query.get("session_id") or [""])[0]
        if not sid:
            self._send_json(400, {"error": "Missing session_id query parameter"})
            return
        worker = SESSIONS.get_sse_session(sid)
        if worker is None:
            self._send_json(404, {"error": "SSE session not found"})
            return
        try:
            payload = self._read_json_body()
        except OverflowError as exc:
            self._send_json(413, {"error": str(exc)})
            return
        except (ValueError, UnicodeDecodeError) as exc:
            self._send_json(400, make_internal_error(None, "Invalid JSON request: %s" % exc))
            return
        try:
            worker.send_sse(payload)
        except Exception as exc:
            self._send_json(502, {"error": "Failed to write to MCP session: %s" % exc})
            return
        self._send_json(202, {"accepted": True})


def main():
    if not API_KEY:
        log("ERROR: BOB_MCP_API_KEY is empty; refusing to start unauthenticated MCP bridge")
        sys.exit(1)

    stop_event = threading.Event()

    def _on_signal(_signum, _frame):
        stop_event.set()

    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, _on_signal)

    server = BridgeServer((LISTEN_HOST, LISTEN_PORT), Handler)

    def sweeper():
        while not stop_event.wait(60):
            SESSIONS.sweep_idle()

    def watcher():
        stop_event.wait()
        server.shutdown()

    threading.Thread(target=sweeper, daemon=True).start()
    threading.Thread(target=watcher, daemon=True).start()

    log(
        "listening on http://%s:%d (bob=%s, version=%s, auth=required, allowed_origins=%d, dir=%s)"
        % (
            LISTEN_HOST,
            LISTEN_PORT,
            BOB_BIN,
            BOB_VERSION,
            len(ALLOWED_ORIGINS),
            os.environ.get("BOB_MCP_DIR", ""),
        )
    )
    try:
        server.serve_forever(poll_interval=0.5)
    finally:
        SESSIONS.close_all()
        server.server_close()
        log("stopped")


if __name__ == "__main__":
    main()
