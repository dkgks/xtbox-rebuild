#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""发布 Xiaote Box 正式 GitHub Release（tag + release + IPA asset）。

为什么要有这个脚本
------------------
GitHub Actions 的 artifact 只保留 30 天，过期就消失；Release asset 是永久的。
本脚本把已经过完整回归验证的未签名 IPA 从本地交付目录挂到 Release 上，
让「下载即用」有稳定地址。

设计约束
--------
* 只用 Python 标准库（urllib），不装 requests，Mac / Linux 通用。
* token 只从环境变量 GH_TOKEN 读取，不写死、不落盘、不打印（打印时一律打码）。
* 默认 dry-run：只打印将要做的四步，不发任何网络请求；真跑必须显式 --apply。
* 完全幂等：tag / release / asset 只要在远端已存在且与本地预期一致，就跳过，
  重复执行不会报错、不会产生重复 asset（GitHub 同名 asset 会 422）。

用法
----
    # 自验（不发请求）
    python3 scripts/publish-release.py --dry-run

    # 真跑（需要 GH_TOKEN 在环境里；本机 bash 没有 token 时用宿主转发工具）
    GH_TOKEN=... python3 scripts/publish-release.py --apply

退出码：0 成功或已存在（幂等）；1 校验失败 / 远端状态冲突；2 参数或环境错误。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

# ---------------------------------------------------------------- 发布参数

OWNER = "yige5d"
REPO = "XTBox-refresh"
TAG = "v2.0.31"
TAG_MESSAGE = "Xiaote Box 2.0 (31) — 已验证未签名 IPA"
# tag 指向「产生这个 IPA 的那次构建」的 head_sha，而不是当前 main 的 head。
# main 之后的提交只改了文档（账号链接），不影响二进制。
TARGET_SHA = "f2f14d019df5bb6cde27c5a496e297a2de5b1572"

ASSET_NAME = "XiaoteBox-2.0-unsigned.ipa"

# 交付目录在工作区里的相对位置。`02-交付/` 不进 Git（1.1 MB 二进制 + 交付产物），
# 所以 clone 出来永远没有它，必须用 --ipa 指到本地交付目录，脚本不做静默降级。
_DELIVERY_TAIL = ("02-交付", "XiaoteBox-delivery")
_IPA_NAME = "XiaoteBox-2.0-unsigned.ipa"


def _locate_ipa() -> tuple[str, list[str]]:
    """从脚本目录逐级向上找交付 IPA。

    本仓库有两种合法布局，硬编码固定层数只会在其中一种下失效：
      * 深布局（本地工作区）：<工作区根>/01-工程/XiaoteBox/scripts/ → 向上 4 层到工作区根
      * 浅布局（GitHub clone）：<仓库根>/scripts/                   → 向上 2 层到仓库根

    批次目录名带 run id（`main-full-<run>-a<n>`）且每轮都变，所以不硬编码批次：
    遍历交付根下所有批次，取 mtime 最新的那个 `XiaoteBox-2.0-unsigned.ipa`。
    找到的是「最新的包」，不等于「当前 tag 要的包」——大小/SHA-256 校验负责兜底。
    """
    here = os.path.dirname(os.path.abspath(__file__))
    searched: list[str] = []
    cur = here
    for _ in range(8):
        delivery = os.path.join(cur, *_DELIVERY_TAIL)
        searched.append(delivery)
        if os.path.isdir(delivery):
            cands = [
                os.path.join(delivery, batch, _IPA_NAME)
                for batch in sorted(os.listdir(delivery))
            ]
            cands = [c for c in cands if os.path.isfile(c)]
            if cands:
                cands.sort(key=os.path.getmtime, reverse=True)
                return cands[0], searched
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    return os.path.join(here, *_DELIVERY_TAIL, "<批次>", _IPA_NAME), searched


# 默认路径自动定位，允许用 --ipa 覆盖。
DEFAULT_IPA, _IPA_SEARCHED = _locate_ipa()

# 每个正式 Release 对应一个已交付的包。这些是交付事实：任何一项与本地文件不符就中止，
# 避免把 A 版的包挂到 B 版的 tag 上。新增 Release 时在这里加一行。
PACKAGES = {
    "v2.0.26": {
        "size": 1_160_007,
        "sha256": "e4247f74ea369220ccca7027f359f04d7856dc456ad6b846c89b0e9e187b4705",
        "sha": "a5e3d324c2ee22d5a1d7fa5a9e8600e580a02a5c",
        "run": 48_939_045_097,
        "name": "Xiaote Box 2.0 (26) — 未签名 IPA",
    },
    "v2.0.26.1": {
        "size": 1_291_180,
        "sha256": "035d8e707b6b2baeb03029a5e8235e7afc233195975e5dd255b954a5d5733bd1",
        "sha": "cde4a803fd41bb4b84fa37f2d9be675777a2ffa7",
        "run": 48_990_736_330,
        "name": "Xiaote Box 2.0 (26) — 未签名 IPA（r2）",
    },
    "v2.0.26.2": {
        "size": 1_299_264,
        "sha256": "93bb32694c36df65cbbec89b701afe1f57a7c3bc112e157a5394a15431829600",
        "sha": "42cfac7add93f3ff8640f904b82922b996ebeedc",
        "run": 49_489_757_377,
        "name": "Xiaote Box 2.0 (26) — 未签名 IPA（r3）",
    },
    "v2.0.26.3": {
        "size": 1_283_794,
        "sha256": "5a705c63d07f0b105d3c8e0bf6f02e688da08261f7f024e09b47614aac20ee60",
        "sha": "ccb59e812631aabf80e042eb887a91c318bd8e93",
        "run": 50_449_897_148,
        "name": "Xiaote Box 2.0 (26) — 未签名 IPA（r4）",
    },
    "v2.0.27": {
        "size": 1_448_783,
        "sha256": "3894d27ca961693022c3b8adf34549ae41cf21449bb1161048a198a61225bec3",
        "sha": "3a651c06df6b6ddc1198d816c0ec266ef4ff7b62",
        "run": 50_829_885_435,
        "name": "Xiaote Box 2.0 (27) — 未签名 IPA",
    },
    "v2.0.28": {
        "size": 1_469_569,
        "sha256": "5dae412368083514c046eedddcfd2c6d42684cd49ba558d62d9e6c52c2e5e6e1",
        "sha": "e0787951221ae068f7f173be0eb4854e597fe07a",
        "run": 51_237_048_666,
        "name": "Xiaote Box 2.0 (28) — 未签名 IPA",
    },
    "v2.0.29": {
        "size": 1_518_596,
        "sha256": "cd200fc57c89edd771027aa0417c299cd5bc8755f16b29a599ebb43e7d74b0de",
        "sha": "822eb57e76635e7ef61aee16b24c006af5d67c4c",
        "run": 51_640_709_338,
        "name": "Xiaote Box 2.0 (29) — 未签名 IPA",
    },
    "v2.0.30": {
        "size": 1_512_263,
        "sha256": "0d2ab5b324086bb1eca976725fc26b3ac1f600af21866f944e6c241175edefc1",
        "sha": "7f232778eb287652e4387e5e07f3bc9868596aa0",
        "run": 52_446_288_315,
        "name": "Xiaote Box 2.0 (30) — 未签名 IPA",
    },
    "v2.0.31": {
        "size": 9_176_117,
        "sha256": "7ade3a2ec8aedd67c688e67371fb857289741502403c2e44538afee3167d0150",
        "sha": "f2f14d019df5bb6cde27c5a496e297a2de5b1572",
        "run": 52_787_156_434,
        "name": "Xiaote Box 2.0 (31) — 未签名 IPA",
    },
}
_DEFAULT_PKG = PACKAGES["v2.0.31"]

EXPECTED_SIZE = _DEFAULT_PKG["size"]
EXPECTED_SHA256 = _DEFAULT_PKG["sha256"]
RELEASE_NAME = _DEFAULT_PKG["name"]

RELEASE_BODY = """\
Xiaote Box **2.0 (26)** 第一个正式 Release。附件是**未签名 IPA**，来自一次完整回归全部通过的构建。

## 产物

| 项 | 值 |
| --- | --- |
| 文件 | `XiaoteBox-2.0-unsigned.ipa` |
| 大小 | **1,160,007 B**（约 1.11 MB） |
| SHA-256 | `e4247f74ea369220ccca7027f359f04d7856dc456ad6b846c89b0e9e187b4705` |
| Bundle ID | `cn.yige5d.xt` |
| 版本 | `CFBundleShortVersionString` = `2.0`，`CFBundleVersion` = `26` |
| 显示名 | Xiaote Box 2.0 |
| 最低系统 | iOS / iPadOS 15.0 |
| 架构 | arm64（`UIDeviceFamily` = [1, 2]，iPhone + iPad） |
| 签名 | **未签名**（需自行签名安装） |
| 内置固件 | **11 个，合计 598,820 B** |

## 构建来源

| 项 | 值 |
| --- | --- |
| 工作流 | `Build unsigned IPA`（`workflow_dispatch`，`build_mode=full`） |
| Run | [48939045097](https://github.com/yige5d/XTBox-refresh/actions/runs/48939045097) — success |
| head_sha | `a5e3d324c2ee22d5a1d7fa5a9e8600e580a02a5c` |
| 构建耗时 | **1741 s = 29 分 01 秒**（云端，macos-15-intel） |
| Runner | GitHub Actions `macos-15-intel` |

回归共 8 组、全部通过：开关同步（36 744 断言）、开关规则（353 860 断言）、V3 固件、操作反馈、
OTA（13 场景）、自动刷写清理、BLE 回包路由、日志摘要。模拟器 UI 回归覆盖默认 / XXXL / AX3 /
本机文件删除四套布局，截图证据留在该次 Actions run 的 artifact 中。

## 安装（未签名，需自己签）

本 IPA 不含任何签名，直接拖进设备是装不上的，必须由你用自己的证书或工具重签：

- **TrollStore**（iOS 14.0–17.x，受支持版本）：把 IPA 传到设备后用 TrollStore 打开安装，无需证书。
- **Sideloadly / AltStore / Xcode**：用你自己的 Apple ID 或开发者证书重签后安装；
  AltStore 类方案需要每 7 天续签（免费 Apple ID）。

签名后 App 的 Bundle ID 与你证书的 profile 必须匹配，否则安装会失败。

## 未覆盖项（本版明确未验证）

- **真机签名安装与首次启动**：本包在云端只做编译打包，未在真机上签名安装运行。
- **真机 BLE 连接与真实 OTA 刷写**：BLE 编解码、队列与路由有单元回归覆盖，
  但没有接真实硬件跑过连接、断连重连与刷后设备状态。
- **真机分享面板**：本轮已移除分享导入路径，系统分享面板未在真机验证。
- **iOS / iPadOS 27 及更高版本**：未测试，不保证可用。

## 边界声明

本项目仅用于**自有设备**的调试与固件管理。请只在你拥有或已获明确授权的设备上使用；
因误刷、错刷、断电或固件与本机型号不匹配造成的设备异常，由使用者自行承担。
刷写前请确认设备型号与固件匹配，并保留原始固件备份。

App 源码按 MIT 授权，可自由使用、修改、分发。**内置的 11 个固件不随 MIT 授权**：
仅限你在自有设备上使用，不得再分发（不得上传到其他仓库、网盘、论坛、聚合站、聊天群，
不得打包进其他 App / IPA / 固件包对外发布），不得商业使用。完整条款见仓库根目录 `LICENSE`。
"""

API_VERSION = "2022-11-28"
UA = "xtbox-release-publisher/1.0"


# ---------------------------------------------------------------- 基础设施

class PublishError(Exception):
    """可预期的失败：打印人话后以非零码退出。"""


def log(msg: str) -> None:
    print(msg, flush=True)


def mask(secret: str | None) -> str:
    if not secret:
        return "<unset>"
    if len(secret) <= 8:
        return "*" * len(secret)
    return f"{secret[:4]}{'*' * 8}{secret[-4:]}"


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


class GitHub:
    """极薄的 REST 客户端：只做本脚本需要的 GET / POST。"""

    def __init__(self, token: str, api_base: str = "https://api.github.com") -> None:
        self._token = token
        self.api_base = api_base.rstrip("/")

    def _headers(self, extra: dict | None = None) -> dict:
        h = {
            "Authorization": f"Bearer {self._token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": API_VERSION,
            "User-Agent": UA,
        }
        if extra:
            h.update(extra)
        return h

    def request(self, method: str, url: str, body: bytes | None = None,
                content_type: str | None = None, allow_404: bool = False):
        """返回 (status, 解析后的 json 或 None)。404 且 allow_404 时返回 (404, None)。"""
        if not url.startswith("http"):
            url = self.api_base + url
        extra = {}
        if content_type:
            extra["Content-Type"] = content_type
        req = urllib.request.Request(url, data=body, method=method,
                                     headers=self._headers(extra))
        try:
            with urllib.request.urlopen(req, timeout=180) as resp:
                raw = resp.read()
                status = resp.status
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", "replace")[:800]
            if exc.code == 404 and allow_404:
                return 404, None
            raise PublishError(
                f"{method} {url} -> HTTP {exc.code}: {detail}"
            ) from None
        except urllib.error.URLError as exc:
            raise PublishError(f"{method} {url} -> 网络错误: {exc.reason}") from None
        if not raw:
            return status, None
        try:
            return status, json.loads(raw.decode("utf-8"))
        except json.JSONDecodeError:
            return status, None

    def get(self, url: str, allow_404: bool = False):
        return self.request("GET", url, allow_404=allow_404)

    def post(self, url: str, payload: dict | None = None,
             raw: bytes | None = None, content_type: str | None = None):
        if raw is not None:
            body = raw
        elif payload is not None:
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            content_type = content_type or "application/json"
        else:
            body = b""
            content_type = content_type or "application/json"
        return self.request("POST", url, body=body, content_type=content_type)

    def patch(self, url: str, payload: dict):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        return self.request("PATCH", url, body=body, content_type="application/json")


# ---------------------------------------------------------------- 四个步骤
# 每一步都返回一个 dict 描述结果，便于 dry-run 与 apply 共用同一套打印。

def step_tag(gh: GitHub | None, dry_run: bool) -> dict:
    """GET 校验 tag；不存在则 POST 创建 git ref。"""
    ref_path = f"/repos/{OWNER}/{REPO}/git/ref/tags/{TAG}"
    log(f"[1/4] tag  {TAG} -> {TARGET_SHA[:12]}")
    if dry_run:
        log(f"      GET  https://api.github.com{ref_path}")
        log(f"      POST /repos/{OWNER}/{REPO}/git/refs"
            f"  {{\"ref\": \"refs/tags/{TAG}\", \"sha\": \"{TARGET_SHA}\"}}")
        log("      已存在且指向同一 commit → 跳过；指向别的 commit → 报错退出")
        return {"state": "planned", "sha": TARGET_SHA, "url": f"https://github.com/{OWNER}/{REPO}/releases/tag/{TAG}"}

    status, data = gh.get(ref_path, allow_404=True)
    if status == 200 and isinstance(data, dict):
        actual = (data.get("object") or {}).get("sha", "")
        if actual == TARGET_SHA:
            log(f"      已存在，指向 {actual[:12]} → 跳过创建")
            return {"state": "exists", "sha": actual}
        raise PublishError(
            f"tag {TAG} 已存在但指向 {actual}，与本脚本预期的 {TARGET_SHA} 不同。\n"
            f"       请人工确认：要么删除远端 tag（git push --delete origin {TAG}），"
            f"要么用 --tag 指定别的 tag 名。本脚本不擅自移动已有 tag。"
        )

    _, created = gh.post(
        f"/repos/{OWNER}/{REPO}/git/refs",
        {"ref": f"refs/tags/{TAG}", "sha": TARGET_SHA},
    )
    sha = ((created or {}).get("object") or {}).get("sha", TARGET_SHA)
    log(f"      已创建，ref 指向 {sha[:12]}")
    return {"state": "created", "sha": sha}


def step_release(gh: GitHub | None, dry_run: bool) -> dict:
    """GET by tag；不存在则 POST 创建 release。返回 release id / upload_url / html_url。"""
    by_tag = f"/repos/{OWNER}/{REPO}/releases/tags/{TAG}"
    log(f"[2/4] release  name={RELEASE_NAME!r}  tag={TAG}")
    if dry_run:
        log(f"      GET  https://api.github.com{by_tag}")
        log(f"      POST /repos/{OWNER}/{REPO}/releases"
            f"  (tag_name={TAG}, draft=false, prerelease=false, body={len(RELEASE_BODY)} 字符)")
        log(f"      已存在 → 复用其 id 与 upload_url；不覆盖正文")
        return {"state": "planned", "id": None, "upload_url": None, "html_url": None}

    status, data = gh.get(by_tag, allow_404=True)
    if status == 200 and isinstance(data, dict):
        log(f"      已存在（id={data.get('id')}）→ 跳过创建，复用：{data.get('html_url')}")
        return {
            "state": "exists",
            "id": data.get("id"),
            "upload_url": data.get("upload_url"),
            "html_url": data.get("html_url"),
            "body": data.get("body") or "",
        }

    payload = {
        "tag_name": TAG,
        "target_commitish": TARGET_SHA,
        "name": RELEASE_NAME,
        "body": RELEASE_BODY,
        "draft": False,
        "prerelease": False,
    }
    _, created = gh.post(f"/repos/{OWNER}/{REPO}/releases", payload)
    if not isinstance(created, dict) or not created.get("id"):
        raise PublishError("创建 release 的响应里没有 id，远端状态未知，请到网页确认")
    log(f"      已创建（id={created['id']}）：{created.get('html_url')}")
    return {
        "state": "created",
        "id": created["id"],
        "upload_url": created.get("upload_url"),
        "html_url": created.get("html_url"),
        "body": created.get("body") or RELEASE_BODY,
    }


def step_update_body(gh: GitHub | None, dry_run: bool, release: dict,
                     update_body: bool) -> dict:
    """--update-body：仅当远端正文与本地 RELEASE_BODY 不同时 PATCH 覆盖正文。

    不加 --update-body 时整步跳过，行为与旧版完全一致（已存在就只复用，不碰正文）。
    """
    if not update_body:
        return {"state": "not-requested"}

    log(f"[2b/4] 正文  --update-body：本地 RELEASE_BODY = {len(RELEASE_BODY)} 字符")
    if dry_run:
        log(f"      GET   /repos/{OWNER}/{REPO}/releases/tags/{TAG}  → 读远端当前正文长度 N")
        log(f"      PATCH /repos/{OWNER}/{REPO}/releases/<id>  {{body: <本地 {len(RELEASE_BODY)} 字符>}}")
        log(f"      PATCH 将把正文从 N 字符更新为 {len(RELEASE_BODY)} 字符"
            f"（N 需 --apply 才能读取；dry-run 不发请求）")
        log("      逐字符相同 → 打印「正文已是最新，跳过」，不发 PATCH")
        return {"state": "planned", "length": len(RELEASE_BODY)}

    release_id = release.get("id")
    if not release_id:
        raise PublishError("release id 缺失，无法更新正文")
    remote_body = release.get("body") or ""
    if remote_body == RELEASE_BODY:
        log(f"      正文已是最新，跳过（远端 {len(remote_body)} 字符与本地逐字符一致，未发送 PATCH）")
        return {"state": "current", "length": len(remote_body)}

    log(f"      PATCH 将把正文从 {len(remote_body)} 字符更新为 {len(RELEASE_BODY)} 字符")
    _, updated = gh.patch(f"/repos/{OWNER}/{REPO}/releases/{release_id}",
                          {"body": RELEASE_BODY})
    if not isinstance(updated, dict):
        raise PublishError("PATCH 正文后响应非 JSON，请到网页确认")
    new_len = len(updated.get("body") or "")
    if new_len != len(RELEASE_BODY):
        raise PublishError(f"PATCH 后远端正文 {new_len} 字符 ≠ 本地 {len(RELEASE_BODY)} 字符")
    log(f"      已更新，远端正文现为 {new_len} 字符")
    return {"state": "updated", "length": new_len}


def upload_endpoint(upload_url: str) -> str:
    """把 upload_url 里的 {?name,label} URI 模板删掉，换成普通查询串。"""
    base = upload_url.split("{", 1)[0]
    if "?" in base:
        base = base.split("?", 1)[0]
    return f"{base}?name={urllib.parse.quote(ASSET_NAME)}"


def normalize_digest(value) -> str | None:
    """把 API 的 `sha256:abc…` 归一成裸小写十六进制；不认识的格式返回 None。

    `None` 的含义是「这条信息不可用」，调用方必须回落到下载后本地计算，
    不能把它当成「内容不同」。
    """
    if not isinstance(value, str):
        return None
    text = value.strip().lower()
    if text.startswith("sha256:"):
        text = text[len("sha256:"):]
    return text if re.fullmatch(r"[0-9a-f]{64}", text) else None


class _DropAuthOnCrossHostRedirect(urllib.request.HTTPRedirectHandler):
    """跨主机 3xx 时丢掉 Authorization 头。

    asset 下载会 302 到 objects.githubusercontent.com；带着 Bearer 去请求那边
    会直接 401，所以重定向到别的主机时必须自己把鉴权头摘掉。
    """

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is None:
            return new
        old_host = urllib.parse.urlsplit(req.full_url).netloc
        new_host = urllib.parse.urlsplit(newurl).netloc
        if new_host != old_host:
            new.remove_header("Authorization")
        return new


def remote_asset_sha256(gh: GitHub, asset: dict) -> str:
    """下载远端 asset 并边读边算 SHA-256（不落盘）。

    只在 API 没给 digest 的老 asset 上才会走到这里。
    """
    url = asset.get("url")
    if not url:
        raise PublishError(
            f"asset {asset.get('id')} 既没有 digest 也没有 url，无法校验内容。\n"
            f"       请人工确认要不要删掉旧 asset 后重跑。"
        )
    opener = urllib.request.build_opener(_DropAuthOnCrossHostRedirect())
    req = urllib.request.Request(
        url, headers=gh._headers({"Accept": "application/octet-stream"}))
    h = hashlib.sha256()
    try:
        with opener.open(req, timeout=300) as resp:
            for chunk in iter(lambda: resp.read(1 << 20), b""):
                h.update(chunk)
    except urllib.error.HTTPError as exc:
        raise PublishError(
            f"下载 asset {asset.get('id')} 校验内容失败：HTTP {exc.code}") from None
    except urllib.error.URLError as exc:
        raise PublishError(
            f"下载 asset {asset.get('id')} 校验内容失败：{exc.reason}") from None
    return h.hexdigest()


def classify_existing_asset(asset: dict, size: int, digest: str,
                            fetch_remote_digest) -> str:
    """判定远端同名 asset 与本地 IPA 是否同一份内容。

    大小相同**不等于**内容相同：同一次修复重新出包时体积常常一字不差，
    只看 size 会把「换了内容的包」当成已上传而跳过。所以必须比 SHA-256：
    优先用 API 自带的 digest，没有才下载后本地算。

    `fetch_remote_digest(asset) -> str` 由调用方注入，便于离线自测。
    一致返回 `"identical"`；任何不一致都抛 PublishError 并说明下一步怎么做。
    """
    remote_size = int(asset.get("size", -1))
    if remote_size != size:
        raise PublishError(
            f"同名 asset 已存在但大小是 {remote_size} B，本地是 {size} B。\n"
            f"       请人工确认要不要删掉旧 asset（asset {asset.get('id')}）后重跑。"
        )
    remote_digest = normalize_digest(asset.get("digest"))
    source = "API digest"
    if remote_digest is None:
        remote_digest = normalize_digest(fetch_remote_digest(asset))
        source = "下载后本地计算"
        if remote_digest is None:
            raise PublishError(
                f"asset {asset.get('id')} 的 digest 不可解析（{asset.get('digest')!r}），"
                f"下载后也没算出有效的 SHA-256。\n"
                f"       请人工确认要不要删掉旧 asset 后重跑。"
            )
    if remote_digest != digest:
        raise PublishError(
            f"同名 asset 大小都是 {size} B，但内容不同（{source}）：\n"
            f"       远端 sha256={remote_digest}\n"
            f"       本地 sha256={digest}\n"
            f"       大小相同不能当作同一份包，脚本不会跳过。\n"
            f"       请人工确认要不要删掉旧 asset（asset {asset.get('id')}）后重跑。"
        )
    log(f"      SHA-256 一致（{source}）→ 跳过上传")
    return "identical"


def self_test() -> int:
    """离线自测：只校验同名 asset 的判定逻辑，不发任何网络请求。"""
    size = 1160007
    digest = "a" * 64
    other = "b" * 64
    failures = 0

    def expect(name, fn, want_error_kw: str | None):
        nonlocal failures
        try:
            fn()
        except PublishError as exc:
            if want_error_kw is None:
                log(f"FAIL {name}：预期通过，实际报错：{exc}")
                failures += 1
            elif want_error_kw not in str(exc):
                log(f"FAIL {name}：报错信息缺 {want_error_kw!r}：{exc}")
                failures += 1
            else:
                log(f"ok   {name}")
        else:
            if want_error_kw is None:
                log(f"ok   {name}")
            else:
                log(f"FAIL {name}：预期报错 {want_error_kw!r}，实际通过了")
                failures += 1

    def resolver_free(asset):
        raise AssertionError("有 digest 时不该去下载")

    expect("大小 + digest 都一致 → 跳过",
           lambda: classify_existing_asset(
               {"id": 1, "size": size, "digest": f"sha256:{digest}"},
               size, digest, resolver_free), None)

    expect("大小相同但 digest 不同 → 报错",
           lambda: classify_existing_asset(
               {"id": 2, "size": size, "digest": f"sha256:{other}"},
               size, digest, resolver_free), "内容不同")

    expect("大小不同 → 报错",
           lambda: classify_existing_asset(
               {"id": 3, "size": size + 1, "digest": f"sha256:{digest}"},
               size, digest, resolver_free), "大小是")

    expect("没有 digest，下载后一致 → 跳过",
           lambda: classify_existing_asset(
               {"id": 4, "size": size, "digest": None},
               size, digest, lambda a: digest), None)

    expect("没有 digest，下载后不同 → 报错",
           lambda: classify_existing_asset(
               {"id": 5, "size": size, "digest": None},
               size, digest, lambda a: other), "内容不同")

    expect("digest 是不可解析的算法 → 回落到下载比对",
           lambda: classify_existing_asset(
               {"id": 6, "size": size, "digest": "md5:deadbeef"},
               size, digest, lambda a: digest), None)

    expect("digest 为空串 → 回落到下载比对",
           lambda: classify_existing_asset(
               {"id": 7, "size": size, "digest": ""},
               size, digest, lambda a: digest), None)

    expect("完全缺 digest 字段 → 回落到下载比对",
           lambda: classify_existing_asset(
               {"id": 8, "size": size},
               size, digest, lambda a: digest), None)

    if failures:
        log(f"自测失败 {failures} 项")
        return 1
    log("自测通过：8 项")
    return 0


def step_asset(gh: GitHub | None, dry_run: bool, release: dict,
               ipa_path: str, size: int, digest: str) -> dict:
    """GET 资产列表；同名且 SHA-256 一致则跳过，否则 POST 上传二进制。"""
    log(f"[3/4] asset  {ASSET_NAME}  {size} B  sha256={digest}")
    log(f"[4/4] 上传  POST <upload_url>?name={ASSET_NAME}  "
        f"Content-Type: application/octet-stream")

    if dry_run:
        log(f"      GET  /repos/{OWNER}/{REPO}/releases/<id>/assets  → 判断同名资产是否存在")
        log(f"      上传 {ipa_path}")
        log("      同名且 SHA-256 一致 → 跳过；同名但大小或内容不同 → 报错退出")
        return {"state": "planned", "browser_download_url": None}

    release_id = release.get("id")
    if not release_id:
        raise PublishError("release id 缺失，无法列出资产")
    _, assets = gh.get(f"/repos/{OWNER}/{REPO}/releases/{release_id}/assets")
    for a in assets or []:
        if a.get("name") != ASSET_NAME:
            continue
        classify_existing_asset(a, size, digest,
                                lambda asset: remote_asset_sha256(gh, asset))
        log(f"      已存在 {size} B（id={a.get('id')}）→ 跳过上传")
        return {"state": "exists", "browser_download_url": a.get("browser_download_url")}

    upload_url = release.get("upload_url")
    if not upload_url:
        raise PublishError("release 响应里没有 upload_url")
    with open(ipa_path, "rb") as f:
        blob = f.read()
    _, uploaded = gh.post(upload_endpoint(upload_url), raw=blob,
                          content_type="application/octet-stream")
    if not isinstance(uploaded, dict) or uploaded.get("state") != "uploaded":
        raise PublishError(f"上传后的响应状态异常：{json.dumps(uploaded, ensure_ascii=False)[:400]}")
    log(f"      已上传（id={uploaded.get('id')}，state=uploaded）")
    return {"state": "created", "browser_download_url": uploaded.get("browser_download_url")}


# ---------------------------------------------------------------- 主流程

def check_local_ipa(path: str, skip: bool) -> tuple[int, str]:
    if not os.path.isfile(path):
        hint = f"找不到 IPA：{path}"
        if not skip and os.path.abspath(path) == os.path.abspath(DEFAULT_IPA):
            hint += (
                "\n       已按仓库布局自动搜索过这些目录，都没有交付 IPA："
                + "".join(f"\n         - {d}" for d in _IPA_SEARCHED[:4])
                + "\n       IPA 不进 Git，clone 出来必然没有。请用 --ipa 指到本地交付目录："
                "\n         python3 scripts/publish-release.py --ipa <本地>/XiaoteBox-2.0-unsigned.ipa"
            )
        raise PublishError(hint)
    size = os.path.getsize(path)
    digest = sha256_of(path)
    if not skip:
        problems = []
        if size != EXPECTED_SIZE:
            problems.append(f"大小 {size} B ≠ 预期 {EXPECTED_SIZE} B")
        if digest != EXPECTED_SHA256:
            problems.append(f"SHA-256 {digest} ≠ 预期 {EXPECTED_SHA256}")
        if problems:
            matched = [
                tag for tag, pkg in PACKAGES.items()
                if pkg["size"] == size and pkg["sha256"] == digest
            ]
            hint = ""
            if matched:
                hint = (f"\n       这个包是 {matched[0]} 的交付事实，与当前 tag {TAG} 不符。"
                        f"\n       要发布它请加：--tag {matched[0]}")
            raise PublishError(
                f"本地 IPA 与 {TAG} 记录的交付事实不一致，拒绝发布：\n         "
                + "\n         ".join(problems)
                + hint
                + "\n       确实要发布这个包就加 --skip-integrity-check。"
            )
    return size, digest


# 重建包相对上一个包的实质变化。只写行为差异，不写重构与文档流水。
# 空/缺省表示「只是重打包，行为与上一版一致」。
_CHANGES_SINCE_PREVIOUS = {
    "v2.0.31": """\
**这是 `v2.0.30` 之后的正式版本 `2.0 (31)`，新增离线圆形表盘 UI 固件流程，并简化固件、诊断与开关三个页面。**

| 改动 | 影响 |
| --- | --- |
| 圆形表盘 UI 固件（离线） | 固件升级页底部「圆形表盘」子页：读取当前表盘版本（新/旧协议回退），按 `HUAR`/`HANC` 自动识别华锐 A / 瀚彩 B 或手动选择；内置 2 个表盘 UI 固件，仅支持保存 / 分享 `update.bin` 后手动安装，不通过蓝牙刷写，不联网 |
| 固件升级页简化 | 设备当前固件压缩为一行；「待刷固件」主卡合并固件选择/导入、预检、参数三行；下方保留警告、确认与开始刷写；圆形表盘移入底部子页入口 |
| 设备诊断页简化 | 连接状态与通道合并为顶部一行；「盒子回报」保留 4 行核心字段；「App 本地记录」默认折叠；删除「通信通道」「扩展诊断」卡片 |
| 开关设置页简化 | 删除断开连接时的整卡提示；主页面保留头部卡与基础开关，底部「高级功能」入口进入独立子页（方案选择 + 高级开关）；附加设置去掉重复标签与脚注 |
| 固件校验与文档 | 内置 16 个固件（14 个盒子固件 + 2 个圆形表盘固件，均来自网络公开收集、不随 MIT 授权）；`check_bundled_firmware.py` 与 CI 覆盖表盘固件的长度 / SHA-256 |
""",
    "v2.0.30": """\
**这是 `v2.0.29` 之后的正式版本 `2.0 (30)`，集中修复代码审查发现的问题，并完成 App-only 仓库整理。**

| 改动 | 影响 |
| --- | --- |
| 边缘滑动返回 | 离开详情页时恢复系统手势代理，避免返回首页后导航栈卡住 |
| 开关可访问性 | `AB_STALKLESS` 双选项胶囊补读屏值、禁用态与半透明视觉；容器标识保留 `feature-switch-AB_STALKLESS` |
| 诊断页 | 移除「盒子回报」中与「通信通道」重复的读取通道行 |
| 仓库整理 | 移除网页版、Pages 与独立网页工作区；当前仓库仅保留 iOS App 与发布（App 内功能不受影响） |
""",
    "v2.0.29": """\
**这是 `v2.0.28` 之后的正式版本 `2.0 (29)`，重点按参考小程序重做 App 界面，并把诊断与运行日志入口拆开。**

| 改动 | 影响 |
| --- | --- |
| 首页 + 子页面导航 | 移除底部四 Tab，改为首页根页面 + 开关设置 / 固件升级 / 设备诊断 / 设置子页；日志页保持独立，并恢复左边缘右滑返回 |
| 参考视觉落地 | 浅深自适应：深色黑底、`#222325` 卡片、`#0066FF` 强调，浅色等价；大圆角卡片、胶囊按钮、SF Symbols / 系统字体 |
| 开关页 | 卡内标题改为「辅助功能开关」；普通开关使用深色 Toggle，`AB_STALKLESS` 改为「有拨杆 / 无拨杆」双选项胶囊 |
| 固件页 | 明确区分「设备当前固件」（从盒子读取）与「待刷固件」（已选文件）；刷写警告前置到刷写操作区之前 |
| 诊断与日志分离 | 设置页拆成「诊断信息」「运行日志」两行；诊断页按盒子回报 / 通信通道 / App 本地记录 / 扩展诊断分组，底部只留简洁的「查看运行日志」入口 |
| 辅助功能与细节 | Dynamic Type 固定字号修复；强调色按参考小程序调整，关键文字对比度保持 ≥ 4.5:1；辅助功能字号下信息行改为上下排列；双选项胶囊保持 44pt 点击高度 |
""",
    "v2.0.28": """\
**这是 `v2.0.27` 之后的正式版本 `2.0 (28)`，重点更新高级功能开关方案的自动识别与界面收口。**

| 改动 | 影响 |
| --- | --- |
| 高级功能方案自动识别 | 基础五项固定通用；读取 `reserved` 能力位，`(reserved & 0xA0) == 0x80` 自动识别标准固件并显示对应高级功能与扩展位；识别不到时按保守策略只显示基础五项 |
| V3 固件手动选择 | V3 固件实际报告 `reserved=0x00`，无法正向识别；高级区可手动选择「V3固件」后显示 EAP/召唤（实验性），选择只影响高级功能 |
| 移除 AP/EAP 互斥 | `AP_293` 与 `EAP` 只改自身位，可同时开启，不再自动关闭另一项或拒绝组合写入 |
| App 界面收口 | 读取中显示进度占位，高级方案提示去掉 `reserved` 与重复基础项文案，`reserved` 移入诊断页；辅助功能字号下方案选择改纵向按钮；行按钮补禁用态、开关标题与说明可点击切换、归档动画尊重减弱动态效果、统一图标并移除 emoji |
| 网页版同步 | 开关方案自动识别/保守回退、提示文案与诊断字段同步 |
""",
    "v2.0.27": """\
**这是 `v2.0.26.3` 之后的正式版本 `2.0 (27)`，包含网页版、两套开关方案、OTA 恢复确认与内置固件归档更新。**

| 改动 | 影响 |
| --- | --- |
| 两套辅助功能开关方案（#19–#23） | 默认「标准固件」（内部 `localClone`）在前、「V3固件」（内部 `standard`）在后；标准固件含 5 项基础 + 5 项高级开关与扩展字节，V3 固件含 5 项基础 + EAP/召唤（实验性），移除专属固件确认流程；网页版同步 |
| 网页版安全与交互（#18） | 补齐网页版安全门禁、交互细节与可访问性 |
| OTA 恢复与审计（#20） | 刷后版本重试 3 次并记录；状态未同步或重连超时进入 `.recovering`，固件页可手动「重新确认盒子状态」；危险帧拦截摘要进入诊断页 |
| 内置固件 14 个（#24） | 主列表只保留 V3 + 本地克隆 4 个（默认 `mcu_1.1.49_dialcompat_egg`），其余 9 个收进「归档固件」入口；旧 61,248 B 解锁版删除，本地克隆 61,488 B 版本替换；合计 791,348 B |
| 归档入口与 UI 用例修复 | 归档入口改为独立按钮，归档固件行保留各自 `firmware.choice.<id>` 标识；UI 用例覆盖默认彩蛋版、归档展开与收起 |
""",
    "v2.0.26.3": """\
**这个包与 `v2.0.26.2` 的二进制不同，包含内置固件目录与界面交互更新**，不只是重打包。

| 改动 | 影响 |
| --- | --- |
| 内置固件目录更新为 11 个 | 测试版 V3 置顶并默认选中，删除「测试版 V3 + 日志」版；11 个固件合计 598,820 B |
| 触觉与按压反馈 | 开关切换、连接状态与 OTA 结果增加触觉反馈；按钮增加按压底色与缩放反馈（尊重「减少动态效果」） |
| 「全部关闭」确认与宽度修复 | 点按后先弹确认框，忙碌时显示进度；按钮与「读取当前开关」等宽，不再被压缩成竖条 |
| 诊断与进度细节 | 诊断页「扩展诊断」未接入字段默认折叠；OTA 进度百分比数字过渡与等宽数字；连接状态页头 crossfade |

Core 协议、BLE 与 OTA 行为与 `v2.0.26.2` 一致。
""",
    "v2.0.26.2": """\
**这个包与 `v2.0.26.1` 的二进制不同，包含三处行为修复**，不只是重打包。

| 改动 | 影响 |
| --- | --- |
| OTA 未定义应答状态改判为失败 | 原来未定义的应答状态被当成成功；现在按失败处理并给出提示。刷写结果不再可能虚报成功 |
| 接收帧校验和纳入判定框架 | 新增 `XTFrame.ChecksumEnforcement` 策略，当前为 `.observe`：校验和不符**只告警放行**并累计计数，不丢帧。切到 `.enforce` 只改一个常量 |
| 诊断页新增两行观察项 | 「写缓冲区未排空 N 次」「上次结果帧 CRC」三态显示。两者**只记录不判定**，不影响刷写成败 |

`v2.0.26.1` 之前的包在这三处都是旧行为。若你在意刷写结果不被误报为成功，请升级到这个包。
""",
}


def _body_for(tag: str, pkg: dict) -> str:
    """发布正文。v2.0.26 用写好的完整正文；v2.0.27–v2.0.30 为正式版本；后来的 rN 用事实表格 + 指向完整正文。"""
    if tag == "v2.0.26":
        return RELEASE_BODY
    first_tag = next(iter(PACKAGES))
    if tag in ("v2.0.27", "v2.0.28", "v2.0.29", "v2.0.30", "v2.0.31"):
        version = tag.rsplit(".", 1)[-1]
        previous = {
            "v2.0.27": "v2.0.26.3",
            "v2.0.28": "v2.0.27",
            "v2.0.29": "v2.0.28",
            "v2.0.30": "v2.0.29",
            "v2.0.31": "v2.0.30",
        }[tag]
        changes = _CHANGES_SINCE_PREVIOUS.get(tag, "")
        firmware_note = ""
        if tag in ("v2.0.29", "v2.0.30", "v2.0.31"):
            firmware_note = (
                "## 固件来源说明\n\n"
                "内置固件文件来自**网络公开收集**，不是本工程原创作品，也未获得厂商授权或背书；"
                "仅限自有设备学习、测试与刷写，请勿再分发、打包或商业使用。\n\n"
            )
            if tag == "v2.0.31":
                firmware_note = (
                    "## 固件来源说明\n\n"
                    "内置的 16 个固件文件（14 个盒子固件 + 2 个圆形表盘 UI 固件）来自**网络公开收集**，"
                    "不是本工程原创作品，也未获得厂商授权或背书；仅限自有设备学习、测试与刷写，"
                    "请勿再分发、打包或商业使用。\n\n"
                )
        firmware_row = (
            "| 内置固件 | **16 个，合计 12,498,628 B**（14 个盒子固件 + 2 个圆形表盘 UI 固件，来自网络公开收集） |\n\n"
            if tag == "v2.0.31" else
            "| 内置固件 | **14 个，合计 791,348 B**（5 个主固件 + 9 个归档固件，来自网络公开收集） |\n\n"
        )
        return (
            f"Xiaote Box **2.0 ({version})** 正式 Release。附件是**未签名 IPA**，"
            "来自一次完整回归全部通过的构建。\n\n"
            "## 产物\n\n| 项 | 值 |\n| --- | --- |\n"
            f"| 文件 | `{ASSET_NAME}` |\n"
            f"| 大小 | **{pkg['size']:,} B** |\n"
            f"| SHA-256 | `{pkg['sha256']}` |\n"
            "| Bundle ID | `cn.yige5d.xt` |\n"
            f"| 版本 | `CFBundleShortVersionString` = `2.0`，`CFBundleVersion` = `{version}` |\n"
            "| 显示名 | Xiaote Box 2.0 |\n"
            "| 最低系统 | iOS / iPadOS 15.0 |\n"
            "| 架构 | arm64（`UIDeviceFamily` = [1, 2]，iPhone + iPad） |\n"
            "| 签名 | **未签名**（需自行签名安装） |\n"
            + firmware_row
            + f"## 相对 {previous} 的主要变化\n\n"
            + changes + "\n"
            "## 构建来源\n\n| 项 | 值 |\n| --- | --- |\n"
            "| 工作流 | `Build unsigned IPA`（`workflow_dispatch`，`build_mode=full`） |\n"
            f"| Run | [{pkg['run']}](https://github.com/{OWNER}/{REPO}/actions/runs/{pkg['run']}) — success |\n"
            f"| head_sha | `{pkg['sha']}` |\n\n"
            + firmware_note
            + "## 安装（未签名，需自己签）\n\n"
            "安装方式、未覆盖项与边界声明与首个正式版一致，见 "
            f"[`{first_tag}`](https://github.com/{OWNER}/{REPO}/releases/tag/{first_tag})。\n"
        )
    changes = _CHANGES_SINCE_PREVIOUS.get(tag)
    return (
        f"Xiaote Box **2.0 (26)** 的 `{tag}` 重新出包。附件是**未签名 IPA**。\n\n"
        + (changes + "\n" if changes else "")
        + "| 项 | 值 |\n| --- | --- |\n"
        f"| 文件 | `{ASSET_NAME}` |\n"
        f"| 大小 | **{pkg['size']:,} B** |\n"
        f"| SHA-256 | `{pkg['sha256']}` |\n"
        "| Bundle ID | `cn.yige5d.xt` |\n"
        "| 版本 | `2.0`，`CFBundleVersion` = `26` |\n"
        "| 签名 | **未签名**（需自行签名安装） |\n"
        f"| 构建 run | [{pkg['run']}](https://github.com/{OWNER}/{REPO}/actions/runs/{pkg['run']}) |\n"
        f"| head_sha | `{pkg['sha']}` |\n\n"
        "安装方式、未覆盖项与边界声明与首个正式版一致，见 "
        f"[`{first_tag}`](https://github.com/{OWNER}/{REPO}/releases/tag/{first_tag})。\n"
    )


def main(argv: list[str] | None = None) -> int:
    global TAG, TARGET_SHA, EXPECTED_SIZE, EXPECTED_SHA256, RELEASE_NAME, RELEASE_BODY
    ap = argparse.ArgumentParser(
        description="发布 Xiaote Box GitHub Release（tag + release + 未签名 IPA asset）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("--apply", action="store_true",
                    help="真的发请求；不加这个参数就是 dry-run")
    ap.add_argument("--dry-run", action="store_true",
                    help="只打印计划（默认行为，写出来更清楚）")
    ap.add_argument("--ipa", default=DEFAULT_IPA, help="本地 IPA 路径")
    ap.add_argument("--tag", default=TAG,
                    help=f"tag 名，默认 {TAG}；已知：{', '.join(PACKAGES)}")
    ap.add_argument("--sha", default=None,
                    help="tag 指向的 commit；不给就用脚本里为该 tag 登记的 head_sha")
    ap.add_argument("--api-base", default="https://api.github.com",
                    help="API 根地址（自建/测试用）")
    ap.add_argument("--skip-integrity-check", action="store_true",
                    help="跳过本地 IPA 大小/SHA-256 比对")
    ap.add_argument("--print-body", action="store_true",
                    help="打印发布说明正文后退出")
    ap.add_argument("--update-body", action="store_true",
                    help="release 已存在时，用本地 RELEASE_BODY 覆盖远端正文"
                         "（PATCH；正文逐字符相同则跳过）。不加此开关不碰正文")
    ap.add_argument("--print-plan", action="store_true",
                    help="打印最终会发的 release JSON（不含 token）后退出")
    ap.add_argument("--self-test", action="store_true",
                    help="离线自测同名 asset 的 SHA-256 判定（不联网）后退出")
    args = ap.parse_args(argv)

    if args.self_test:
        return self_test()

    TAG = args.tag
    pkg = PACKAGES.get(TAG)
    if pkg is None:
        print(f"未知 tag {TAG}。脚本里登记过的 Release：{', '.join(PACKAGES)}\n"
              f"新增 Release 前先在 PACKAGES 里加一行（大小 / SHA-256 / head_sha / run）。")
        return 2
    EXPECTED_SIZE = pkg["size"]
    EXPECTED_SHA256 = pkg["sha256"]
    RELEASE_NAME = pkg["name"]
    RELEASE_BODY = _body_for(TAG, pkg)
    TARGET_SHA = args.sha or pkg["sha"]

    if args.print_body:
        print(RELEASE_BODY)
        return 0

    dry_run = not args.apply or args.dry_run
    ipa_path = os.path.abspath(args.ipa)

    if args.print_plan:
        print(json.dumps({
            "tag": TAG,
            "target_sha": TARGET_SHA,
            "release": {
                "tag_name": TAG, "target_commitish": TARGET_SHA,
                "name": RELEASE_NAME, "draft": False, "prerelease": False,
                "body": RELEASE_BODY,
            },
            "asset": {"name": ASSET_NAME, "path": ipa_path,
                      "size": EXPECTED_SIZE, "sha256": EXPECTED_SHA256},
        }, ensure_ascii=False, indent=2))
        return 0

    log("=" * 68)
    log(f"Xiaote Box Release 发布器  ·  {OWNER}/{REPO}  ·  "
        f"{'DRY-RUN（不发请求）' if dry_run else 'APPLY（会真的写远端）'}")
    log("=" * 68)

    try:
        size, digest = check_local_ipa(ipa_path, args.skip_integrity_check)
        log(f"[0/4] 本地 IPA 校验通过：{size} B  sha256={digest}")
    except PublishError as exc:
        log(f"✗ {exc}")
        return 1

    gh = None
    if dry_run:
        log("[0/4] GH_TOKEN 未读取（dry-run 不需要）")
    else:
        token = os.environ.get("GH_TOKEN", "").strip()
        if not token:
            log("✗ 环境变量 GH_TOKEN 为空。本机普通 bash 没有 token 时可走：")
            log("  gh_token_run 转发，或在有 token 的会话里执行。")
            return 2
        log(f"[0/4] GH_TOKEN = {mask(token)}（长度 {len(token)}，只打码显示）")
        gh = GitHub(token, args.api_base)

    try:
        tag_res = step_tag(gh, dry_run)
        rel_res = step_release(gh, dry_run)
        body_res = step_update_body(gh, dry_run, rel_res, args.update_body)
        asset_res = step_asset(gh, dry_run, rel_res, ipa_path, size, digest)
    except PublishError as exc:
        log(f"✗ {exc}")
        return 1

    log("-" * 68)
    if dry_run:
        log("DRY-RUN 结束：上面四步就是 --apply 会做的事，远端未发生任何改动。")
        log(f"真跑：GH_TOKEN=<token> python3 {os.path.basename(__file__)} --apply")
        if args.update_body:
            log("（已带 --update-body：--apply 时若远端正文与本地不同会 PATCH 覆盖）")
        return 0

    log(f"tag     : {TAG} -> {tag_res['sha']}")
    log(f"release : {rel_res.get('html_url')}")
    log(f"asset   : {asset_res.get('browser_download_url')}")
    log(f"RELEASE_URL={rel_res.get('html_url')}")
    log(f"TAG_STATE={tag_res['state']}  RELEASE_STATE={rel_res['state']}  "
        f"ASSET_STATE={asset_res['state']}")
    log(f"BODY_STATE={body_res['state']}"
        + (f"  BODY_LENGTH={body_res['length']}" if body_res.get("length") else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
