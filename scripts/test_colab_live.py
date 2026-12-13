#!/usr/bin/env python3
"""Live end-to-end smoke test against Google Colab MCP (`colaboratory.googleapis.com/mcp`).

Run this from your local machine (where `colab --auth oauth2 sessions` has logged you in)
to verify the REAL Colab GPU pipeline (MCP calls, ConnectionInfo file upload/download,
`pdf_prepare.py`, and `tts_runner.py` on a live T4/L4 GPU) BEFORE testing on Android!

Usage:
  pip install google-auth requests pymupdf
  export COLAB_QUOTA_PROJECT=<your-gcp-project-id>
  python3 scripts/test_colab_live.py --engine kokoro --language es
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import sys
import tempfile
import uuid
from pathlib import Path
from typing import Any

import requests

MCP_URL = "https://colaboratory.googleapis.com/mcp"
COLAB_SCOPE = "https://www.googleapis.com/auth/colaboratory"
MARKER_START = "<<<READER_JSON_START>>>"
MARKER_END = "<<<READER_JSON_END>>>"

REPO_ROOT = Path(__file__).resolve().parent.parent
WORKER_DIR = REPO_ROOT / "app" / "assets" / "colab_worker"


def get_access_token(token_file: Path) -> str:
    env_token = os.environ.get("COLAB_ACCESS_TOKEN", "").strip()
    if env_token:
        return env_token

    if not token_file.exists():
        sys.exit(
            f"No existe {token_file} ni la variable COLAB_ACCESS_TOKEN.\n"
            "Ejecuta: pip install google-colab-cli && colab --auth oauth2 sessions"
        )
    from google.auth.transport.requests import Request
    from google.oauth2.credentials import Credentials

    creds = Credentials.from_authorized_user_file(str(token_file))
    if COLAB_SCOPE not in (creds.scopes or []):
        sys.exit(f"{token_file} no tiene scope {COLAB_SCOPE}")
    creds.refresh(Request())
    return creds.token


class LiveColabMcp:
    def __init__(self, access_token: str, quota_project: str) -> None:
        self._headers = {
            "Authorization": f"Bearer {access_token}",
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if quota_project:
            self._headers["x-goog-user-project"] = quota_project
        self._id = 1

    def call(self, tool: str, args: dict[str, Any]) -> dict[str, Any]:
        payload = {
            "jsonrpc": "2.0",
            "id": self._id,
            "method": "tools/call",
            "params": {"name": tool, "arguments": args},
        }
        self._id += 1
        resp = requests.post(MCP_URL, headers=self._headers, json=payload, timeout=660)
        resp.raise_for_status()
        # Colab SSE responses may omit charset=utf-8; force UTF-8 so accents don't mojibake.
        resp.encoding = "utf-8"

        ctype = resp.headers.get("content-type", "")
        if ctype.startswith("text/event-stream"):
            msg = None
            for line in resp.text.splitlines():
                if line.startswith("data:"):
                    ev = json.loads(line[5:])
                    if "result" in ev or "error" in ev:
                        msg = ev
            if not msg:
                raise RuntimeError(f"Empty SSE for {tool}: {resp.text[:300]}")
        else:
            msg = resp.json()

        if "error" in msg and msg["error"]:
            raise RuntimeError(f"RPC error on {tool}: {msg['error']}")

        result = msg.get("result", {})
        if result.get("isError"):
            raise RuntimeError(f"Tool error on {tool}: {result}")
        if isinstance(result.get("structuredContent"), dict):
            return result["structuredContent"]

        text = "\n".join(
            c.get("text", "") for c in result.get("content", []) if isinstance(c, dict)
        ).strip()
        return json.loads(text) if text else {}


def put_content(conn: dict[str, Any], path: str, body: dict[str, Any]) -> None:
    url = conn["url"].rstrip("/") + f"/api/contents/{path.lstrip('/')}"
    r = requests.put(
        url,
        headers={
            "X-Colab-Runtime-Proxy-Token": conn["token"],
            "Content-Type": "application/json",
        },
        json=body,
        timeout=120,
    )
    if r.status_code not in (200, 201, 409):
        raise RuntimeError(f"PUT {path} failed: HTTP {r.status_code} {r.text}")


def download_file(conn: dict[str, Any], remote_path: str, dest: Path) -> None:
    url = conn["url"].rstrip("/") + f"/files/{remote_path.lstrip('/')}"
    r = requests.get(
        url,
        headers={"X-Colab-Runtime-Proxy-Token": conn["token"]},
        timeout=120,
    )
    r.raise_for_status()
    dest.write_bytes(r.content)


def extract_marked_json(stdout: str) -> dict[str, Any]:
    s = stdout.rfind(MARKER_START)
    if s == -1:
        raise RuntimeError(f"No marker in stdout:\n{stdout[-800:]}")
    e = stdout.find(MARKER_END, s + len(MARKER_START))
    return json.loads(stdout[s + len(MARKER_START) : e].strip())


def main() -> None:
    parser = argparse.ArgumentParser(description="Live smoke test for Reader on Google Colab GPU.")
    parser.add_argument("--quota-project", default=os.environ.get("COLAB_QUOTA_PROJECT", ""))
    parser.add_argument("--token-file", default=str(Path.home() / ".config" / "colab-cli" / "token.json"))
    parser.add_argument("--engine", default="kokoro", choices=["kokoro", "qwen3", "chatterbox", "mock"])
    parser.add_argument("--language", default="es", choices=["es", "en"])
    parser.add_argument("--out", default="colab_smoke_test.ogg")
    args = parser.parse_args()

    if not args.quota_project and not os.environ.get("COLAB_ACCESS_TOKEN"):
        sys.exit("Define COLAB_QUOTA_PROJECT o pasa --quota-project <GCP_PROJECT_ID>")

    token = get_access_token(Path(args.token_file))
    mcp = LiveColabMcp(token, args.quota_project)

    print("1) Checking subscription & eligible GPUs...")
    sub = mcp.call("get_subscription", {})
    print("   Subscription:", sub)
    specs_resp = mcp.call("list_runtime_specs", {})
    specs = specs_resp.get("runtimeSpecs", [])
    eligible_gpus = [
        s["key"] for s in specs if s.get("eligible") and s.get("key", {}).get("variant") == "VARIANT_GPU"
    ]
    print("   Eligible GPUs:", eligible_gpus)
    if not eligible_gpus:
        sys.exit("No eligible GPUs returned by list_runtime_specs.")

    # Prefer T4 or L4 for quick smoke test
    chosen = next((g for g in eligible_gpus if g["accelerator"] in ("L4", "T4")), eligible_gpus[0])
    print("2) Creating runtime:", chosen)
    rt = mcp.call(
        "create_runtime",
        {"requestId": str(uuid.uuid4()), "runtime": {"runtimeSpec": chosen}},
    )
    rt_name = rt["name"]
    conn = rt.get("connectionInfo") or mcp.call("get_runtime", {"name": rt_name})["connectionInfo"]
    session = f"{rt_name}/sessions/reader-smoke"
    print(f"   Runtime ready: {rt_name}")

    try:
        job_id = f"smoke-{uuid.uuid4().hex[:8]}"
        print("3) Bootstrapping dependencies on Colab GPU...")
        pip_args = {
            "kokoro": ["pymupdf", "kokoro-onnx", "soundfile"],
            "qwen3": ["pymupdf", "qwen-tts", "soundfile"],
            "chatterbox": ["pymupdf", "chatterbox-tts", "soundfile"],
            "mock": ["pymupdf"],
        }[args.engine]
        bootstrap = f"""
import os, shutil, subprocess, sys
os.makedirs("/content/reader/worker", exist_ok=True)
os.makedirs("/content/reader/jobs/{job_id}", exist_ok=True)
apt_pkgs = [p for p in ("ffmpeg", "espeak-ng") if not shutil.which(p)]
if apt_pkgs:
    subprocess.run(["apt-get", "update", "-qq"], check=True)
    subprocess.run(["apt-get", "install", "-y", "-qq", *apt_pkgs], check=True)
subprocess.check_call([sys.executable, "-m", "pip", "install", "-q", *{pip_args!r}])
print('{MARKER_START}{{"ok": true}}{MARKER_END}')
"""
        res = mcp.call("execute_code", {"session": session, "code": bootstrap, "executionId": str(uuid.uuid4())})
        if res.get("executionError"):
            raise RuntimeError(f"Bootstrap failed: {res['executionError']}")

        print("4) Uploading pdf_prepare.py, tts_runner.py, and a test PDF via ConnectionInfo...")
        put_content(conn, "content/reader/worker/pdf_prepare.py", {
            "type": "file", "format": "text", "content": (WORKER_DIR / "pdf_prepare.py").read_text("utf-8"),
        })
        put_content(conn, "content/reader/worker/tts_runner.py", {
            "type": "file", "format": "text", "content": (WORKER_DIR / "tts_runner.py").read_text("utf-8"),
        })

        # Generate a tiny real PDF locally with pymupdf (or minimal valid PDF bytes)
        with tempfile.TemporaryDirectory() as td:
            pdf_file = Path(td) / "sample.pdf"
            import pymupdf
            doc = pymupdf.open()
            page = doc.new_page()
            sample_text = (
                "Hola, esta es una prueba real de Reader ejecutando síntesis de voz en una GPU de Google Colab."
                if args.language == "es"
                else "Hello, this is a live Reader smoke test synthesizing speech on a Google Colab GPU."
            )
            page.insert_text((72, 72), sample_text, fontsize=12)
            doc.save(str(pdf_file))
            doc.close()
            put_content(conn, f"content/reader/jobs/{job_id}/book.pdf", {
                "type": "file",
                "format": "base64",
                "content": base64.b64encode(pdf_file.read_bytes()).decode("ascii"),
            })

        print("5) Running pdf_prepare.py on Colab...")
        prep_code = f"""
import sys
sys.path.insert(0, "/content/reader/worker")
import pdf_prepare
pdf_prepare.prepare_pdf_job(
    pdf_path="/content/reader/jobs/{job_id}/book.pdf",
    output_dir="/content/reader/jobs/{job_id}",
    job_id="{job_id}",
    title="Smoke Test",
    language="{args.language}",
)
"""
        prep_res = mcp.call("execute_code", {"session": session, "code": prep_code, "executionId": str(uuid.uuid4())})
        if prep_res.get("executionError"):
            raise RuntimeError(f"pdf_prepare failed: {prep_res['executionError']}")
        summary = extract_marked_json(prep_res.get("stdout", ""))
        print("   Manifest summary:", summary)

        print(f"6) Running tts_runner.py ({args.engine}) on Colab GPU...")
        synth_code = f"""
import sys
sys.path.insert(0, "/content/reader/worker")
import tts_runner
tts_runner.synthesize_batch(
    job_dir="/content/reader/jobs/{job_id}",
    batch_index=0,
    engine_name="{args.engine}",
    voice="",
    language="{args.language}",
)
"""
        synth_res = mcp.call("execute_code", {"session": session, "code": synth_code, "executionId": str(uuid.uuid4())})
        if synth_res.get("executionError"):
            raise RuntimeError(f"tts_runner failed: {synth_res['executionError']}")
        synth_json = extract_marked_json(synth_res.get("stdout", ""))
        print("   Synthesis result:", synth_json)

        out_path = Path(args.out)
        print(f"7) Downloading {synth_json['remote_path']} -> {out_path}...")
        download_file(conn, synth_json["remote_path"], out_path)
        print(f"SUCCESS! Saved {out_path} ({out_path.stat().st_size} bytes, codec={synth_json['codec']})")
    finally:
        print(f"8) Cleaning up runtime {rt_name}...")
        mcp.call("delete_runtime", {"name": rt_name, "allowMissing": True})
        print("   Runtime deleted.")


if __name__ == "__main__":
    main()
