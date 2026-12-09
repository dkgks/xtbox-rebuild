#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
github_push_and_build.py —— 一条命令走完：
建仓库 → 上传整个工程 → 触发 GitHub Actions → 等编译 → 下载 ipa 到本地

用法：
    python3 tools/github_push_and_build.py --token ghp_xxxxxxxx
    python3 tools/github_push_and_build.py --token ghp_xxx --repo xtbox-rebuild --private

token 需要什么权限：
    classic PAT            → 勾 repo + workflow
    fine-grained PAT       → Administration:write, Contents:write, Workflows:write,
                              Actions:read（仓库范围选 All repositories 或新建的那个）

跑完会在这里留下：小特盒子2.0.ipa
"""

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

API = "https://api.github.com"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORKFLOW_FILE = ".github/workflows/build-unsigned-ipa.yml"
SKIP_DIRS = {".git", "build", "check", "DerivedData", "Payload", "__pycache__"}
SKIP_EXT = {".ipa", ".zip", ".DS_Store"}


def log(msg):
    print(msg, flush=True)


def api(method, path, token, body=None, raw=False, accept=None):
    url = path if path.startswith("http") else API + path
    data = None
    headers = {
        "Authorization": "Bearer " + token,
        "Accept": accept or ("application/vnd.github+json"),
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "xtbox-rebuild",
    }
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            payload = r.read()
            return r.status, (payload if raw else (json.loads(payload) if payload else {}))
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        return e.code, {"error": detail}
    except urllib.error.URLError as e:
        return 0, {"error": str(e)}


def collect_files():
    out = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for fn in filenames:
            if fn in SKIP_EXT or fn.endswith((".ipa", ".zip")):
                continue
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, ROOT).replace(os.sep, "/")
            if rel.startswith("tools/") and fn == "github_push_and_build.py":
                continue
            out.append((rel, full))
    return sorted(out)


def ensure_repo(token, repo, private):
    st, me = api("GET", "/user", token)
    if st != 200:
        log("✗ token 无效或没权限：%s" % me.get("error", "")[:300])
        return None, None
    owner = me["login"]
    log("账号：%s" % owner)

    st, r = api("GET", "/repos/%s/%s" % (owner, repo), token)
    if st == 200:
        log("仓库已存在：%s" % r["html_url"])
        seed_repo(token, owner, repo)
        return owner, repo
    if st != 404:
        log("✗ 查询仓库失败：%s" % str(r)[:300])
        return None, None

    st, r = api("POST", "/user/repos", token, {
        "name": repo,
        "private": private,
        "description": "XTBox iOS rebuild (reverse-engineered from unsigned IPA)",
        "auto_init": False,
    })
    if st not in (200, 201):
        log("✗ 建仓库失败：%s" % str(r)[:400])
        return None, None
    log("✓ 已建仓库：%s" % r["html_url"])
    seed_repo(token, owner, repo)
    return owner, repo


def seed_repo(token, owner, repo):
    """空仓库无法建 blob/tree，先用 Contents API 塞一个文件把 main 建出来。"""
    body = {"message": "init", "content": base64.b64encode(b"# xtbox-rebuild\n").decode()}
    st, r = api("PUT", "/repos/%s/%s/contents/README.md" % (owner, repo), token, body)
    if st in (200, 201):
        log("✓ 初始化分支")
    else:
        log("⚠ 初始化分支返回 %s：%s" % (st, str(r)[:200]))


def default_branch(token, owner, repo):
    st, r = api("GET", "/repos/%s/%s" % (owner, repo), token)
    return (r.get("default_branch") or "main") if st == 200 else "main"


def push_tree(token, owner, repo, files):
    log("上传 %d 个文件…" % len(files))
    entries = []
    for rel, full in files:
        with open(full, "rb") as f:
            content = base64.b64encode(f.read()).decode()
        st, r = api("POST", "/repos/%s/%s/git/blobs" % (owner, repo), token,
                    {"content": content, "encoding": "base64"})
        if st not in (200, 201):
            log("✗ 传 %s 失败：%s" % (rel, str(r)[:200]))
            return None
        entries.append({"path": rel, "mode": "100644",
                        "type": "blob", "sha": r["sha"]})

    st, tree = api("POST", "/repos/%s/%s/git/trees" % (owner, repo), token,
                   {"tree": entries})
    if st not in (200, 201):
        log("✗ 建 tree 失败：%s" % str(tree)[:300])
        return None

    br = default_branch(token, owner, repo)
    parents = []
    st, ref0 = api("GET", "/repos/%s/%s/git/ref/heads/%s" % (owner, repo, br), token)
    if st == 200:
        parents = [ref0["object"]["sha"]]

    body = {"message": "XTBox iOS rebuild", "tree": tree["sha"]}
    if parents:
        body["parents"] = parents
    st, commit = api("POST", "/repos/%s/%s/git/commits" % (owner, repo), token, body)
    if st not in (200, 201):
        log("✗ 建 commit 失败：%s" % str(commit)[:300])
        return None

    st, ref = api("POST", "/repos/%s/%s/git/refs" % (owner, repo), token,
                  {"ref": "refs/heads/" + br, "sha": commit["sha"]})
    if st not in (200, 201):
        st2, ref2 = api("PATCH", "/repos/%s/%s/git/refs/heads/%s" % (owner, repo, br),
                        token, {"sha": commit["sha"], "force": True})
        if st2 not in (200, 201):
            log("✗ 建分支失败：%s / %s" % (str(ref)[:200], str(ref2)[:200]))
            return None
    log("✓ 已推到 %s：%s" % (br, commit["sha"][:8]))
    return commit["sha"]


def dispatch(token, owner, repo):
    st, r = api("POST", "/repos/%s/%s/actions/workflows/%s/dispatches" % (
        owner, repo, urllib.parse.quote(os.path.basename(WORKFLOW_FILE))), token,
        {"ref": default_branch(token, owner, repo)})
    if st == 204:
        log("✓ 已触发 Actions")
        return True
    log("⚠ 手动触发失败（%s），靠 push 自动触发试试：%s" % (st, str(r)[:300]))
    return False


def wait_run(token, owner, repo, since, timeout=900):
    log("等编译开始（最多 15 分钟）…")
    t0 = time.time()
    run_id = None
    while time.time() - t0 < timeout:
        st, r = api("GET", "/repos/%s/%s/actions/runs?per_page=10" % (owner, repo), token)
        if st == 200:
            for run in r.get("workflow_runs", []):
                if run.get("created_at", "") >= since or run_id is None:
                    run_id = run["id"]
                    status, concl = run["status"], run.get("conclusion")
                    if status == "completed":
                        log("构建结束：%s" % concl)
                        return run_id, concl
                    log("  …状态 %s" % status)
                    break
        time.sleep(15)
    log("✗ 等超时")
    return run_id, None


def fetch_logs(token, owner, repo, run_id):
    st, r = api("GET", "/repos/%s/%s/actions/runs/%s/jobs" % (owner, repo, run_id), token)
    if st != 200:
        return
    for job in r.get("jobs", []):
        for step in job.get("steps", []):
            log("   %s %s" % (step["conclusion"] or "-", step["name"]))
        if job.get("conclusion") == "failure":
            jid = job["id"]
            url = "%s/repos/%s/%s/actions/jobs/%s/logs" % (API, owner, repo, jid)
            rc = subprocess.run(["curl", "-sSL", "-H", "Authorization: Bearer " + token,
                                 "-H", "User-Agent: xtbox", url],
                                capture_output=True, text=True)
            text = rc.stdout or ""
            errs = [ln for ln in text.splitlines()
                    if re.search(r"(error:|fatal error:|Command PhaseScriptExecution failed|BUILD FAILED)", ln)]
            if errs:
                log("\n---- 编译错误 ----")
                for ln in errs[:60]:
                    log(ln)


def download_artifact(token, owner, repo, run_id, dest):
    st, r = api("GET", "/repos/%s/%s/actions/runs/%s/artifacts" % (owner, repo, run_id), token)
    if st != 200 or not r.get("artifacts"):
        log("✗ 找不到 artifact")
        return None
    art = next((a for a in r["artifacts"] if "ipa" in a["name"].lower()), r["artifacts"][0])
    log("下载 artifact：%s（%.1f KB）" % (art["name"], art["size_in_bytes"] / 1024))

    url = art["archive_download_url"]
    tmp = dest + ".zip"
    rc = subprocess.run(["curl", "-sSL", "-H", "Authorization: Bearer " + token,
                         "-H", "User-Agent: xtbox", "-o", tmp, url])
    if rc.returncode != 0 or not os.path.exists(tmp):
        log("✗ 下载失败")
        return None

    with zipfile.ZipFile(tmp) as z:
        names = z.namelist()
        ipa = next((n for n in names if n.endswith(".ipa")), None)
        if not ipa:
            log("✗ zip 里没有 ipa：%s" % names)
            return None
        with open(dest, "wb") as f:
            f.write(z.read(ipa))
    os.remove(tmp)
    return dest


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--token", required=True, help="GitHub Personal Access Token")
    ap.add_argument("--repo", default="xtbox-rebuild")
    ap.add_argument("--private", action="store_true", help="建私有仓库（macOS 计费 ×10）")
    args = ap.parse_args()

    token = args.token.strip()
    if not re.match(r"^(gh[ps]_|github_pat_)", token):
        log("⚠ token 格式不像 GitHub token，仍然继续试")

    log("工程目录：%s" % ROOT)
    files = collect_files()
    if not any(f[0] == WORKFLOW_FILE for f in files):
        log("✗ 找不到 %s" % WORKFLOW_FILE)
        return 2
    log("待上传 %d 个文件" % len(files))

    owner, repo = ensure_repo(token, args.repo, args.private)
    if not owner:
        return 2

    since = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    if not push_tree(token, owner, repo, files):
        return 2

    dispatch(token, owner, repo)
    run_id, concl = wait_run(token, owner, repo, since)
    if run_id:
        fetch_logs(token, owner, repo, run_id)

    if concl != "success":
        log("\n✗ 构建没成功。上面是失败步骤与 error 行；把这段贴给助手即可。")
        log("   仓库：https://github.com/%s/%s/actions" % (owner, repo))
        return 1

    dest = os.path.join(ROOT, "..", "小特盒子2.0.ipa")
    dest = os.path.abspath(dest)
    got = download_artifact(token, owner, repo, run_id, dest)
    if not got:
        return 2

    size = os.path.getsize(dest)
    log("\n✓ 完成：%s（%.1f KB）" % (dest, size / 1024))
    log("仓库：https://github.com/%s/%s" % (owner, repo))
    return 0


if __name__ == "__main__":
    sys.exit(main())
