#!/usr/bin/env python3
"""End-to-end functional and security test suite for the Bob Home Assistant add-on."""

import http.client
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import tempfile
import time
import unittest
from urllib.parse import quote


IMAGE = os.environ.get("IMAGE", "")
if not IMAGE:
    raise SystemExit("ERROR: IMAGE environment variable must be set (run via bob/tests/run_tests.sh)")


DEFAULT_OPTIONS = {
    "enable_live_preview": True,
    "live_script": "scene.pipe",
    "work_dir": "/config/workspace",
    "seed_examples": True,
    "enable_mcp": True,
    "live_internal_port": 18420,
    "mcp_internal_port": 18421,
    "ssl": False,
    "certfile": "fullchain.pem",
    "keyfile": "privkey.pem",
    "env_vars": [],
}


def free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def run_cmd(args, check=True, timeout=60):
    return subprocess.run(
        args,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=check,
        timeout=timeout,
    )


def docker_exec(container, cmd, user=None, check=False, timeout=30):
    args = ["docker", "exec"]
    if user:
        args += ["-u", user]
    args.append(container)
    args.extend(cmd)
    return run_cmd(args, check=check, timeout=timeout)


def cleanup_host_dir(path):
    if not path or not os.path.exists(path):
        return
    # Remove root-owned files created by the container without hanging ha_entrypoint
    subprocess.run(
        [
            "docker",
            "run",
            "--rm",
            "--entrypoint",
            "sh",
            "-v",
            f"{path}:/cleanup",
            IMAGE,
            "-c",
            "rm -rf /cleanup/* /cleanup/.[!.]* /cleanup/..?*",
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=30,
    )
    shutil.rmtree(path, ignore_errors=True)


def http_request(port, method, path, body=None, headers=None, timeout=15):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    try:
        hdrs = dict(headers or {})
        payload = None
        if body is not None:
            if isinstance(body, (dict, list)):
                payload = json.dumps(body).encode("utf-8")
                hdrs.setdefault("Content-Type", "application/json")
            elif isinstance(body, str):
                payload = body.encode("utf-8")
            else:
                payload = body
        conn.request(method, path, body=payload, headers=hdrs)
        resp = conn.getresponse()
        data = resp.read()
        resp_headers = {k.lower(): v for k, v in resp.getheaders()}
        return resp.status, resp_headers, data
    finally:
        conn.close()


def wait_for_http(port, path, expected_status=200, timeout=35):
    deadline = time.monotonic() + timeout
    last_err = None
    while time.monotonic() < deadline:
        try:
            status, headers, data = http_request(port, "GET", path, timeout=3)
            if status == expected_status:
                return status, headers, data
            last_err = f"status={status} body={data[:120]!r}"
        except Exception as exc:
            last_err = repr(exc)
        time.sleep(0.4)
    raise AssertionError(f"Timed out waiting for http://127.0.0.1:{port}{path} -> {expected_status} (last: {last_err})")


def start_addon_container(options=None, publish_ports=True, extra_init_fn=None):
    opts = dict(DEFAULT_OPTIONS)
    if options:
        opts.update(options)

    root_dir = tempfile.mkdtemp(prefix="bob-addon-test-")
    cfg_dir = os.path.join(root_dir, "config")
    data_dir = os.path.join(root_dir, "data")
    share_dir = os.path.join(root_dir, "share")
    media_dir = os.path.join(root_dir, "media")
    for d in (cfg_dir, data_dir, share_dir, media_dir):
        os.makedirs(d, exist_ok=True)

    with open(os.path.join(data_dir, "options.json"), "w", encoding="utf-8") as fh:
        json.dump(opts, fh)

    if extra_init_fn:
        extra_init_fn(cfg_dir, share_dir, media_dir)

    ports = {}
    cmd = ["docker", "run", "-d"]
    if publish_ports:
        ports = {
            "ingress": free_port(),
            "live": free_port(),
            "mcp": free_port(),
        }
        cmd += [
            "-p", f"127.0.0.1:{ports['ingress']}:8099",
            "-p", f"127.0.0.1:{ports['live']}:8420",
            "-p", f"127.0.0.1:{ports['mcp']}:8421",
        ]

    cmd += [
        "-v", f"{cfg_dir}:/config",
        "-v", f"{data_dir}:/data",
        "-v", f"{share_dir}:/share",
        "-v", f"{media_dir}:/media",
        IMAGE,
    ]
    res = run_cmd(cmd, check=True)
    cid = res.stdout.strip()
    return cid, root_dir, cfg_dir, ports


def stop_and_rm_container(cid, root_dir):
    if cid:
        subprocess.run(["docker", "rm", "-f", cid], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
    if root_dir:
        cleanup_host_dir(root_dir)


def get_logs(cid):
    res = run_cmd(["docker", "logs", cid], check=False)
    return (res.stdout or "") + (res.stderr or "")


def parse_json_response(data):
    return json.loads(data.decode("utf-8"))


class DefaultConfigTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cid, cls.root_dir, cls.cfg_dir, cls.ports = start_addon_container()
        wait_for_http(cls.ports["mcp"], "/health", 200, timeout=45)
        wait_for_http(cls.ports["live"], "/state", 200, timeout=45)
        res = docker_exec(cls.cid, ["cat", "/config/mcp_api_key.txt"], check=True)
        cls.api_key = res.stdout.strip()

    @classmethod
    def tearDownClass(cls):
        stop_and_rm_container(cls.cid, cls.root_dir)

    def _bearer(self):
        return {"Authorization": f"Bearer {self.api_key}"}

    def _mcp_post(self, payload, headers=None, timeout=120):
        hdrs = {"Content-Type": "application/json", "Accept": "application/json"}
        hdrs.update(self._bearer())
        if headers:
            hdrs.update(headers)
        return http_request(self.ports["mcp"], "POST", "/mcp", body=payload, headers=hdrs, timeout=timeout)

    def test_01_seeded_files(self):
        for rel in ("workspace/scene.pipe", "skills/bob/SKILL.md"):
            r = docker_exec(self.cid, ["test", "-f", f"/config/{rel}"])
            self.assertEqual(r.returncode, 0, f"missing seeded file /config/{rel}")
        r = docker_exec(self.cid, ["sh", "-c", "ls -A /config/examples | wc -l"], check=True)
        self.assertGreater(int(r.stdout.strip()), 0, "/config/examples should not be empty")

    def test_02_generated_key_file_permissions_and_log(self):
        self.assertGreaterEqual(len(self.api_key), 32)
        stat_res = docker_exec(self.cid, ["stat", "-c", "%a %U:%G", "/config/mcp_api_key.txt"], check=True)
        self.assertEqual(stat_res.stdout.strip(), "600 root:root")
        bob_read = docker_exec(self.cid, ["cat", "/config/mcp_api_key.txt"], user="bob")
        self.assertNotEqual(bob_read.returncode, 0, "bob user must not be able to read /config/mcp_api_key.txt")
        self.assertIn("Generated", get_logs(self.cid))

    def test_03_ingress_rejects_direct_access(self):
        status, _, _ = http_request(self.ports["ingress"], "GET", "/")
        self.assertEqual(status, 403)

    def test_04_live_preview_state_glb_and_render(self):
        status, _, data = http_request(self.ports["live"], "GET", "/state")
        self.assertEqual(status, 200)
        state = parse_json_response(data)
        self.assertIsInstance(state, dict)
        self.assertFalse(state.get("error"), f"bob-live reported error: {state}")

        deadline = time.monotonic() + 30
        glb_data = b""
        while time.monotonic() < deadline:
            st, _, glb_data = http_request(self.ports["live"], "GET", "/model.glb")
            if st == 200 and glb_data.startswith(b"glTF"):
                break
            time.sleep(0.5)
        self.assertTrue(glb_data.startswith(b"glTF"), "expected /model.glb to start with glTF magic")

        st, _, _ = http_request(
            self.ports["live"],
            "POST",
            "/render",
            body="{}",
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(st, 202)

        deadline = time.monotonic() + 60
        png_data = b""
        while time.monotonic() < deadline:
            st, _, png_data = http_request(self.ports["live"], "GET", "/render.png")
            if st == 200 and png_data.startswith(b"\x89PNG\r\n\x1a\n"):
                break
            time.sleep(0.5)
        self.assertTrue(png_data.startswith(b"\x89PNG\r\n\x1a\n"), "expected /render.png to return PNG bytes")

    def test_05_live_preview_cross_site_csrf(self):
        cs = {"Sec-Fetch-Site": "cross-site"}
        for method, path in (
            ("POST", "/render"),
            ("GET", "/state"),
            ("GET", "/model.glb"),
            ("GET", "/events"),
            ("GET", "/render.png"),
        ):
            st, _, _ = http_request(self.ports["live"], method, path, headers=cs)
            self.assertEqual(st, 403, f"expected 403 for cross-site {method} {path}, got {st}")

        st, _, _ = http_request(self.ports["live"], "GET", "/", headers=cs)
        self.assertEqual(st, 200)

    def test_06_health_and_head_handling(self):
        st, _, data = http_request(self.ports["mcp"], "GET", "/health")
        self.assertEqual(st, 200)
        text = data.decode("utf-8")
        self.assertNotIn(self.api_key, text)
        obj = json.loads(text)
        self.assertEqual(obj.get("service"), "bob-mcp")
        self.assertTrue(obj.get("auth_required"))

        st, _, _ = http_request(self.ports["mcp"], "HEAD", "/health")
        self.assertEqual(st, 200)
        st, _, _ = http_request(self.ports["mcp"], "HEAD", "/sse")
        self.assertEqual(st, 405)

    def test_07_mcp_auth_and_request_guards(self):
        init_body = {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "test", "version": "1"}},
        }
        wrong = {"Authorization": "Bearer wrong-token", "Content-Type": "application/json"}

        # Missing/wrong auth on POST /mcp, DELETE /mcp, GET /sse
        for hdrs in ({"Content-Type": "application/json"}, wrong):
            st, _, _ = http_request(self.ports["mcp"], "POST", "/mcp", body=init_body, headers=hdrs)
            self.assertEqual(st, 401)
            st, _, _ = http_request(self.ports["mcp"], "DELETE", "/mcp", headers=hdrs)
            self.assertEqual(st, 401)
            st, _, _ = http_request(self.ports["mcp"], "GET", "/sse", headers=hdrs)
            self.assertEqual(st, 401)

        st, _, _ = http_request(self.ports["mcp"], "GET", "/sse?api_key=wrong")
        self.assertEqual(st, 401)

        # Bogus /messages session
        st, _, _ = http_request(
            self.ports["mcp"],
            "POST",
            "/messages?session_id=nonexistent_sid_123",
            body=init_body,
            headers={"Content-Type": "application/json"},
        )
        self.assertIn(st, (401, 404))

        # Foreign Origin -> 403
        st, _, _ = http_request(
            self.ports["mcp"],
            "POST",
            "/mcp",
            body=init_body,
            headers={**self._bearer(), "Content-Type": "application/json", "Origin": "https://evil.example"},
        )
        self.assertEqual(st, 403)
        st, _, _ = http_request(
            self.ports["mcp"],
            "GET",
            "/sse",
            headers={**self._bearer(), "Origin": "https://evil.example"},
        )
        self.assertEqual(st, 403)

        # Non-JSON POST -> 415
        st, _, _ = http_request(
            self.ports["mcp"],
            "POST",
            "/mcp",
            body="hello",
            headers={**self._bearer(), "Content-Type": "text/plain"},
        )
        self.assertEqual(st, 415)

    def test_08_streamable_http_mcp_flow(self):
        # Initialize stateful session
        st, hdrs, data = self._mcp_post({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {
                "protocolVersion": "2025-03-26",
                "capabilities": {},
                "clientInfo": {"name": "addon-test", "version": "1.0"},
            },
        })
        self.assertEqual(st, 200)
        sid = hdrs.get("mcp-session-id")
        self.assertTrue(sid, f"expected Mcp-Session-Id header, got {hdrs}")
        sh = {"Mcp-Session-Id": sid}

        # initialized notification
        st, _, _ = self._mcp_post({"jsonrpc": "2.0", "method": "notifications/initialized"}, headers=sh)
        self.assertEqual(st, 202)

        # tools/list -> 5 tools
        st, _, data = self._mcp_post({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}}, headers=sh)
        self.assertEqual(st, 200)
        tools = parse_json_response(data)["result"]["tools"]
        self.assertEqual(len(tools), 5, f"expected 5 tools, got {[t.get('name') for t in tools]}")

        # spec tool
        st, _, data = self._mcp_post(
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "spec", "arguments": {"section": "cli"}}},
            headers=sh,
        )
        self.assertEqual(st, 200)
        res = parse_json_response(data)["result"]
        self.assertFalse(res.get("isError"), f"spec error: {res}")

        # eval tool creating test_box.glb
        pipe_code = (
            'body = box(2.0, 2.0, 2.0)\n'
            '  | mat("steel", metallic=1, roughness=0.3)\n'
            'light("area", at=(-3, -4, 5), look=(0, 0, 0), power=900, size=3)\n'
            'camera((4.2, -5.0, 3.4), (0, 0, 0), fov=34)\n'
            'render(size=(160, 120), spp=4)\n'
        )
        st, _, data = self._mcp_post(
            {
                "jsonrpc": "2.0",
                "id": 4,
                "method": "tools/call",
                "params": {"name": "eval", "arguments": {"script": pipe_code, "out": "test_box.glb"}},
            },
            headers=sh,
        )
        self.assertEqual(st, 200)
        res = parse_json_response(data)["result"]
        self.assertFalse(res.get("isError"), f"eval error: {res}")
        chk = docker_exec(self.cid, ["head", "-c", "4", "/config/workspace/test_box.glb"], check=True)
        self.assertEqual(chk.stdout, "glTF")

        # render tool returning image
        st, _, data = self._mcp_post(
            {
                "jsonrpc": "2.0",
                "id": 5,
                "method": "tools/call",
                "params": {"name": "render", "arguments": {"script": pipe_code, "out": "test_render.png"}},
            },
            headers=sh,
            timeout=180,
        )
        self.assertEqual(st, 200)
        res = parse_json_response(data)["result"]
        self.assertFalse(res.get("isError"), f"render error: {res}")
        content = res.get("content", [])
        self.assertTrue(any(item.get("type") == "image" for item in content), f"expected image in render result: {content}")

        # DELETE session -> 204
        st, _, _ = http_request(self.ports["mcp"], "DELETE", "/mcp", headers={**self._bearer(), **sh})
        self.assertEqual(st, 204)

    def test_09_sse_query_key_flow(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.ports["mcp"], timeout=20)
        try:
            conn.request("GET", f"/sse?api_key={quote(self.api_key, safe='')}")
            resp = conn.getresponse()
            self.assertEqual(resp.status, 200)
            self.assertIn("text/event-stream", resp.getheader("Content-Type", ""))

            endpoint = None
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and endpoint is None:
                line = resp.fp.readline().decode("utf-8", "replace").strip()
                if line.startswith("data: /messages?session_id="):
                    endpoint = line[len("data: "):].strip()
            self.assertIsNotNone(endpoint, "did not receive SSE endpoint event")

            # POST /messages WITHOUT Authorization header (authorized by valid 192-bit session_id)
            st, _, _ = http_request(
                self.ports["mcp"],
                "POST",
                endpoint,
                body={
                    "jsonrpc": "2.0",
                    "id": 99,
                    "method": "initialize",
                    "params": {
                        "protocolVersion": "2025-03-26",
                        "capabilities": {},
                        "clientInfo": {"name": "sse-test", "version": "1.0"},
                    },
                },
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(st, 202)

            got_reply = False
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline and not got_reply:
                line = resp.fp.readline().decode("utf-8", "replace").strip()
                if line.startswith("data: "):
                    msg = json.loads(line[len("data: "):])
                    if msg.get("id") == 99 and "result" in msg:
                        got_reply = True
            self.assertTrue(got_reply, "did not receive JSON-RPC initialize reply over SSE")
        finally:
            conn.close()

    def test_10_processes_and_secret_isolation(self):
        # Ensure stateless bob-mcp.py worker is active
        st, _, _ = self._mcp_post({"jsonrpc": "2.0", "id": 10, "method": "tools/list", "params": {}})
        self.assertEqual(st, 200)

        ps_res = docker_exec(self.cid, ["ps", "-eo", "pid,user,args"], check=True)
        lines = ps_res.stdout.splitlines()

        expected = {
            "bob-live.py": False,
            "bob-mcp-http.py": False,
            "bob-mcp.py": False,
            "nginx: worker process": False,
        }
        worker_pids = {"bob-mcp.py": [], "bob-live.py": []}
        for line in lines[1:]:
            parts = line.split(None, 2)
            if len(parts) < 3:
                continue
            pid, user, args = parts
            for marker in expected:
                if marker in args:
                    self.assertEqual(user, "bob", f"process '{args}' running as {user}, expected bob")
                    expected[marker] = True
            if "bob-mcp.py" in args and "bob-mcp-http.py" not in args:
                worker_pids["bob-mcp.py"].append(pid)
            if "bob-live.py" in args:
                worker_pids["bob-live.py"].append(pid)

        for marker, found in expected.items():
            self.assertTrue(found, f"expected process matching '{marker}' to be running as bob")

        # Inspect /proc/<pid>/environ as user bob (root gets Permission denied on non-dumpable/uid procs)
        forbidden_keys = {"BOB_MCP_API_KEY", "SUPERVISOR_TOKEN", "HASSIO_TOKEN", "mcp_api_key"}
        for proc_name, pids in worker_pids.items():
            self.assertTrue(pids, f"no PID found for {proc_name}")
            for pid in pids:
                env_res = docker_exec(
                    self.cid,
                    ["python3", "-c", f"import sys; sys.stdout.write(open('/proc/{pid}/environ','rb').read().decode('utf-8','replace'))"],
                    user="bob",
                    check=True,
                )
                self.assertNotIn(self.api_key, env_res.stdout, f"API key leaked into {proc_name} (pid={pid}) environ")
                for entry in env_res.stdout.split("\0"):
                    if "=" in entry:
                        k = entry.split("=", 1)[0]
                        self.assertNotIn(k, forbidden_keys, f"forbidden env var {k} present in {proc_name} (pid={pid})")

        # /run/bob-env permissions and runtime.env hygiene
        dstat = docker_exec(self.cid, ["stat", "-c", "%a %U:%G", "/run/bob-env"], check=True)
        self.assertEqual(dstat.stdout.strip(), "700 root:root")
        for fname in ("runtime.env", "mcp-secret.env"):
            fstat = docker_exec(self.cid, ["stat", "-c", "%a %U:%G", f"/run/bob-env/{fname}"], check=True)
            self.assertEqual(fstat.stdout.strip(), "600 root:root")
        rt = docker_exec(self.cid, ["cat", "/run/bob-env/runtime.env"], check=True).stdout
        self.assertNotIn("BOB_MCP_API_KEY", rt)
        self.assertNotIn(self.api_key, rt)

    def test_11_image_healthcheck_command(self):
        insp = run_cmd(["docker", "inspect", "-f", "{{json .Config.Healthcheck.Test}}", IMAGE], check=True)
        hc_test = json.loads(insp.stdout.strip())
        self.assertTrue(hc_test and hc_test[0] == "CMD-SHELL", f"unexpected healthcheck format: {hc_test}")
        res = docker_exec(self.cid, ["sh", "-c", hc_test[1]])
        self.assertEqual(res.returncode, 0, f"healthcheck failed: stdout={res.stdout} stderr={res.stderr}")

    def test_zz_restart_and_clean_stop(self):
        run_cmd(["docker", "restart", self.cid], check=True, timeout=45)
        wait_for_http(self.ports["mcp"], "/health", 200, timeout=45)
        wait_for_http(self.ports["live"], "/state", 200, timeout=45)
        key_after = docker_exec(self.cid, ["cat", "/config/mcp_api_key.txt"], check=True).stdout.strip()
        self.assertEqual(key_after, self.api_key, "API key changed after container restart")

        run_cmd(["docker", "stop", "-t", "15", self.cid], check=True, timeout=30)
        rc = run_cmd(["docker", "inspect", "-f", "{{.State.ExitCode}}", self.cid], check=True).stdout.strip()
        self.assertEqual(rc, "0", f"expected clean exit code 0 after docker stop, got {rc}")


class ExplicitKeyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.explicit_key = secrets.token_urlsafe(24)
        cls.cid, cls.root_dir, cls.cfg_dir, cls.ports = start_addon_container(
            options={
                "mcp_api_key": cls.explicit_key,
                "enable_live_preview": False,
            }
        )
        wait_for_http(cls.ports["mcp"], "/health", 200, timeout=45)

    @classmethod
    def tearDownClass(cls):
        stop_and_rm_container(cls.cid, cls.root_dir)

    def test_explicit_key_and_live_disabled(self):
        # No auto-generated key file
        chk = docker_exec(self.cid, ["test", "-e", "/config/mcp_api_key.txt"])
        self.assertNotEqual(chk.returncode, 0, "/config/mcp_api_key.txt should not be generated when mcp_api_key is set")

        # Explicit key works, wrong key gets 401
        st, _, _ = http_request(
            self.ports["mcp"],
            "POST",
            "/mcp",
            body={"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}},
            headers={"Authorization": f"Bearer {self.explicit_key}", "Content-Type": "application/json"},
        )
        self.assertEqual(st, 200)

        st, _, _ = http_request(
            self.ports["mcp"],
            "POST",
            "/mcp",
            body={"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}},
            headers={"Authorization": "Bearer wrong", "Content-Type": "application/json"},
        )
        self.assertEqual(st, 401)

        # Port 8420 returns 503 and no bob-live process runs
        st, _, _ = http_request(self.ports["live"], "GET", "/")
        self.assertEqual(st, 503)
        ps_out = docker_exec(self.cid, ["ps", "-eo", "args"], check=True).stdout
        self.assertNotIn("bob-live.py", ps_out)


class InputValidationTests(unittest.TestCase):
    def _assert_rejected(self, options, expected_msg):
        cid, root_dir, _, ports = start_addon_container(options=options)
        try:
            deadline = time.monotonic() + 10
            logs = ""
            while time.monotonic() < deadline:
                logs = get_logs(cid)
                if expected_msg in logs:
                    break
                time.sleep(0.5)
            self.assertIn(expected_msg, logs, f"expected '{expected_msg}' in logs for {options}; got:\n{logs}")

            rt_chk = docker_exec(cid, ["test", "-e", "/run/bob-env/runtime.env"])
            self.assertNotEqual(rt_chk.returncode, 0, f"runtime.env should not exist when options rejected: {options}")

            etc_owner = docker_exec(cid, ["stat", "-c", "%U:%G", "/etc"], check=True).stdout.strip()
            self.assertEqual(etc_owner, "root:root")

            # MCP /health must not be serving
            try:
                st, _, _ = http_request(ports["mcp"], "GET", "/health", timeout=2)
                self.assertNotEqual(st, 200, f"MCP /health unexpectedly up for invalid options {options}")
            except Exception:
                pass
        finally:
            stop_and_rm_container(cid, root_dir)

    def test_reject_top_level_and_unsafe_paths(self):
        cases = [
            ({"work_dir": "/etc"}, "work_dir must be a subdirectory"),
            ({"work_dir": "/share"}, "work_dir must be a subdirectory"),
            ({"work_dir": "/config"}, "work_dir must be a subdirectory"),
            ({"work_dir": "/config/work space"}, "contains unsupported characters"),
            ({"live_script": "../../../etc/passwd.pipe"}, "must be inside /config, /share, or /media"),
            ({"live_script": "/etc/x.pipe"}, "must be inside /config, /share, or /media"),
            ({"live_internal_port": 18421, "mcp_internal_port": 18421}, "cannot be the same"),
        ]
        for opts, msg in cases:
            with self.subTest(options=opts):
                self._assert_rejected(opts, msg)


class SymlinkHardeningTests(unittest.TestCase):
    def test_symlinks_not_followed_as_root(self):
        def seed_symlinks(cfg_dir, _share, _media):
            run_cmd(
                [
                    "docker",
                    "run",
                    "--rm",
                    "--entrypoint",
                    "sh",
                    "-v",
                    f"{cfg_dir}:/config",
                    IMAGE,
                    "-c",
                    (
                        "mkdir -p /config/examples /config/skills /config/workspace && "
                        "ln -s /etc/root_created_teapot.pipe /config/examples/teapot.pipe && "
                        "ln -s /etc/bob_skills_dir /config/skills/bob && "
                        "ln -s /etc/shadow /config/workspace/link_to_shadow && "
                        "chown -hR 1000:1000 /config/examples /config/skills /config/workspace"
                    ),
                ],
                check=True,
            )

        cid, root_dir, _, ports = start_addon_container(extra_init_fn=seed_symlinks)
        try:
            wait_for_http(ports["mcp"], "/health", 200, timeout=45)
            wait_for_http(ports["live"], "/state", 200, timeout=45)

            for target in ("/etc/root_created_teapot.pipe", "/etc/bob_skills_dir"):
                r = docker_exec(cid, ["test", "-e", target])
                self.assertNotEqual(r.returncode, 0, f"symlink attack created {target}")

            shadow_owner = docker_exec(cid, ["stat", "-c", "%U:%G", "/etc/shadow"], check=True).stdout.strip()
            self.assertEqual(shadow_owner, "root:shadow", "/etc/shadow ownership was modified")

            st, _, data = http_request(ports["live"], "GET", "/state")
            self.assertEqual(st, 200)
            self.assertFalse(parse_json_response(data).get("error"))
        finally:
            stop_and_rm_container(cid, root_dir)


if __name__ == "__main__":
    unittest.main()
