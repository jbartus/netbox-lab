# /// script
# requires-python = ">=3.12"
# dependencies = ["fastapi[standard]"]
# ///
# run: uv run ui/app.py
import asyncio
import contextlib
import fcntl
import json
import os
import pty
import re
import shutil
import signal
import struct
import subprocess
import termios
import threading
import time
from pathlib import Path
from typing import Literal
from urllib.parse import urlsplit

import uvicorn
from fastapi import FastAPI, Request, Response, WebSocket
from fastapi.middleware.trustedhost import TrustedHostMiddleware
from fastapi.responses import HTMLResponse, RedirectResponse, StreamingResponse
from fastapi.templating import Jinja2Templates

HERE = Path(__file__).parent
ROOT = HERE.parent
TFVARS = ROOT / "terraform.tfvars"
LOG = HERE / "run.log"
LOG.write_text("")
# shell tab sessions live on a private tmux server, one session per host, so they outlive the page
# and can be read from outside it: tmux -L lab capture-pane -p -t <host>
TMUX = ["tmux", "-L", "lab"]
# the claude tab's session gets its own, so a destroy leaves it be and stopping the ui ends it
CLAUDE_TMUX = ["tmux", "-L", "claude"]

@contextlib.asynccontextmanager
async def lifespan(app):
    yield
    subprocess.run([*CLAUDE_TMUX, "kill-server"], capture_output=True)


app = FastAPI(lifespan=lifespan)
# this server runs terraform and opens root shells, so it only answers its own page: the host check stops
# DNS rebinding, and the origin check stops any other site open in the browser from posting or opening a shell
app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])
templates = Jinja2Templates(directory=HERE / "templates")
proc = None


def same_origin(headers):
    origin = headers.get("origin")
    return origin is None or urlsplit(origin).netloc == headers.get("host")


@app.middleware("http")
async def only_this_page(request: Request, call_next):
    if not same_origin(request.headers):
        return Response(status_code=403)
    return await call_next(request)


def parse():
    s = TFVARS.read_text()
    vals = dict(re.findall(r"^(\w+)\s*=\s*(true|false)", s, re.MULTILINE))
    vals |= dict(re.findall(r'^(\w+)\s*=\s*"(.*)"', s, re.MULTILINE))
    bools, strs, descs = [], [], {}
    # the rows are the variables the repo defines; a value comes from tfvars, else the variable's default
    for k, body in re.findall(r'variable "(\w+)" {(.*?)\n}', (ROOT / "variables.tf").read_text(), re.DOTALL):
        f = dict(re.findall(r'^\s*(description|type|default)\s*=\s*"?(.*?)"?$', body, re.MULTILINE))
        (bools if f["type"] == "bool" else strs).append((k, vals.get(k, f.get("default", ""))))
        descs[k] = f.get("description", "")
    return s, bools, strs, descs


@app.get("/values")
def values():
    _, bools, strs, _ = parse()
    return {k: v == "true" for k, v in bools} | dict(strs)


@app.get("/", response_class=HTMLResponse)
def index(request: Request):
    _, bools, strs, descs = parse()
    return templates.TemplateResponse(request, "index.html", {"bools": bools, "strs": strs, "descs": descs})


@app.post("/save")
async def save(request: Request):
    form = await request.form()
    s, bools, strs, _ = parse()
    old = dict(bools) | {k: json.dumps(v) for k, v in strs}
    vals = {k: "true" if k in form else "false" for k, _ in bools}
    vals |= {k: json.dumps(form[k]) for k, _ in strs}
    for k, v in vals.items():
        s, n = re.subn(rf"^({k}\s*=\s*).*", lambda m: m[1] + v, s, flags=re.MULTILINE)
        if not n and v != old[k]:  # not in the file: added once it's changed from the default
            s = s.rstrip("\n") + f"\n{k} = {v}\n"
    TFVARS.write_text(s)
    return HTMLResponse("saved")


def tf_outputs():
    out = subprocess.run(["terraform", "output", "-json"], cwd=ROOT, capture_output=True, text=True, check=False).stdout
    return json.loads(out or "{}")


@app.get("/output", response_class=HTMLResponse)
def output(request: Request):
    return templates.TemplateResponse(request, "output.html", {"outputs": tf_outputs()})


@app.get("/hosts")
def hosts():
    return {k.removesuffix("_ssm_command"): o["value"] for k, o in tf_outputs().items() if k.endswith("_ssm_command")}


@app.websocket("/shell/{host}")
@app.websocket("/cloud-init/{host}")
async def shell(ws: WebSocket, host: str):
    if not same_origin(ws.headers):
        return await ws.close()  # before accept, so the handshake is refused
    await ws.accept()
    # say what's missing in the tab itself, instead of the session just closing
    installs = {"tmux": "brew install tmux", "session-manager-plugin": "brew install --cask session-manager-plugin"}
    if missing := [tool for tool in installs if not shutil.which(tool)]:
        fix = "; ".join(installs[tool] for tool in missing)
        await ws.send_bytes(f"the ssm tab needs {' and '.join(missing)}: {fix}\r\n".encode())
        return await ws.close()
    if host == "claude":
        # screenshared, so none of my mcp servers or connectors
        tmux, cmd = CLAUDE_TMUX, "ENABLE_CLAUDEAI_MCP_SERVERS=false claude --strict-mcp-config"
    elif cmd := hosts().get(host):
        tmux = TMUX
        # a new instance's ssm agent takes a minute or two to register, so keep trying until a session opens;
        # typing exit ends it cleanly, which ends the loop and the tmux session with it
        cmd = f"until {cmd}; do echo 'waiting for the ssm agent...'; sleep 5; done"
    else:
        return await ws.close()
    if ws.url.path.startswith("/cloud-init/"):
        # no tmux session: every connect reads the whole log again
        argv = ["sh", "-c", cmd.replace("sudo -i", "sudo tail -n +1 -f /var/log/cloud-init-output.log")]
    else:
        if subprocess.run([*tmux, "has-session", "-t", host], capture_output=True).returncode:
            subprocess.run([*tmux, "new-session", "-d", "-s", host, "-c", str(ROOT), cmd], check=True)
        # the page is just another tmux client, attached through a pty
        argv = [*tmux, "attach", "-t", host]
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["TERM"] = "xterm-256color"
        os.execvp(argv[0], argv)
    loop = asyncio.get_running_loop()
    out = asyncio.Queue()

    def readable():
        try:
            out.put_nowait(os.read(fd, 65536))
        except OSError:  # the client exited, e.g. the ssm session ended
            loop.remove_reader(fd)
            out.put_nowait(b"")

    async def pump():
        while data := await out.get():
            await ws.send_bytes(data)
        await ws.close()

    loop.add_reader(fd, readable)
    task = asyncio.create_task(pump())
    try:
        # bytes are keystrokes, text is a resize
        while (msg := await ws.receive())["type"] != "websocket.disconnect":
            if msg.get("bytes"):
                os.write(fd, msg["bytes"])
            elif msg.get("text"):
                size = json.loads(msg["text"])
                fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", size["rows"], size["cols"], 0, 0))
    finally:
        task.cancel()
        loop.remove_reader(fd)
        os.kill(pid, signal.SIGHUP)  # detaches this client; a tmux session keeps running
        os.close(fd)
        os.waitpid(pid, 0)


@app.get("/signedin")
def signedin():
    # the account and region terraform will build in, or nothing while the session is expired
    aws = lambda *a: subprocess.run(["aws", *a, "--output", "text"], capture_output=True, text=True).stdout.strip()
    account = aws("account", "get-account-information", "--query", "AccountName")
    return account and f'{account} {aws("ec2", "describe-availability-zones", "--query", "AvailabilityZones[0].RegionName")}'


@app.post("/signin")
def signin():
    subprocess.run(["aws", "sso", "login"], capture_output=True)  # opens the browser, returns once approved
    return signedin()


@app.get("/last")
def last():
    # the most recent terraform run; rc is null while it's still going
    return None if proc is None else {"cmd": proc.args[1], "rc": proc.poll()}


@app.get("/tail")
def tail():
    def gen():
        with LOG.open() as f:
            while True:
                line = f.readline()
                if line:
                    yield line
                elif proc is None or proc.poll() is not None:
                    return
                else:
                    time.sleep(0.5)
    return StreamingResponse(gen(), media_type="text/plain")


@app.post("/{cmd}")
def run(cmd: Literal["init", "show", "plan", "apply", "destroy"]):
    global proc
    # a click during a run re-attaches to it instead of starting a second one
    if proc is None or proc.poll() is not None:
        # -input=false: a missing variable fails in the terminal tab instead of prompting where nobody is looking
        auto = ["-auto-approve", "-input=false"]
        flags = {"init": ["-upgrade"], "plan": ["-input=false"], "apply": auto, "destroy": auto}.get(cmd, [])
        with LOG.open("w") as log:
            proc = subprocess.Popen(["terraform", cmd, *flags], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        if cmd in ("apply", "destroy"):
            threading.Thread(target=close_shells, args=(proc,), daemon=True).start()
    return RedirectResponse("/tail", status_code=303)


def close_shells(run):
    # an ssm session doesn't notice its instance is gone, so once a run succeeds the sessions of hosts it
    # removed would hang on forever
    if run.wait() == 0:
        up = hosts()
        sessions = subprocess.run([*TMUX, "ls", "-F", "#S"], capture_output=True, text=True).stdout.split()
        for s in set(sessions) - up.keys():
            subprocess.run([*TMUX, "kill-session", "-t", s], capture_output=True)


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=8000)
