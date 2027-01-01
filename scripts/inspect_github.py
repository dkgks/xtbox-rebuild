#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""每日只读巡检 yige5d/XTBox-refresh，输出可直接转发的 Markdown 结果。

只读约束：
- 不修改仓库文件；版本/固件检查在临时 worktree 上运行。
- 不写 issue/PR/Release；状态文件只写在仓库外（默认
  /vol1/@appshare/ClaudeCode/.xtbox-inspect-state.json，可用 --state 覆盖）。

CI 告警口径：按 workflow name + event 分组，只报最新 run 的非成功状态；
已被同组后续成功覆盖的历史 failure/cancelled 不再重复报警。
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

OWNER = "yige5d"
REPO = "XTBox-refresh"
REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_STATE = Path("/vol1/@appshare/ClaudeCode/.xtbox-inspect-state.json")
EXPECTED_ASSET = "XiaoteBox-2.0-unsigned.ipa"
DEFAULT_BRANCH = "main"
FAIL_CONCLUSIONS = {"failure", "cancelled", "timed_out", "action_required", "startup_failure"}
ACTIVE_STATUSES = {"queued", "in_progress", "waiting", "pending", "requested"}
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
# 已随网页版移除的旧 Pages 自动工作流仍残留在 GitHub Actions；忽略它，避免旧 run 污染 CI 状态。
IGNORED_WORKFLOW_PREFIXES = ("pages build and deployment", "Pages (")


def run(cmd: list[str], cwd: Path | None = None, timeout: int = 90,
        env: dict | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        cmd, cwd=str(cwd) if cwd else None, text=True, capture_output=True,
        timeout=timeout, env=env,
    )


def short(sha: str | None) -> str:
    return (sha or "")[:7]


def iso_now() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")


def gh_bin() -> str | None:
    return shutil.which("gh")


def github_token() -> str:
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
    if token:
        return token.strip()
    token_file = Path.home() / ".claude" / ".github_token"
    if token_file.is_file():
        try:
            return token_file.read_text(encoding="utf-8").strip()
        except OSError:
            return ""
    return ""


class ApiClient:
    def __init__(self) -> None:
        self.gh = gh_bin()
        self.token = github_token()

    def _get(self, path: str):
        errors: list[str] = []
        accept = "Accept: application/vnd.github+json"
        if self.gh:
            try:
                env = os.environ.copy()
                if self.token:
                    env["GH_TOKEN"] = self.token
                p = run([self.gh, "api", "-H", accept, path], timeout=35, env=env)
                if p.returncode == 0:
                    return json.loads(p.stdout)
                errors.append((p.stderr or p.stdout).strip()[:300])
            except Exception as exc:  # noqa: BLE001
                errors.append(f"gh api: {exc}")
        url = f"https://api.github.com{path}"
        try:
            cmd = [
                "curl", "-4", "-sS", "--retry", "3", "--retry-delay", "2",
                "--retry-all-errors", "--max-time", "30", "-H", accept, url,
            ]
            if self.token:
                cmd[1:1] = ["-H", f"Authorization: Bearer {self.token}"]
            p = run(cmd, timeout=80)
            if p.returncode == 0 and p.stdout.strip():
                return json.loads(p.stdout)
            errors.append((p.stderr or p.stdout).strip()[:300])
        except Exception as exc:  # noqa: BLE001
            errors.append(f"curl: {exc}")
        raise RuntimeError("; ".join(e for e in errors if e) or "GitHub API 请求失败")

    def get(self, path: str):
        return self._get(path)


def fetch_origin() -> tuple[bool, str]:
    env = os.environ.copy()
    env["GIT_TERMINAL_PROMPT"] = "0"
    last = ""
    for attempt in range(2):
        try:
            p = run([
                "git", "-C", str(REPO_ROOT), "-c", "http.version=HTTP/1.1",
                "fetch", "origin",
            ], timeout=35, env=env)
            if p.returncode == 0:
                return True, ""
            last = (p.stderr or p.stdout).strip()
        except Exception as exc:  # noqa: BLE001
            last = str(exc)
        if attempt == 0:
            time.sleep(2)
    return False, last[:300]


def git_out(args: list[str], cwd: Path | None = None) -> str | None:
    try:
        p = run(["git", *args], cwd=cwd, timeout=60)
        return p.stdout.strip() if p.returncode == 0 else None
    except Exception:  # noqa: BLE001
        return None


def commit_exists(sha: str | None) -> bool:
    if not sha:
        return False
    try:
        p = run(["git", "-C", str(REPO_ROOT), "cat-file", "-e", f"{sha}^{{commit}}"], timeout=30)
        return p.returncode == 0
    except Exception:  # noqa: BLE001
        return False


def parse_version(worktree: Path) -> tuple[str, str]:
    with open(worktree / "XiaoteBox/Resources/Info.plist", "rb") as f:
        info = plistlib.load(f)
    return str(info.get("CFBundleShortVersionString", "")), str(info.get("CFBundleVersion", ""))


def release_target_sha(rel: dict, tag: str) -> str | None:
    target = rel.get("target_commitish")
    if isinstance(target, str) and SHA_RE.match(target):
        return target
    if tag:
        out = git_out(["-C", str(REPO_ROOT), "rev-parse", f"{tag}^{{commit}}"])
        if out and SHA_RE.match(out):
            return out
    return None


def check_pr_checks(api: ApiClient, pr: dict, errors: list[str]) -> list[str]:
    sha = ((pr.get("head") or {}).get("sha") or "")
    if not sha:
        return []
    try:
        data = api.get(f"/repos/{OWNER}/{REPO}/commits/{sha}/check-runs?per_page=100")
    except Exception as exc:  # noqa: BLE001
        errors.append(f"PR #{pr.get('number')} check-runs: {exc}")
        return []
    checks = data.get("check_runs", []) if isinstance(data, dict) else []
    bad = []
    for c in checks:
        if c.get("status") != "completed":
            continue
        if c.get("conclusion") not in ("success", "neutral", "skipped"):
            bad.append(f"{c.get('name')}={c.get('conclusion')}")
    return bad


def cancel_reason(api: ApiClient, run_id: int) -> str:
    try:
        jobs = api.get(f"/repos/{OWNER}/{REPO}/actions/runs/{run_id}/jobs")
    except Exception:  # noqa: BLE001
        return "未知原因"
    for job in jobs.get("jobs", []) if isinstance(jobs, dict) else []:
        try:
            anns = api.get(f"/repos/{OWNER}/{REPO}/check-runs/{job['id']}/annotations")
        except Exception:  # noqa: BLE001
            continue
        for a in anns if isinstance(anns, list) else []:
            msg = a.get("message", "")
            if "not acquired by Runner" in msg:
                return "runner 容量不足未分配"
            if "cancel" in msg.lower() or "取消" in msg:
                return "人为或系统取消"
    return "未知原因"


def snapshot_issue(i: dict) -> dict:
    return {
        "title": i.get("title", ""),
        "labels": sorted(x.get("name", "") for x in i.get("labels", [])),
        "author": (i.get("user") or {}).get("login", ""),
        "url": i.get("html_url", ""),
        "updated_at": i.get("updated_at", ""),
    }


def snapshot_pr(p: dict) -> dict:
    return {
        "title": p.get("title", ""),
        "labels": sorted(x.get("name", "") for x in p.get("labels", [])),
        "author": (p.get("user") or {}).get("login", ""),
        "draft": bool(p.get("draft")),
        "url": p.get("html_url", ""),
        "updated_at": p.get("updated_at", ""),
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--state", default=str(DEFAULT_STATE))
    args = ap.parse_args(argv)
    state_path = Path(args.state)
    api = ApiClient()
    now = iso_now()

    api_errors: list[str] = []
    check_errors: list[str] = []
    anomalies: list[str] = []
    changes: list[str] = []
    notes: list[str] = []

    # ── Git / clean worktree ────────────────────────────────────────────
    fetch_ok, fetch_err = fetch_origin()
    local_main = git_out(["-C", str(REPO_ROOT), "rev-parse", "main"]) or ""
    remote_main = git_out(["-C", str(REPO_ROOT), "rev-parse", "origin/main"]) if fetch_ok else None

    # 读取 API（独立兜底：fetch 失败时用 branch main 校验远程 SHA）
    def api_get(path: str, label: str):
        try:
            return api.get(path)
        except Exception as exc:  # noqa: BLE001
            api_errors.append(f"{label}: {exc}")
            return None

    if fetch_ok and remote_main:
        api_main = None
    else:
        branch = api_get(f"/repos/{OWNER}/{REPO}/branches/{DEFAULT_BRANCH}", "branch main")
        api_main = ((branch or {}).get("commit") or {}).get("sha") if isinstance(branch, dict) else None
        remote_main = api_main or remote_main
        if fetch_ok is False:
            notes.append(f"git fetch 失败，已用 API 校验 main SHA（{fetch_err}）")

    issues_raw = api_get(f"/repos/{OWNER}/{REPO}/issues?state=open&per_page=100", "issues")
    pulls_raw = api_get(f"/repos/{OWNER}/{REPO}/pulls?state=open&per_page=100", "pulls")
    runs_raw = api_get(f"/repos/{OWNER}/{REPO}/actions/runs?per_page=60", "actions/runs")
    release_raw = api_get(f"/repos/{OWNER}/{REPO}/releases/latest", "release latest")

    issues: dict[str, dict] = {}
    if isinstance(issues_raw, list):
        for i in issues_raw:
            if "pull_request" not in i:
                issues[str(i["number"])] = snapshot_issue(i)
    pulls: dict[str, dict] = {}
    pull_objects: list[dict] = []
    if isinstance(pulls_raw, list):
        for p in pulls_raw:
            pulls[str(p["number"])] = snapshot_pr(p)
            pull_objects.append(p)

    if local_main and remote_main and local_main != remote_main:
        notes.append(f"本地 main {short(local_main)} 与 origin/main {short(remote_main)} 不一致")

    dirty = git_out(["-C", str(REPO_ROOT), "status", "--porcelain"])
    if dirty:
        notes.append(f"本地工作区有 {len(dirty.splitlines())} 个未提交改动（巡检未触碰）")

    # ── Version / firmware checks on a clean worktree ───────────────────
    version_text = "未读取"
    version_ok = False
    firmware_ok = False
    worktree_parent = None
    try:
        target = remote_main or local_main
        if not target:
            check_errors.append("无法确定 main 提交，跳过了版本/固件检查")
        else:
            if not commit_exists(target):
                check_errors.append(f"本地缺少 main 提交 {short(target)}，无法运行版本/固件检查")
            else:
                worktree_parent = Path(tempfile.mkdtemp(prefix="xtbox-inspect-"))
                wt = worktree_parent / "repo"
                add = run(["git", "-C", str(REPO_ROOT), "worktree", "add", "--detach", str(wt), target])
                if add.returncode != 0:
                    check_errors.append(f"创建临时 worktree 失败：{(add.stderr or add.stdout).strip()[:200]}")
                else:
                    try:
                        pv = run(["bash", "scripts/bump-version.sh", "--check"], cwd=wt, timeout=60)
                        version_ok = pv.returncode == 0
                        if not version_ok:
                            anomalies.append("版本号三处不一致：`scripts/bump-version.sh --check` 失败")
                        short_ver, build = parse_version(wt)
                        version_text = f"{short_ver} ({build})"
                        pf = run([sys.executable, "tools/check_bundled_firmware.py"], cwd=wt, timeout=120)
                        firmware_ok = pf.returncode == 0
                        if not firmware_ok:
                            anomalies.append("内置固件校验失败：`tools/check_bundled_firmware.py` 未通过")
                    except Exception as exc:  # noqa: BLE001
                        check_errors.append(f"版本/固件检查异常：{exc}")
                    finally:
                        run(["git", "-C", str(REPO_ROOT), "worktree", "remove", "--force", str(wt)], timeout=60)
                        run(["git", "-C", str(REPO_ROOT), "worktree", "prune"], timeout=30)
    finally:
        if worktree_parent:
            shutil.rmtree(worktree_parent, ignore_errors=True)

    # ── Release invariants ──────────────────────────────────────────────
    release = release_raw if isinstance(release_raw, dict) else {}
    rel_tag = release.get("tag_name") or ""
    rel_target = release_target_sha(release, rel_tag)
    rel_assets = release.get("assets") if isinstance(release.get("assets"), list) else []
    asset = next((a for a in rel_assets if a.get("name") == EXPECTED_ASSET), None)
    rel_ok = True
    if not release:
        rel_ok = False
        anomalies.append("最新 Release 读取失败或不存在")
    else:
        if asset is None:
            rel_ok = False
            anomalies.append(f"最新 Release `{rel_tag}` 缺少资产 `{EXPECTED_ASSET}`")
        else:
            if int(asset.get("size") or 0) <= 0 or asset.get("state") != "uploaded":
                rel_ok = False
                anomalies.append(f"Release 资产异常：`{EXPECTED_ASSET}` size={asset.get('size')} state={asset.get('state')}")
            if not (asset.get("digest") or "").lower().startswith("sha256:"):
                anomalies.append(f"Release 资产缺少 SHA-256 digest：`{EXPECTED_ASSET}`")
        if rel_tag and version_ok:
            m = re.match(r"^(\d+\.\d+)\s*\((\d+)\)$", version_text)
            if m:
                short_ver, build = m.group(1), m.group(2)
                expected = f"v{short_ver}.{build}"
                if not (rel_tag == expected or rel_tag.startswith(expected + ".")):
                    rel_ok = False
                    anomalies.append(f"最新 Release `{rel_tag}` 与版本 `{version_text}` 不对应（预期 `{expected}`）")

    if rel_target and remote_main and rel_target != remote_main:
        if commit_exists(rel_target) and commit_exists(remote_main):
            ahead = git_out(["-C", str(REPO_ROOT), "rev-list", "--count", f"{rel_target}..{remote_main}"])
            if ahead and ahead.isdigit() and int(ahead) > 0:
                notes.append(f"main 领先最新 Release `{rel_tag}` {ahead} 个提交（{short(rel_target)} → {short(remote_main)}）")
        else:
            notes.append(f"main {short(remote_main)} 与最新 Release `{rel_tag}` 目标 {short(rel_target)} 不同")

    # ── Open PR checks ──────────────────────────────────────────────────
    if pull_objects:
        for p in pull_objects:
            bad = check_pr_checks(api, p, api_errors)
            if bad:
                anomalies.append(
                    f"open PR #{p.get('number')} check-runs 未通过：{', '.join(bad)}（{p.get('html_url','')}）"
                )

    # ── Actions: latest per workflow name + event ───────────────────────
    runs = runs_raw.get("workflow_runs", []) if isinstance(runs_raw, dict) else []
    groups: dict[tuple[str, str], list[dict]] = {}
    for r in runs:
        name = str(r.get("name", ""))
        path = str(r.get("path", ""))
        if name.startswith(IGNORED_WORKFLOW_PREFIXES) or path.endswith("pages-build-deployment"):
            continue
        # Dependabot 的 dynamic run 名称带唯一编号，按工作流归一，避免状态键不断膨胀。
        if path.endswith("dependabot-updates"):
            name = "Dependabot Updates"
        groups.setdefault((name, str(r.get("event", ""))), []).append(r)

    ci_latest: dict[str, dict] = {}
    for (name, event), rs in sorted(groups.items()):
        rs.sort(key=lambda r: (str(r.get("created_at", "")), int(r.get("id", 0))), reverse=True)
        latest = rs[0]
        key = f"{name}|{event}"
        conclusion = latest.get("conclusion") or latest.get("status") or ""
        ci_latest[key] = {
            "conclusion": conclusion,
            "head_sha": latest.get("head_sha", ""),
            "run_id": latest.get("id"),
            "url": latest.get("html_url", ""),
        }
        if conclusion in FAIL_CONCLUSIONS:
            reason = ""
            if conclusion == "cancelled":
                reason = f"（{cancel_reason(api, int(latest.get('id', 0)))}）"
            anomalies.append(
                f"CI 最新状态异常：`{name}` ({event}) = {conclusion}{reason}，"
                f"head `{short(latest.get('head_sha'))}`：{latest.get('html_url','')}"
            )
        elif conclusion in ACTIVE_STATUSES:
            notes.append(
                f"CI 进行中：`{name}` ({event}) = {conclusion}，"
                f"head `{short(latest.get('head_sha'))}`：{latest.get('html_url','')}"
            )

    # ── State compare ───────────────────────────────────────────────────
    prev = None
    state_note = ""
    if state_path.exists():
        try:
            prev = json.loads(state_path.read_text(encoding="utf-8"))
            if not isinstance(prev, dict):
                prev = None
        except Exception:  # noqa: BLE001
            prev = None
            state_note = "巡检状态文件损坏，已重新建立基线"
    first_run = prev is None

    if prev:
        prev_issues = prev.get("open_issues", {}) or {}
        for num, item in issues.items():
            if num not in prev_issues:
                changes.append(f"新 open issue #{num}：{item['title']}（{', '.join(item['labels']) or '无标签'}）{item['url']}")
            elif prev_issues[num].get("title") != item["title"] or prev_issues[num].get("labels") != item["labels"]:
                changes.append(f"issue #{num} 状态变化：{item['title']}（{', '.join(item['labels']) or '无标签'}）{item['url']}")
        for num in prev_issues:
            if num not in issues:
                changes.append(f"issue #{num} 已关闭或不在 open 列表：{prev_issues[num].get('url','')}")

        prev_prs = prev.get("open_prs", {}) or {}
        for num, item in pulls.items():
            if num not in prev_prs:
                changes.append(f"新 open PR #{num}：{item['title']}（{item['author']}）{item['url']}")
            elif prev_prs[num].get("title") != item["title"] or prev_prs[num].get("labels") != item["labels"]:
                changes.append(f"PR #{num} 状态变化：{item['title']} {item['url']}")
        for num in prev_prs:
            if num not in pulls:
                changes.append(f"PR #{num} 已关闭或合并：{prev_prs[num].get('url','')}")

        if prev.get("main_sha") and remote_main and prev.get("main_sha") != remote_main:
            changes.append(f"main 更新：`{short(prev.get('main_sha'))}` → `{short(remote_main)}`")

        prev_rel = prev.get("release", {}) or {}
        if rel_tag and prev_rel.get("tag") and prev_rel.get("tag") != rel_tag:
            changes.append(f"最新 Release 更新：`{prev_rel.get('tag')}` → `{rel_tag}`")

        prev_ci = prev.get("ci_latest", {}) or {}
        for key, cur in ci_latest.items():
            old = prev_ci.get(key, {})
            old_c = old.get("conclusion")
            cur_c = cur.get("conclusion")
            if old_c and old_c != cur_c:
                if cur_c == "success":
                    changes.append(f"CI 恢复：`{key}` {old_c} → success：{cur.get('url','')}")
                elif cur_c in FAIL_CONCLUSIONS:
                    pass  # 已作为当前 anomaly 报告
                else:
                    changes.append(f"CI 状态变化：`{key}` {old_c} → {cur_c}")

    # ── Write state only when all required checks completed ─────────────
    all_errors = api_errors + check_errors
    state_snapshot = {
        "schema": 1,
        "updated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "main_sha": remote_main or "",
        "local_main_sha": local_main,
        "version": version_text,
        "open_issues": issues,
        "open_prs": pulls,
        "release": {
            "tag": rel_tag,
            "target_sha": rel_target or "",
            "asset_name": asset.get("name") if asset else "",
            "asset_size": asset.get("size") if asset else None,
            "asset_digest": asset.get("digest") if asset else None,
        },
        "ci_latest": ci_latest,
    }
    state_written = False
    if not all_errors:
        try:
            state_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = state_path.with_suffix(state_path.suffix + ".tmp")
            tmp.write_text(json.dumps(state_snapshot, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            os.replace(tmp, state_path)
            state_written = True
        except Exception as exc:  # noqa: BLE001
            check_errors.append(f"状态写入失败：{exc}")
            all_errors = api_errors + check_errors

    # ── Output ──────────────────────────────────────────────────────────
    if state_written and first_run:
        notes.insert(0, "已建立巡检基线")
    if state_written and state_note:
        notes.insert(0, state_note)
    if all_errors:
        anomalies.insert(0, "部分检查未完成：" + "；".join(all_errors))

    if not anomalies and not changes:
        line = f"✅ 巡检正常（{now}）：main {short(remote_main or local_main)}，无新 issue/PR，CI 无异常"
        if notes:
            line += "；" + "；".join(notes[:4])
        print(line)
        return 0

    lines = [f"**巡检时间：{now}**", ""]
    for item in anomalies:
        lines.append(f"- ❌ {item}")
    for item in changes:
        lines.append(f"- • {item}")
    for item in notes:
        lines.append(f"- 提示：{item}")
    if anomalies:
        lines.append("")
        lines.append("建议：先看上面链接的失败 run / Release 资产 / 版本校验输出，处理后重跑巡检。")
    print("\n".join(lines))
    return 0


if __name__ == "__main__":
    sys.exit(main())
