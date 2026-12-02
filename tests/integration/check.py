"""Drive the production executable with local provider and MCP peers."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request

TESTS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(TESTS / "acp"), str(TESTS / "cli"), str(TESTS / "platform-terminal")]
from test_stdio import Peer, agent_text
from check import Reader
from pty_driver import TerminalPeer

TIMEOUT = 12
LEGACY = "2025-11-25"
MODERN = "2026-07-28"


def select_model(model):
    return {"model": f"local/{model}", "providers": {"local": {"models": {model: {}}}}}


def mcp_result(request):
    match request["method"]:
        case "initialize":
            return {
                "protocolVersion": LEGACY,
                "serverInfo": {"name": "loopback", "version": "1"},
                "capabilities": {"tools": {}, "resources": {}, "prompts": {}},
            }
        case "server/discover":
            return {
                "supportedVersions": [MODERN],
                "capabilities": {"tools": {}, "resources": {}, "prompts": {}},
                "_meta": {"io.modelcontextprotocol/serverInfo": {"name": "loopback", "version": "1"}},
            }
        case "resources/list":
            return {"resources": [{"uri": "fixture://sample", "name": "sample"}]}
        case "resources/templates/list":
            return {"resourceTemplates": [{"uriTemplate": "fixture://{name}", "name": "sample template"}]}
        case "prompts/list":
            return {"prompts": [{"name": "explain"}]}
        case "resources/read":
            uri = request["params"]["uri"]
            payload = {"blob": "/wA="} if uri == "fixture://binary" else {"text": "resource text"}
            return {"contents": [{"uri": uri, **payload}]}
        case "prompts/get":
            assert request["params"]["name"] == "explain", request
            subject = request["params"]["arguments"]["subject"]
            return {"messages": [{"role": "user", "content": {"type": "text", "text": f"Explain {subject}"}}]}
        case "tools/list":
            return {"tools": [{
                "name": "lookup",
                "description": "Return fixture text",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            }]}
        case "tools/call":
            assert request["params"]["name"] == "lookup", request
            assert request["params"]["arguments"] == {}, request
            return {"content": [{"type": "text", "text": "loopback tool result"}]}
        case _:
            raise AssertionError(request)


def mcp_reply(request, modern=False):
    result = mcp_result(request)
    if modern:
        result["resultType"] = "complete"
    return {"jsonrpc": "2.0", "id": request["id"], "result": result}


def stdio_peer(marker):
    for line in sys.stdin.buffer:
        request = json.loads(line)
        if request["method"] == "initialize":
            marker.write_text("started", encoding="utf-8")
        if "id" in request:
            print(json.dumps(mcp_reply(request)), flush=True)
        else:
            assert request["method"] == "notifications/initialized", request


def chat_reply(request):
    messages = request["messages"]
    prompt = next(message["content"] for message in reversed(messages) if message["role"] == "user")
    content = messages[-1]
    tools = [item["function"]["name"] for item in request.get("tools", [])]
    if content["role"] == "tool":
        result = content["content"]
        if prompt in ("call read", "call exec"):
            key = "content" if prompt == "call read" else "output"
            result = json.loads(result)[key]
        delta = {"role": "assistant", "content": "Observed " + result}
        finish = "stop"
    elif prompt.startswith("call "):
        name = prompt.split()[1]
        assert name in tools, (name, tools)
        arguments = {
            "read": {"path": "sample.txt"},
            "exec": {"argv": ["fixture", "--flag"]},
        }.get(name, {})
        delta = {"role": "assistant", "tool_calls": [{
            "index": 0, "id": "call-fixture", "type": "function",
            "function": {"name": name, "arguments": json.dumps(arguments)},
        }]}
        finish = "tool_calls"
    else:
        delta = {"role": "assistant", "content": f"Reply to {prompt.strip()}"}
        finish = "stop"
    packets = [
        {"id": "chat-fixture", "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
        {"id": "chat-fixture", "choices": [{"index": 0, "delta": {}, "finish_reason": finish}]},
    ]
    return ("".join(f"data: {json.dumps(packet)}\n\n" for packet in packets) + "data: [DONE]\n\n").encode()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def respond(self, status, body=b"", content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.respond(405)

    def do_DELETE(self):
        self.server.deletes.append((self.path, dict(self.headers)))
        self.respond(self.server.delete_status)

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.requests.append((self.path, request))
        if self.path == "/chat/completions":
            self.server.provider_authorizations.append(self.headers.get("Authorization"))
            self.server.provider_accounts.append(self.headers.get("chatgpt-account-id"))
            self.server.provider_headers.append(dict(self.headers))
            self.respond(200, chat_reply(request), "text/event-stream")
        elif self.path in ("/mcp", "/modern", "/session") and "id" in request:
            modern = self.path == "/modern"
            if modern:
                assert self.headers["Mcp-Method"] == request["method"]
                assert self.headers["MCP-Protocol-Version"] == MODERN
            body = json.dumps(mcp_reply(request, modern)).encode()
            if self.path == "/session" and request["method"] == "initialize":
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("MCP-Session-Id", "fixture-session")
                self.end_headers()
                self.wfile.write(body)
            else:
                self.respond(200, body)
        elif self.path in ("/mcp", "/session") and request["method"] == "notifications/initialized":
            self.respond(202)
        else:
            self.respond(404)


class Production(unittest.TestCase):
    binary = None

    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="foo-runtime-")
        self.addCleanup(work.cleanup)
        self.directory = Path(work.name).resolve()
        self.profile = self.directory / "profile.json"
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.requests = []
        self.server.provider_authorizations = []
        self.server.provider_accounts = []
        self.server.provider_headers = []
        self.server.deletes = []
        self.server.delete_status = 200
        worker = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.05})
        worker.start()

        def close():
            self.server.shutdown()
            worker.join()
            self.server.server_close()

        self.addCleanup(close)
        self.origin = f"http://127.0.0.1:{self.server.server_port}"
        self.home = self.directory / "home"
        appdata = self.directory / "app data"
        xdg = self.directory / "xdg config"
        self.user_config = (appdata if os.name == "nt" else xdg) / "foo" / "config.json"
        self.project_config = self.directory / ".foo" / "config.json"
        self.env = {
            **os.environ, "NO_COLOR": "1", "TERM": "xterm-256color",
            "HOME": str(self.home), "XDG_CONFIG_HOME": str(xdg), "APPDATA": str(appdata),
        }
        for name in ("FOO_CONFIG_DIR", "FOO_CONFIG_JSON", "FOO_SMOKE_MISSING"):
            self.env.pop(name, None)
        self.config()

    def config(self, *, provider=None, **options):
        self.profile.write_text(json.dumps({
            "providers": {"local": {
                "family": "openai_chat",
                "base_url": self.origin,
                "models": {"fixture": {}},
                **(provider or {}),
            }},
            "model": "local/fixture",
            "cwd": str(self.directory),
            **options,
        }), encoding="utf-8")

    def argv(self, *command):
        return [self.binary, *command, "--config", self.profile]

    def execute(self, *command, data=None):
        return self.invoke(*self.argv(*command)[1:], data=data)

    def invoke(self, *command, data=None, cwd=None, env=None):
        return subprocess.run(
            [self.binary, *command], input=data, env=self.env if env is None else env, cwd=cwd or self.directory,
            capture_output=True, timeout=TIMEOUT,
        )

    def write_config(self, path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value), encoding="utf-8")

    def effective(self, *options, **launch):
        result = self.invoke("config", "show", *options, **launch)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, b"")
        return json.loads(result.stdout)["runtime"]

    def success(self, command, text, data=None):
        result = self.execute(*command, data=data)
        self.assertEqual(result.returncode, 0, (result.stderr, result.stdout, self.server.requests))
        self.assertEqual(result.stdout.decode().replace("\r\n", "\n"), text)
        self.assertEqual(result.stderr, b"")

    def provider_requests(self):
        return [request for path, request in self.server.requests if path == "/chat/completions"]

    def test_help_and_version(self):
        self.user_config.parent.mkdir(parents=True)
        self.user_config.write_text("{", encoding="utf-8")
        for command, expected in (
            (("--help",), b"foo tui"), (("--version",), b"foo 0.0.0-rc"),
            (("config", "show", "--help"), b"--approve"), (("tui", "--help"), b"--config"),
        ):
            result = self.invoke(*command)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(expected, result.stdout)
            self.assertEqual(result.stderr, b"")

    def test_discovers_user_config_from_platform_default_and_override(self):
        self.config(cwd="work", provider={"models": {"fixture": {}, "home": {}, "override": {}}})
        settings = json.loads(self.profile.read_text(encoding="utf-8"))
        self.write_config(self.user_config, settings)
        result = self.effective()
        self.assertEqual(Path(result["cwd"]), self.user_config.parent / "work")
        self.assertEqual(result["model"]["id"], "fixture")

        if os.name != "nt":
            self.write_config(self.home / ".config" / "foo" / "config.json", {
                **settings, "model": "local/home",
            })
            result = self.effective(env={**self.env, "XDG_CONFIG_HOME": "relative"})
            self.assertEqual(result["model"]["id"], "home")
        # A drive-rooted Windows path still depends on the current drive.
        relative = "\\relative" if os.name == "nt" else "relative"
        result = self.effective(env={**self.env, "FOO_CONFIG_DIR": relative})
        self.assertEqual(result["model"]["id"], "fixture")

        override = self.directory / "explicit config directory"
        self.write_config(override / "config.json", {**settings, "model": "local/override"})
        result = self.effective(env={**self.env, "FOO_CONFIG_DIR": str(override)})
        self.assertEqual((result["model"]["id"], Path(result["cwd"])), ("override", override / "work"))

    def test_project_config_requires_approval_and_layers_in_order(self):
        settings = json.loads(self.profile.read_text(encoding="utf-8"))
        settings["providers"]["local"]["credential"] = {"environment": "FOO_TEST_USER_KEY"}
        settings["providers"]["local"]["headers"] = [{"name": "X-Fixture", "value": "fixture-user-header"}]
        self.write_config(self.user_config, settings)
        self.write_config(self.project_config, {
            "model": "local/project",
            "providers": {"local": {"base_url": "https://project.invalid", "models": {"project": {}}}},
            "cwd": "project-work", "permissions": "allow",
        })
        (self.directory / "foo.json").write_text("{", encoding="utf-8")
        unapproved = self.effective()
        self.assertEqual(unapproved["model"]["id"], "fixture")
        self.assertEqual(unapproved["permissions"], "deny")
        self.assertEqual(unapproved["model"]["credential"], {"environment": "FOO_TEST_USER_KEY"})

        missing = self.invoke("config", "check", "--approve")
        self.assertEqual(missing.returncode, 2, missing.stderr)
        self.assertIn(b"config missing_value from file at providers.local.credential", missing.stderr)
        project = json.loads(self.project_config.read_text(encoding="utf-8"))
        project["providers"]["local"]["credential"] = None
        self.write_config(self.project_config, project)
        approved = self.effective("--approve")
        self.assertEqual(approved["permissions"], "allow")
        self.assertEqual(approved["model"]["id"], "project")
        self.assertEqual(approved["model"]["family"], "openai_chat")
        self.assertEqual(approved["model"]["credential"], {"none": {}})
        self.assertEqual(approved["model"]["headers"], [])
        self.assertEqual(Path(approved["cwd"]), self.project_config.parent / "project-work")
        locations = {item["key"]: item.get("location") for item in approved["provenance"]}
        self.assertEqual(Path(locations["model.id"]), self.project_config)
        self.assertEqual(Path(locations["model.family"]), self.user_config)

        first = self.directory / "first.json"
        second = self.directory / "second.json"
        self.write_config(first, select_model("first"))
        self.write_config(second, select_model("second"))
        files = ("--approve", "--config", first, "--config", second)
        self.assertEqual(self.effective(*files)["model"]["id"], "second")
        env = {**self.env, "FOO_CONFIG_JSON": json.dumps(select_model("environment"))}
        self.assertEqual(self.effective(*files, env=env)["model"]["id"], "environment")
        self.assertEqual(self.effective(*files, "--model", "local/flag", env=env)["model"]["id"], "flag")

        child = self.directory / "child"
        child.mkdir()
        self.assertEqual(self.effective("--approve", "--cwd", self.directory, cwd=child)["model"]["id"], "fixture")
        self.assertEqual(self.effective()["model"]["id"], "fixture")

    def test_discovery_only_skips_missing_files(self):
        self.assertEqual(self.effective("--approve", "--config", self.profile)["model"]["id"], "fixture")
        missing = self.invoke("config", "show", "--config", self.directory / "missing.json")
        self.assertEqual(missing.returncode, 2, missing.stderr)
        self.assertIn(b"file_io", missing.stderr)

        self.user_config.parent.mkdir(parents=True)
        self.user_config.write_text("{", encoding="utf-8")
        malformed = self.execute("config", "show")
        self.assertEqual(malformed.returncode, 2, malformed.stderr)
        self.assertIn(b"invalid_json", malformed.stderr)
        self.user_config.write_bytes(b" " * (1024 * 1024 + 1))
        oversized = self.execute("config", "show")
        self.assertEqual(oversized.returncode, 3, oversized.stderr)
        self.assertIn(b"limit_exceeded", oversized.stderr)
        self.user_config.unlink()
        self.user_config.mkdir()
        directory = self.execute("config", "show")
        self.assertEqual(directory.returncode, 2, directory.stderr)
        self.assertIn(b"invalid_value", directory.stderr)

    def test_one_shot_config_and_disabled_tools(self):
        marker = self.directory / "stdio-started"
        server, _ = self.stdio_config(marker)
        self.config(
            mcp_servers=[server],
            custom_tools=[{
                "name": "disabled_exec", "description": "Fixture", "schema": {},
                "argv": ["missing-program"],
                "environment": [{"name": "INPUT", "value": {"environment": "FOO_SMOKE_MISSING"}}],
            }],
        )
        result = self.execute("config", "show")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["runtime"]["model"]["id"], "fixture")
        self.assertEqual(self.server.requests, [])
        self.success(("run", "--stdin"), "Reply to hello\n", b"hello\n")
        self.assertEqual([call.get("tools", []) for call in self.provider_requests()], [[]])
        self.assertFalse(marker.exists())

    def test_provider_credentials_at_request_boundary(self):
        self.config(provider={"credential": {"literal": "fixture-virtual-key"}})
        self.success(("run", "--prompt", "say ok"), "Reply to say ok\n")
        self.assertEqual(self.server.provider_authorizations, ["Bearer fixture-virtual-key"])

        self.config(provider={"credential": {"auth": "pending-login"}})
        self.assertEqual(self.execute("config", "check").returncode, 0)
        result = self.execute("run", "--prompt", "say ok")
        self.assertEqual((result.returncode, result.stdout), (4, b""))
        self.assertIn(b"Run foo auth login pending-login", result.stderr)
        self.assertEqual(len(self.provider_requests()), 1)

    def test_auth_login_uses_a_private_terminal_and_store(self):
        account = "local"
        secret = "foo-fixture-terminal-key"
        self.user_config.parent.mkdir(parents=True)
        self.user_config.write_text("{", encoding="utf-8")
        launch = [self.binary, "auth", "login", account, "--api-key"]

        piped = self.invoke(*launch[1:], data=(secret + "\n").encode())
        self.assertEqual(piped.returncode, 2, piped.stderr)
        self.assertIn(b"requires an interactive terminal", piped.stderr)
        rejected = self.invoke("auth", "login", account)
        self.assertEqual(rejected.returncode, 2, rejected.stderr)
        self.assertIn(b"unknown provider local. Run foo auth login to list providers, or add --api-key", rejected.stderr)

        peer = TerminalPeer(launch, environment=self.env, cwd=self.directory)
        try:
            peer.expect("local API key:")
            peer.send(secret + "\r")
            self.assertEqual(peer.wait(), 0)
            if os.name != "nt":
                self.assertTrue(peer.device.mode_restored())
        finally:
            peer.close()
        self.assertNotIn(secret.encode(), peer.capture())

        stored = self.user_config.with_name("auth.json")
        if os.name != "nt":
            self.assertEqual(stored.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(stored.read_text(encoding="utf-8")), {account: {"type": "api_key", "key": secret}})

        listed = self.invoke("auth", "list")
        self.assertEqual(listed.returncode, 0, listed.stderr)
        self.assertEqual(listed.stdout.decode().splitlines(), ["local  api_key  no expiry"])
        self.user_config.unlink()
        self.config(provider={"credential": {"auth": account}})
        effective = self.invoke("config", "show", "--config", self.profile)
        self.assertEqual(effective.returncode, 0, effective.stderr)
        self.assertNotIn(secret.encode(), effective.stdout)
        self.assertEqual(json.loads(effective.stdout)["runtime"]["model"]["credential"], {"auth": account})
        self.success(("run", "--prompt", "say ok"), "Reply to say ok\n")
        self.assertEqual(self.server.provider_authorizations, [f"Bearer {secret}"])
        self.assertEqual(self.invoke("auth", "logout", account).returncode, 0)
        self.assertEqual(self.invoke("auth", "list").stdout, b"")
        denied = self.execute("run", "--prompt", "say ok")
        self.assertEqual(denied.returncode, 4, denied.stderr)
        self.assertIn(b"Run foo auth login local", denied.stderr)
        self.assertEqual(len(self.provider_requests()), 1)

    def test_oauth_login_sends_the_registered_account_header(self):
        self.user_config.parent.mkdir(parents=True)
        peer = TerminalPeer([self.binary, "auth", "login", "openai-codex", "--api-key"], environment=self.env, cwd=self.directory)
        try:
            peer.expect("openai-codex API key:")
            peer.send("placeholder\r")
            self.assertEqual(peer.wait(), 0)
        finally:
            peer.close()
        stored = self.user_config.with_name("auth.json")
        # Rewriting foo's own store keeps the owner and permissions it created.
        stored.write_text(json.dumps({"openai-codex": {
            "type": "oauth", "access": "fixture-access", "refresh": "fixture-refresh",
            "expires_ms": 4102444800000, "account": "fixture-account",
        }}), encoding="utf-8")
        self.config(provider={"credential": {"auth": "openai-codex"}})
        self.success(("run", "--prompt", "say ok"), "Reply to say ok\n")
        self.assertEqual(self.server.provider_authorizations, ["Bearer fixture-access"])
        self.assertEqual(self.server.provider_accounts, ["fixture-account"])
        listed = self.invoke("auth", "list")
        self.assertEqual(listed.stdout.decode().splitlines()[0].split("  ")[:2], ["openai-codex", "oauth"])

    def test_codex_login_rejects_a_tampered_callback_state(self):
        probe = socket.socket()
        if os.name != "nt":
            probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            probe.bind(("127.0.0.1", 1455))
        except OSError:
            self.skipTest("port 1455 is in use")
        finally:
            probe.close()
        self.user_config.parent.mkdir(parents=True)
        child = subprocess.Popen(
            [self.binary, "auth", "login", "openai-codex"], env=self.env, cwd=self.directory,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        try:
            line = b""
            while b"https://" not in line:
                line = child.stderr.readline()
                self.assertTrue(line, "login exited before printing the URL")
            url = urllib.parse.urlsplit(line.decode().strip())
            query = urllib.parse.parse_qs(url.query)
            self.assertEqual(url.netloc + url.path, "auth.openai.com/oauth/authorize")
            self.assertEqual(query["redirect_uri"], ["http://localhost:1455/auth/callback"])
            self.assertEqual(query["originator"], ["foo"])
            self.assertEqual(query["code_challenge_method"], ["S256"])
            with self.assertRaises(urllib.error.HTTPError) as rejected:
                urllib.request.urlopen(f"http://127.0.0.1:1455/auth/callback?code=fixture&state=tampered{query['state'][0]}", timeout=TIMEOUT)
            self.assertEqual(rejected.exception.code, 400)
            rejected.exception.close()
            _, stderr = child.communicate(timeout=TIMEOUT)
        finally:
            child.kill()
            child.wait()
            child.stdout.close()
            child.stderr.close()
        self.assertEqual(child.returncode, 4, stderr)
        self.assertIn(b"login for openai-codex was not completed", stderr)
        self.assertFalse(self.user_config.with_name("auth.json").exists())

    def test_journal_and_builtin_read(self):
        (self.directory / "sample.txt").write_text("local text", encoding="utf-8")
        journal = self.directory / "journal"
        journal.mkdir(mode=0o700)
        self.config(enabled_tools=["read"], permissions="allow", session={"directory": str(journal)})
        self.success(("run", "--prompt", "call read"), "Observed local text\n")
        self.success(("run", "--resume", "--prompt", "again"), "Reply to again\n")
        messages = self.provider_requests()[-1]["messages"]
        self.assertEqual([entry["role"] for entry in messages], ["user", "assistant", "tool", "assistant", "user"])
        self.assertEqual(messages[2]["tool_call_id"], "call-fixture")
        self.assertTrue((journal / "journal.jsonl").is_file())

    def stdio_config(self, marker):
        argv = [sys.executable, str(Path(__file__).resolve()), "--stdio-peer", str(marker)]
        return {
            "id": "pipe", "revision": LEGACY, "transport": {"stdio": {"argv": argv}},
        }, {
            "name": "pipe", "type": "stdio", "command": argv[0], "args": argv[1:], "env": [],
        }

    def test_stdio_mcp_is_discovered_and_called(self):
        marker = self.directory / "stdio-started"
        server, _ = self.stdio_config(marker)
        dormant = self.directory / "dormant-started"
        unused, _ = self.stdio_config(dormant)
        self.config(mcp_servers=[server, {**unused, "id": "unused"}],
                    enabled_tools=["mcp_pipe_lookup"], permissions="allow")
        result = self.execute("run", "--prompt", "call mcp_pipe_lookup")
        self.assertEqual(result.returncode, 0, (result.stderr, result.stdout, self.server.requests))
        self.assertIn(b"loopback tool result", result.stdout)
        self.assertEqual(result.stderr, b"")
        self.assertEqual(marker.read_text(encoding="utf-8"), "started")
        self.assertFalse(dormant.exists())

    def test_mcp_context_is_retrieved_only_on_explicit_selection(self):
        server = {"id": "web", "revision": LEGACY, "transport": {"http": {"url": self.origin + "/mcp"}}}
        self.config(mcp_servers=[server])

        def context(*command):
            result = self.execute("mcp", *command)
            self.assertEqual(result.returncode, 0, (result.stderr, self.server.requests))
            self.assertEqual(result.stderr, b"")
            return json.loads(result.stdout)

        for kind, identity in (("resource", "fixture://sample"), ("resource_template", "fixture://{name}"),
                               ("prompt", "explain")):
            page = context("list", kind, "web")
            self.assertEqual(page["items"][0]["reference"], {"server": "web", "kind": kind, "id": identity})

        resource = context("get", "resource_template", "web", "fixture://{name}",
                           "--arguments", '{"name":"sample"}')
        self.assertEqual(resource["reference"], {"server": "web", "kind": "resource", "id": "fixture://sample"})
        self.assertEqual((resource["mime"], resource["encoding"], resource["bytes"]),
                         ("text/plain", "utf8", "resource text"))
        binary = context("get", "resource", "web", "fixture://binary")
        self.assertEqual((binary["mime"], binary["encoding"], binary["bytes"]),
                         ("application/octet-stream", "base64", "/wA="))
        prompt = context("get", "prompt", "web", "explain", "--arguments", '{"subject":"the fixture"}')
        self.assertEqual(prompt["reference"], {"server": "web", "kind": "prompt", "id": "explain"})
        self.assertEqual(json.loads(prompt["bytes"])["messages"][0]["content"]["text"], "Explain the fixture")
        self.assertEqual(self.provider_requests(), [])

    def test_modern_http_mcp(self):
        server = {"id": "web", "revision": MODERN, "transport": {"http": {"url": self.origin + "/modern"}}}
        self.config(mcp_servers=[server], enabled_tools=["mcp_web_lookup"], permissions="allow")
        result = self.execute("run", "--prompt", "call mcp_web_lookup")
        self.assertEqual(result.returncode, 0, (result.stderr, result.stdout, self.server.requests))
        self.assertIn(b"loopback tool result", result.stdout)
        self.assertEqual(result.stderr, b"")

    def test_configured_executable_reads_arguments_and_environment(self):
        script = self.directory / "tool.py"
        script.write_text(
            "import json, os, sys\n"
            "assert json.load(sys.stdin) == {}\n"
            "print(json.dumps({'content': os.environ['FOO_TOOL_VALUE']}))\n",
            encoding="utf-8",
        )
        self.config(enabled_tools=["fixture_exec"], permissions="allow", custom_tools=[{
            "name": "fixture_exec", "description": "Result from explicit environment",
            "schema": {"type": "object"},
            "argv": [sys.executable, str(script)],
            "environment": [{"name": "FOO_TOOL_VALUE", "value": "custom result"}],
        }])
        self.success(("run", "--prompt", "call fixture_exec"), "Observed custom result\n")

    def test_rpc_can_run_multiple_correlated_prompts(self):
        with subprocess.Popen(
            self.argv("rpc"), cwd=self.directory, env=self.env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        ) as child:
            reader = Reader(child.stdout)
            try:
                for index in range(1, 3):
                    request = {"version": 1, "id": str(index), "command": "prompt", "prompt": str(index)}
                    child.stdin.write((json.dumps(request) + "\n").encode())
                    child.stdin.flush()
                    result = reader.until(lambda row: row["type"] == "result")
                    self.assertEqual((result["id"], result["run"], result["outcome"]["reason"]),
                                     (str(index), index, "completed"))
                child.stdin.close()
                reader.collect()
                self.assertEqual(child.wait(timeout=TIMEOUT), 0)
                self.assertEqual(child.stderr.read(), b"")
                self.assertEqual([row["id"] for row in reader.rows if row["type"] == "result"], ["1", "2"])
            finally:
                if child.poll() is None:
                    child.kill()

    def acp(self, capabilities=None, arguments=None):
        peer = Peer(self.binary, self, None, arguments or self.argv("acp")[1:], None,
                    cwd=self.directory, env=self.env)
        self.addCleanup(peer.cleanup)
        result = peer.result(peer.request("initialize", {
            "protocolVersion": 1, "clientCapabilities": capabilities or {},
        }))
        self.assertEqual(result["protocolVersion"], 1)
        self.assertTrue(result["agentCapabilities"]["mcpCapabilities"]["http"])
        self.assertFalse(result["agentCapabilities"]["mcpCapabilities"].get("sse", False))
        return peer

    def test_acp_discovers_config_from_its_launch_directory(self):
        self.write_config(self.user_config, json.loads(self.profile.read_text(encoding="utf-8")))
        self.write_config(self.project_config, select_model("launch"))
        editor = self.directory / "editor"
        self.write_config(editor / ".foo" / "config.json", select_model("editor"))
        peer = self.acp(arguments=("acp", "--approve"))
        session = peer.session(editor)
        self.assertEqual(agent_text(peer.wait_for_turn(peer.prompt(session, "approved"), session)), "Reply to approved")
        self.assertEqual(self.provider_requests()[-1]["model"], "launch")
        peer.close_input()
        self.assertEqual(peer.join(), b"")

    def test_acp_http_mcp_and_editor_server_policy(self):
        url = self.origin + "/mcp"
        self.config(mcp_servers=[{"id": "web", "revision": LEGACY, "transport": {"http": {"url": url}}}],
                    enabled_tools=["mcp_web_lookup"], permissions="allow")
        peer = self.acp()
        descriptor = {"type": "http", "name": "web", "url": url, "headers": []}
        peer.result(peer.request("session/new", {
            "cwd": str(self.directory), "mcpServers": [{**descriptor, "url": url + "/unknown"}],
        }), error=True)
        self.assertEqual(self.server.requests, [])
        session = peer.session(self.directory, [descriptor])
        updates = peer.wait_for_turn(peer.prompt(session, "call mcp_web_lookup"), session)
        self.assertIn("loopback tool result", agent_text(updates))
        self.assertEqual([req["method"] for path, req in self.server.requests if path == "/mcp"],
                         ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        peer.close_input()
        self.assertEqual(peer.join(), b"")

    def test_acp_permission_and_editor_read(self):
        (self.directory / "sample.txt").write_text("disk content", encoding="utf-8")
        self.config(enabled_tools=["read"], files_backend="client", permissions="ask")
        peer = self.acp({"fs": {"readTextFile": True}})
        session = peer.session(self.directory)
        request = peer.prompt(session, "call read")
        approval = peer.expect_request("session/request_permission", session)
        option = next(item["optionId"] for item in approval["params"]["options"] if item["kind"] == "allow_once")
        peer.reply(approval, {"outcome": {"outcome": "selected", "optionId": option}})
        reading = peer.expect_request("fs/read_text_file", session)
        self.assertEqual(Path(reading["params"]["path"]), self.directory / "sample.txt")
        peer.reply(reading, {"content": "unsaved editor text"})
        self.assertEqual(agent_text(peer.wait_for_turn(request, session)), "Observed unsaved editor text")
        peer.close_input()
        self.assertEqual(peer.join(), b"")

    def test_acp_terminal_receives_explicit_process_environment(self):
        environment = [{"name": "FIXTURE_ONLY", "value": "fixture-value"}]
        self.config(enabled_tools=["exec"], process_backend="client", permissions="allow",
                    process={"environment": environment})
        peer = self.acp({"terminal": True})
        session = peer.session(self.directory)
        turn = peer.prompt(session, "call exec")
        create = peer.expect_request("terminal/create", session)
        self.assertEqual(create["params"]["command"], "fixture")
        self.assertEqual(create["params"]["args"], ["--flag"])
        self.assertEqual(create["params"]["env"], environment)
        terminal = "editor-terminal"
        peer.reply(create, {"terminalId": terminal})
        for method, response in [
            ("terminal/wait_for_exit", {"exitCode": 0}),
            ("terminal/output", {"output": "editor output", "truncated": False}),
            ("terminal/release", {}),
        ]:
            request = peer.expect_request(method, session)
            self.assertEqual(request["params"]["terminalId"], terminal)
            peer.reply(request, response)
        self.assertEqual(agent_text(peer.wait_for_turn(turn, session)), "Observed editor output")
        peer.close_input()
        self.assertEqual(peer.join(), b"")

    def test_explicit_tui_plain_fallback(self):
        self.success(("tui",), "Reply to redirected\n", b"redirected\n")

    def test_bare_invocation_opens_tui(self):
        self.write_config(self.user_config, json.loads(self.profile.read_text(encoding="utf-8")))
        self.write_config(self.project_config, select_model("project"))
        env = {**self.env, "FOO_CONFIG_DIR": "", "FOO_CONFIG_JSON": "{}"}
        for flags, model in (((), "fixture"), (("--approve",), "project")):
            with self.subTest(flags=flags):
                peer = TerminalPeer([self.binary, *flags], 64, 12, env, cwd=self.directory)
                self.addCleanup(peer.close)
                peer.expect("Ready")
                peer.resize(43, 8)
                start = peer.mark()
                peer.send("term 雪\r")
                peer.expect("Reply to term", start=start)
                self.assertEqual(self.provider_requests()[-1]["model"], model)
                peer.send(b"\x04")
                self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
                if os.name != "nt":
                    self.assertTrue(peer.device.mode_restored())

    def test_tui_model_switch_persists_favorites_and_survives_resume(self):
        journal = self.directory / "journal"
        journal.mkdir(mode=0o700)
        user = self.directory / "user config"
        self.config(session={"directory": str(journal)}, provider={"models": {"fixture": {}, "second": {"name": "Second"}}})
        env = {**self.env, "FOO_CONFIG_DIR": str(user)}

        def tui(*flags):
            peer = TerminalPeer(self.argv("tui", *flags), 100, 14, env, cwd=self.directory)
            self.addCleanup(peer.close)
            return peer

        peer = tui()
        peer.expect("Ready  local/fixture")
        start = peer.mark()
        peer.send("/model\r")
        peer.expect("local/second", start=start)
        peer.expect("current", start=start)
        peer.send(b"\x1b[B\x06")
        peer.expect("> * local/second", start=start)
        start = peer.mark()
        peer.send("\r")
        peer.expect("model: local/second", start=start)
        start = peer.mark()
        peer.send("first\r")
        peer.expect("Completed  local/second", start=start)
        self.assertEqual(self.provider_requests()[-1]["model"], "second")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        self.assertEqual(json.loads((user / "favorites.json").read_text(encoding="utf-8")), {"version": 1, "models": ["local/second"]})
        records = [json.loads(row)["payload"]["record"] for row in (journal / "journal.jsonl").read_text().splitlines()]
        self.assertIn({"model": {"provider": "local", "id": "second"}}, records)

        peer = tui("--resume")
        peer.expect("Ready  local/second")
        start = peer.mark()
        peer.send("/model\r")
        peer.expect("> * local/second", start=start)
        peer.expect("current", start=start)
        peer.send(b"\x1b")
        start = peer.mark()
        peer.send("again\r")
        peer.expect("Completed  local/second", start=start)
        request = self.provider_requests()[-1]
        self.assertEqual(request["model"], "second")
        self.assertEqual([entry["role"] for entry in request["messages"]], ["user", "assistant", "user"])
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])

        # A resume with --model records the override, so the next plain resume keeps it.
        peer = tui("--resume", "--model", "local/fixture")
        peer.expect("Ready  local/fixture")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        records = [json.loads(row)["payload"]["record"] for row in (journal / "journal.jsonl").read_text().splitlines()]
        self.assertEqual([record for record in records if "model" in record][-1], {"model": {"provider": "local", "id": "fixture"}})
        peer = tui("--resume")
        peer.expect("Ready  local/fixture")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])

        # An unreadable favorites file never keeps the TUI from starting; Ctrl+F names it.
        (user / "favorites.json").unlink()
        (user / "favorites.json").mkdir()
        peer = tui("--resume")
        peer.expect("Ready  local/fixture")
        start = peer.mark()
        peer.send("/model\r")
        peer.expect("current", start=start)
        peer.send(b"\x06")
        # The path is long, so the notice wraps across status rows.
        peer.expect_visible(f"favorites file is unreadable: {user / 'favorites.json'}")
        peer.send(b"\x1b")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        self.assertTrue((user / "favorites.json").is_dir())

    def test_tui_mcp_peers_outlive_the_model_switch(self):
        """An MCP peer opened under one model keeps serving after the next switch and at quit.

        The peer borrows its server id, URL and headers from the configuration; a switch must not
        free what the cached peer still reads.
        """
        server = {"id": "web", "revision": MODERN, "transport": {"http": {
            "url": self.origin + "/modern", "headers": [{"name": "X-Fixture", "value": "fixture-mcp-header"}],
        }}}
        self.config(mcp_servers=[server], enabled_tools=["mcp_web_lookup"], permissions="allow",
                    provider={"models": {"fixture": {}, "second": {}, "third": {}}})
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")

        def switch(model):
            start = peer.mark()
            peer.send(f"/model local/{model}\r")
            peer.expect(f"model: local/{model}", start=start)

        def prompt(text, model):
            start = peer.mark()
            peer.send(text + "\r")
            peer.expect(f"Completed  local/{model}", start=start)
            self.assertEqual(self.provider_requests()[-1]["model"], model)
            return start

        switch("second")
        start = prompt("call mcp_web_lookup", "second")
        peer.expect("loopback tool result", start=start)
        switch("third")
        # The fixture provider reuses one tool-call id, so this run lists the registry without calling.
        prompt("hello", "third")
        self.assertEqual([item["function"]["name"] for item in self.provider_requests()[-1]["tools"]], ["mcp_web_lookup"])
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        methods = [req["method"] for path, req in self.server.requests if path == "/modern"]
        self.assertEqual(methods.count("tools/call"), 1, methods)

    def test_tui_mcp_lists_peer_states_and_disables_a_server(self):
        marker = self.directory / "stdio-started"
        server, _ = self.stdio_config(marker)
        web = {"id": "web", "revision": MODERN, "transport": {"http": {"url": self.origin + "/modern"}}}
        self.config(mcp_servers=[server, web], enabled_tools=["mcp_pipe_lookup"], permissions="allow")
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        peer.send("/mcp\r")
        screen = "\n".join(peer.expect_visible("web   http   not connected"))
        self.assertIn("pipe  stdio  not connected", screen)
        self.assertFalse(marker.exists())

        start = peer.mark()
        peer.send("call mcp_pipe_lookup\r")
        peer.expect("Completed  local/fixture", start=start)
        peer.send("/mcp\r")
        screen = "\n".join(peer.expect_visible("pipe  stdio  connected"))
        self.assertIn("web   http   not connected", screen)

        start = peer.mark()
        peer.send("/mcp disable pipe\r")
        peer.expect("pipe: disabled", start=start)
        start = peer.mark()
        peer.send("hello\r")
        peer.expect("Reply to hello", start=start)
        peer.expect("Completed  local/fixture", start=start)
        self.assertEqual(self.provider_requests()[-1].get("tools", []), [])
        start = peer.mark()
        peer.send("/mcp enable pipe\r")
        peer.expect("pipe: not connected", start=start)
        start = peer.mark()
        peer.send("/mcp reconnect pipe\r")
        peer.expect("pipe: connected", start=start)
        start = peer.mark()
        peer.send("/mcp reconnect nope\r")
        peer.expect("unknown MCP server nope", start=start)
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        self.assertEqual([path for path, _ in self.server.requests if path == "/modern"], [])

    def test_tui_runs_without_an_alias_only_a_disabled_server_could_supply(self):
        work, _ = self.stdio_config(self.directory / "work-started")
        docs, _ = self.stdio_config(self.directory / "docs-started")
        self.config(mcp_servers=[{**work, "id": "work"}, {**docs, "id": "work_docs"}],
                    enabled_tools=["mcp_work_lookup", "mcp_work_docs_lookup"], permissions="allow")
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        start = peer.mark()
        peer.send("/mcp disable work_docs\r")
        peer.expect("work_docs: disabled", start=start)
        start = peer.mark()
        peer.send("call mcp_work_lookup\r")
        peer.expect("Completed  local/fixture", start=start)
        self.assertEqual([item["function"]["name"] for item in self.provider_requests()[-1]["tools"]], ["mcp_work_lookup"])
        self.assertFalse((self.directory / "docs-started").exists())
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        self.config(mcp_servers=[{**work, "id": "work"}, {**docs, "id": "work_docs"}],
                    enabled_tools=["mcp_work_lookup", "mcp_work_docs_nope"], permissions="allow")
        missing = self.execute("run", "--prompt", "hello")
        self.assertEqual((missing.returncode, missing.stderr), (6, b"foo: Unavailable\n"))

    def test_tui_reload_reads_the_files_again_and_keeps_the_switched_model(self):
        marker = self.directory / "stdio-started"
        server, _ = self.stdio_config(marker)
        models = {"models": {"fixture": {}, "second": {}}}
        self.config(mcp_servers=[server], enabled_tools=["mcp_pipe_lookup"], permissions="allow", provider=models)
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        start = peer.mark()
        peer.send("/model local/second\r")
        peer.expect("model: local/second", start=start)
        start = peer.mark()
        peer.send("call mcp_pipe_lookup\r")
        peer.expect("Completed  local/second", start=start)
        peer.send("/mcp\r")
        peer.expect_visible("pipe  stdio  connected")
        start = peer.mark()
        peer.send("/thinking high\r")
        peer.expect("thinking set to high", start=start)

        self.config(mcp_servers=[server], enabled_tools=[], permissions="allow",
                    provider={**models, "headers": [{"name": "X-Reloaded", "value": "yes"}]},
                    tui={"keys": {"quit": "ctrl+q"}})
        start = peer.mark()
        peer.send("/reload\r")
        peer.expect("configuration reloaded", start=start)
        peer.send("/mcp\r")
        peer.expect_visible("pipe  stdio  not connected")
        start = peer.mark()
        peer.send("hello\r")
        peer.expect("Reply to hello", start=start)
        peer.expect_visible("Completed  local/second")
        request = self.provider_requests()[-1]
        self.assertEqual((request["model"], request.get("tools", [])), ("second", []))
        self.assertEqual(request.get("reasoning_effort"), "high")
        self.assertEqual(self.server.provider_headers[-1].get("X-Reloaded"), "yes")

        journal = self.directory / "journal"
        journal.mkdir(mode=0o700)
        self.config(session={"directory": str(journal)}, provider=models)
        start = peer.mark()
        peer.send("/reload\r")
        peer.expect("the session directory changed. Restart foo to use it", start=start)
        self.profile.write_text("{", encoding="utf-8")
        start = peer.mark()
        peer.send("/reload\r")
        peer.expect("config invalid_json from file", start=start)
        start = peer.mark()
        peer.send("again\r")
        peer.expect("Reply to again", start=start)
        self.assertEqual(self.provider_requests()[-1]["model"], "second")
        self.assertEqual(self.server.provider_headers[-1].get("X-Reloaded"), "yes")
        peer.send(b"\x11")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])

    def test_tui_reload_refuses_new_journal_limits(self):
        journal = self.directory / "journal"
        journal.mkdir(mode=0o700)
        self.config(session={"directory": str(journal)})
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        self.config(session={"directory": str(journal), "limits": {"max_record_bytes": 4096}})
        start = peer.mark()
        peer.send("/reload\r")
        peer.expect("the session limits changed. Restart foo to use them", start=start)
        start = peer.mark()
        peer.send("hello\r")
        peer.expect("Reply to hello", start=start)
        # Wait for the run to end, or the next /reload is refused as busy.
        peer.expect("Completed  local/fixture", start=start)
        self.config(session={"directory": str(journal)})
        start = peer.mark()
        peer.send("/reload\r")
        peer.expect("configuration reloaded", start=start)
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])

    def test_tui_quit_after_reload_closes_the_http_peer_with_reloaded_headers(self):
        web = {"id": "web", "revision": LEGACY, "transport": {"http": {"url": self.origin + "/session",
               "headers": [{"name": "X-Peer", "value": "first"}]}}}
        self.config(mcp_servers=[web], permissions="allow")
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        web["transport"]["http"]["headers"] = [{"name": "X-Peer", "value": "reloaded"}]
        self.config(mcp_servers=[web], permissions="allow")
        start = peer.mark()
        peer.send("/reload\r")
        peer.expect("configuration reloaded", start=start)
        start = peer.mark()
        peer.send("/mcp reconnect web\r")
        peer.expect("web: connected", start=start)
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        self.assertEqual([(path, headers.get("X-Peer"), headers.get("MCP-Session-Id")) for path, headers in self.server.deletes],
                         [("/session", "reloaded", "fixture-session")])

    def test_tui_mcp_disable_and_reconnect_survive_a_failed_peer_shutdown(self):
        web = {"id": "web", "revision": LEGACY, "transport": {"http": {"url": self.origin + "/session"}}}
        self.config(mcp_servers=[web], permissions="allow")
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        self.server.delete_status = 500
        for command, reply in (
            ("/mcp reconnect web", "web: connected"), ("hello", "Reply to hello"),
            ("/mcp reconnect web", "web: connected"), ("/mcp disable web", "web: disabled"), ("again", "Reply to again"),
        ):
            start = peer.mark()
            peer.send(command + "\r")
            peer.expect(reply, start=start)
        self.assertEqual(len(self.server.deletes), 2)
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])

    def test_tui_config_after_thinking_and_a_model_switch(self):
        models = {"models": {"fixture": {}, "second": {}}}
        self.config(provider=models)
        peer = TerminalPeer(self.argv("tui"), 100, 14, self.env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        for command, reply in (("/thinking low", "thinking set to low"), ("/model local/second", "model: local/second")):
            start = peer.mark()
            peer.send(command + "\r")
            peer.expect(reply, start=start)
        # `/config` reads the provenance list a switch used to free; the pane shows only its tail.
        start = peer.mark()
        peer.send("/config\r")
        peer.expect('"prompt_files"', start=start)
        start = peer.mark()
        peer.send("/thinking high\r")
        peer.expect("thinking set to high", start=start)
        start = peer.mark()
        peer.send("/config\r")
        peer.send("hello\r")
        peer.expect("Reply to hello", start=start)
        self.assertEqual(self.provider_requests()[-1].get("reasoning_effort"), "high")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])

    def test_tui_journals_the_launch_model_so_resume_keeps_the_provider(self):
        journal = self.directory / "journal"
        journal.mkdir(mode=0o700)
        self.config(
            session={"directory": str(journal)},
            providers={
                "local": {"family": "openai_chat", "base_url": self.origin, "models": {"fixture": {}}},
                "other": {"family": "openai_chat", "base_url": self.origin, "credential": {"environment": "OTHER_KEY"}, "models": {"second": {}}},
            },
        )
        env = {**self.env, "OTHER_KEY": "other-secret"}
        peer = TerminalPeer(self.argv("tui", "--model", "other/second"), 100, 14, env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  other/second")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        records = [json.loads(row)["payload"]["record"] for row in (journal / "journal.jsonl").read_text().splitlines()]
        self.assertEqual(records[1:], [{"model": {"provider": "other", "id": "second"}}])
        resumed = self.invoke("run", "--resume", "--prompt", "which", "--config", self.profile, env=env)
        self.assertEqual((resumed.returncode, resumed.stdout), (0, b"Reply to which\n"), resumed.stderr)
        self.assertEqual(self.provider_requests()[-1]["model"], "second")
        self.assertEqual(self.server.provider_authorizations[-1], "Bearer other-secret")
        # Without the recorded provider's credential the resume fails instead of using the default model.
        refused = self.execute("run", "--resume", "--prompt", "which")
        self.assertEqual((refused.returncode, refused.stdout), (2, b""))
        self.assertEqual(refused.stderr, b"foo: missing or invalid credential in environment variable OTHER_KEY. Set OTHER_KEY\n")

    def test_resume_checks_thinking_against_the_restored_model(self):
        journal = self.directory / "journal"
        journal.mkdir(mode=0o700)
        self.config(
            session={"directory": str(journal)},
            providers={
                "local": {"family": "openai_chat", "base_url": self.origin, "models": {"fixture": {}}},
                "claude": {"family": "anthropic_messages", "base_url": self.origin, "credential": {"environment": "CLAUDE_KEY"}, "models": {"c": {}}},
            },
            model="claude/c",
        )
        env = {**self.env, "CLAUDE_KEY": "claude-secret"}
        refusal = b"anthropic_messages does not take thinking level xhigh; use one of none, low, medium, high, max"
        fresh = self.invoke("run", "--thinking", "xhigh", "--prompt", "x", "--config", self.profile, env=env)
        self.assertEqual((fresh.returncode, fresh.stdout), (2, b""))
        self.assertIn(refusal, fresh.stderr)
        first = self.invoke("run", "--model", "local/fixture", "--prompt", "which", "--config", self.profile, env=env)
        self.assertEqual((first.returncode, first.stdout), (0, b"Reply to which\n"), first.stderr)
        resumed = self.invoke("run", "--resume", "--thinking", "xhigh", "--prompt", "again", "--config", self.profile, env=env)
        self.assertEqual((resumed.returncode, resumed.stdout), (0, b"Reply to again\n"), resumed.stderr)
        request = self.provider_requests()[-1]
        self.assertEqual((request["model"], request.get("reasoning_effort")), ("fixture", "xhigh"))
        peer = TerminalPeer(self.argv("tui", "--resume", "--thinking", "xhigh"), 100, 14, env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        peer = TerminalPeer(self.argv("tui", "--resume", "--model", "claude/c", "--thinking", "high"), 100, 14, env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  claude/c")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        refused = self.invoke("run", "--resume", "--thinking", "xhigh", "--prompt", "again", "--config", self.profile, env=env)
        self.assertEqual((refused.returncode, refused.stdout), (2, b""))
        self.assertIn(refusal, refused.stderr)

    def test_tui_resume_needs_no_configured_model(self):
        journal = self.directory / "journal"
        journal.mkdir(mode=0o700)
        profile = json.loads(self.profile.read_text(encoding="utf-8"))
        del profile["model"]
        profile["session"] = {"directory": str(journal)}
        self.profile.write_text(json.dumps(profile), encoding="utf-8")
        env = {key: value for key, value in self.env.items() if not key.endswith("_API_KEY")}
        env["FOO_CONFIG_DIR"] = str(self.directory / "user config")
        unselected = b'foo: config missing_value from defaults at model: no model selected and no provider has a credential. Run foo auth login PROVIDER or set "model" in config\n'
        first = self.invoke("run", "--model", "local/fixture", "--prompt", "which", "--config", self.profile, env=env)
        self.assertEqual((first.returncode, first.stdout), (0, b"Reply to which\n"), first.stderr)
        resumed = self.invoke("run", "--resume", "--prompt", "again", "--config", self.profile, env=env)
        self.assertEqual((resumed.returncode, resumed.stdout), (0, b"Reply to again\n"), resumed.stderr)
        peer = TerminalPeer([self.binary, "tui", "--resume", "--config", self.profile], 100, 14, env, cwd=self.directory)
        self.addCleanup(peer.close)
        peer.expect("Ready  local/fixture")
        peer.send(b"\x04")
        self.assertEqual(peer.wait(), 0, peer.capture()[-800:])
        self.assertEqual(self.provider_requests()[-1]["model"], "fixture")
        rows = (journal / "journal.jsonl").read_text(encoding="utf-8").splitlines()
        self.assertEqual(len([row for row in rows if "model" in json.loads(row)["payload"]["record"]]), 1)
        (journal / "journal.jsonl").write_bytes((rows[0] + "\n").encode())
        for command in (("run", "--resume", "--prompt", "again"), ("tui", "--resume")):
            with self.subTest(command=command):
                empty = self.invoke(*command, "--config", self.profile, env=env)
                self.assertEqual((empty.returncode, empty.stdout, empty.stderr), (2, b"", unselected))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="?", type=Path)
    parser.add_argument("--stdio-peer", type=Path)
    args = parser.parse_args()
    if args.stdio_peer:
        stdio_peer(args.stdio_peer)
    elif args.binary:
        Production.binary = args.binary.resolve()
        unittest.main(argv=[sys.argv[0], "-v"])
    else:
        parser.error("Pass the production binary to test")
