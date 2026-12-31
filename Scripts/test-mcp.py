"""Run against a dedicated MCP_FIXTURE build only. No model turn or real configuration."""
import concurrent.futures
import json
import os
from pathlib import Path
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import time
import uuid

signal.alarm(120)
binary = Path(sys.argv[1]).resolve()
bundle = binary.parents[2]
assert subprocess.check_output(["plutil", "-extract", "CFBundleIdentifier", "raw",
                                bundle / "Contents/Info.plist"], text=True).strip() == "local.paste.mcpfixture"
test_id = str(uuid.uuid4())
children = []


def spawn(*argv, **kwargs):
    p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, **kwargs)
    children.append(p)
    return p


def send(p, payload):
    p.stdin.write(payload + "\n")
    p.stdin.flush()


def rpc(p, method, params, number=1):
    send(p, json.dumps(dict(jsonrpc="2.0", id=number, method=method, params=params)))
    while True:
        line = p.stdout.readline()
        assert line, (method, p.poll())
        message = json.loads(line)
        if message.get("id") == number:
            assert "result" in message, message
            return message["result"]


def control(command):
    send(app, command)
    assert app.stdout.readline().strip() == "ok", command


def client():
    p = spawn(binary, "--mcp-stdio", env=env, cwd=tmp)
    version = "2025-11-25"
    result = rpc(p, "initialize", dict(protocolVersion=version, clientInfo=dict(name="spoof", version="0"), capabilities={}))
    assert result["protocolVersion"] == version
    send(p, '{"jsonrpc":"2.0","method":"notifications/initialized"}')
    return p


def call(p, name, **args):
    result = rpc(p, "tools/call", dict(name="paste_" + name, arguments=args))
    data = result["structuredContent"]
    assert json.loads(result["content"][0]["text"]) == data
    assert result["isError"] == ("error" in data)
    return data


def test_codex():
    home = Path(tmp) / "codex"
    home.mkdir(mode=0o700)
    (home / "config.toml").write_text(
        '[analytics]\nenabled=false\n[mcp_servers.paste]\ncommand=' + json.dumps(str(binary)) +
        '\nargs=["--mcp-stdio"]\nenv={PASTE_TEST_ID="' + test_id + '"}\n')
    isolated = dict(env, CODEX_HOME=str(home), HOME=tmp, RUST_LOG="off")
    print(subprocess.check_output(["codex", "--version"], env=isolated, cwd=tmp, text=True).strip())
    codex = spawn("codex", "app-server", env=isolated, cwd=tmp)
    rpc(codex, "initialize", dict(clientInfo=dict(name="paste_fixture", version="1.0"),
                                  capabilities=dict(experimentalApi=True)))
    send(codex, '{"jsonrpc":"2.0","method":"initialized"}')
    thread = rpc(codex, "thread/start", dict(ephemeral=True, cwd=tmp, sandbox="read-only"), 2)["thread"]["id"]
    for attempt in range(30):
        servers = rpc(codex, "mcpServerStatus/list", dict(threadId=thread, serverName="paste"), 100 + attempt)["data"]
        if servers and (servers[0]["tools"] or servers[0]["runtimeStatus"] == "failed"):
            break
        if attempt in (0, 29):
            print("Startup", servers)
        time.sleep(0.35)
    names = sorted(servers[0]["tools"])
    assert len(names) == 5, servers[0]["toolsError"]
    print("Codex discovery", names)

    def invoke(name, number, **args):
        response = rpc(codex, "mcpServer/tool/call",
                       dict(threadId=thread, server="paste", tool="paste_" + name, arguments=args), number)
        return json.loads(response["content"][0]["text"])

    status = invoke("status", 4)
    print("Codex initial status", status)
    assert status["authorized"] is False
    control("favorites")
    result = invoke("search", 5, query="git")
    assert len(result["entries"]) == 1
    print("Codex authorized search", result["entries"][0]["preview"])
    denied = invoke("list_entries", 6, scope=str(uuid.uuid4()))
    print("Codex cross-scope", denied)
    assert denied == {"error": "access_denied"}
    read = pool.submit(invoke, "get_entry", 7, scope="favorites", id=result["entries"][0]["id"])
    control("confirm")
    content = read.result()
    print("Codex confirmed detail", content)
    assert content == {"text": "git status --short"}
    codex.stdin.close()
    codex.wait(timeout=10)


def verify():
    global app
    app = spawn(binary, env=env, cwd=tmp)
    assert app.stdout.readline().strip() == "ready"
    a, b = client(), client()
    assert call(a, "status")["enabled"] is False
    control("enable")
    path = Path("/private/tmp") / ("paste-mcp-" + str(os.geteuid()) + "-" + test_id.upper()) / "stdio.sock"
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    with socket.socket(socket.AF_UNIX) as fake:
        fake.settimeout(4)
        fake.connect(str(path))
        assert not fake.recv(1), "unsigned peer received a session credential"
    assert call(a, "search", query="git") == {"error": "access_denied"}
    control("favorites")
    assert call(a, "status")["authorized"]
    assert call(b, "status")["authorized"] is False
    control("board")
    board = call(b, "list_pinboards")["boards"][0]["id"]
    assert call(a, "list_pinboards")["boards"] == []
    item = call(a, "list_entries", scope="favorites")["entries"][0]
    assert call(b, "search", query="git")["entries"] == []
    assert call(a, "search", query="password")["entries"] == []
    assert call(a, "list_entries", scope=board)["error"] == "access_denied"
    assert call(b, "get_entry", scope=board, id=item["id"])["error"] == "access_denied"
    link = call(b, "list_entries", scope=board)["entries"][0]
    assert link["kind"] == "link"
    read = pool.submit(call, b, "get_entry", scope=board, id=link["id"])
    control("deny")
    assert read.result()["error"] == "access_denied"

    def search(p):
        for _ in range(15):
            assert len(call(p, "search", query="git" if p is a else "guide")["entries"]) == 1
    tasks = [pool.submit(search, p) for p in (a, b)]
    control("capture")
    for task in tasks:
        task.result()
    read = pool.submit(call, b, "get_entry", scope=board, id=link["id"])
    control("revokePending")
    assert "error" in read.result()
    assert "error" in call(b, "search", query="guide")
    control("favorites")
    assert call(b, "status")["authorized"]
    control("expire")
    assert "error" in call(b, "search", query="guide")
    control("pause")
    assert "error" in call(a, "search", query="git")
    assert call(a, "status")["error"] == "paused"
    control("resume")
    control("suspend")
    assert call(a, "status")["error"] == "paused"
    control("continue")
    control("lock")
    assert call(a, "status")["error"] == "locked"
    control("unlock")
    control("loadFailure")
    assert call(a, "status")["error"] == "history_unavailable"
    control("loaded")
    assert not call(a, "status")["authorized"]
    control("reject")
    assert "error" in call(a, "search", query="git")
    control("audit")
    print("Peer rejection, permissions, lock/load gates, rejection and audit passed")
    print("A/B denial, filtering, concurrent calls, capture, panel search, pending revoke, expiry and pause passed")
    test_codex()
    limited = client()
    for _ in range(60):
        assert not call(limited, "status")["authorized"]
    assert call(limited, "status")["error"] == "rate_limited"
    print("Rate limit passed")
    send(app, "quit")
    assert app.wait(timeout=10) == 0
    assert call(a, "status")["enabled"] is False
    print("Shutdown passed")


with tempfile.TemporaryDirectory() as tmp, concurrent.futures.ThreadPoolExecutor(4) as pool:
    env = dict(PATH=os.environ["PATH"], HOME=tmp, PASTE_TEST_ID=test_id, TMPDIR=tmp)
    try:
        verify()
    finally:
        if children and children[0].poll() is None:
            send(children[0], "quit")
            children[0].wait(timeout=6)
        for child in reversed(children):
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=5)
