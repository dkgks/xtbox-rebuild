# 参与贡献

这是个个人项目，但欢迎 issue 和 PR。下面几条是**实测踩过的坑**，先看完能省一轮返工。

## 环境现实

维护这台机器的环境**没有 `xcodebuild`、没有 `swift`**。所以：

- 本地改不了 Swift 行为并验证，只能「改文件 + 走 API 提交 + 用云端 Actions 当编译器」
- 涉及 Swift 逻辑的改动，必须在 PR 里等 CI 绿了才算数
- 真机相关的结论（BLE 连接、实际刷写）只能由有设备的人出日志

**macOS runner 容量取消**：`build` job 在排队约 15 分钟后可能被 GitHub 取消，此时没有任何步骤
执行，注解为 `The job was not acquired by Runner of type hosted even after multiple attempts`。
这不是代码失败，直接 `gh run rerun <run-id>`；公共仓库 runner 忙时可能连续取消多次。手动跑
`full` 时建议先推特性分支，再 `gh workflow run build-unsigned-ipa.yml --ref <分支> -f build_mode=full`。

如果你有完整的 Xcode 环境，可以直接本地跑 `scripts/make-ipa.sh`，比云端快得多。

## 提交前必须过的两道

这两项不依赖 Xcode，Linux 上也能跑，**请本地先跑一遍**：

```bash
scripts/bump-version.sh --check          # Info.plist / pbxproj / project.yml 三处版本一致
python3 tools/check_bundled_firmware.py  # 14 个盒子固件 + 2 个圆形表盘固件与 catalog 一致
```

CI 里的 `Preflight` 工作流会在每次 push 和 PR 上自动跑这两项，加上内部目录与凭据扫描。
它跑在 `ubuntu-latest`，通常几十秒出结果。

## 版本号只有一个真源

`XiaoteBox/Resources/Info.plist` 是唯一真源，`project.pbxproj` 与 `project.yml` 必须跟它一致。
改版本用脚本，不要手改三处：

```bash
scripts/bump-version.sh 2.1 27   # 同时改三处，写前备份到 .version-backup-<时间戳>/
```

手改漏一处，CI 第一步就会失败。发新版本时 `scripts/publish-release.py` 顶部的 `TAG` /
`TAG_MESSAGE` / `TARGET_SHA` / `_DEFAULT_PKG` 和 `_CHANGES_SINCE_PREVIOUS` 也要一起改——
预检只校验三处版本号，不会发现脚本里残留的旧标签文案（v2.0.29 发版时 `TAG_MESSAGE` 就漏过一次）。

## SwiftUI 踩过的坑

- **容器上的 `accessibilityIdentifier` 会传播并覆盖子控件标识**：不要把标识加在包着按钮的
  容器上（`connection.content` 曾覆盖 `connection.search`，导致 UI 用例找不到按钮）；根页面标识
  改挂在 ScrollView / 最外层并避开交互子控件（如 `home.content`）。
- **自定义返回按钮会禁用原生左边缘右滑返回**：`EdgeSwipeBackHost` 在出现时接管
  `interactivePopGestureRecognizer.delegate`，离开详情页时必须在 `viewWillDisappear` 恢复原
  delegate，否则 delegate 弱引用释放后手势仍启用，可能卡住根页面导航栈。
- **双选项胶囊不再是 `Toggle`**：`AB_STALKLESS` 的标识 `feature-switch-AB_STALKLESS` 挂在容器上，
  UI 测试查询的是按钮/容器而非 `app.switches[...]`，改结构时同步改断言。

## 改固件要重算镜像头

内置盒子固件有自己的校验头，改完 `.bin` 必须重算，否则 App 侧校验不过：

- `0x258`：u16 LE，文件总长
- `0x25A..0x269`：16 位大写 hex = MD5(整包且这 16 字节清零)[8:24]

CRC32 由 App 现场计算，不用写进文件。改完跑 `python3 tools/check_bundled_firmware.py` 确认：
脚本同时校验 2 个圆形表盘 UI 固件的长度与 SHA-256（表盘固件没有上述镜像头，替换文件时同步更新 `XTDialFirmwareCatalog` 的 `size` / `sha256`）。

## 构建模式怎么选

| 模式 | 用途 | 大致耗时 |
| --- | --- | --- |
| `quick` | 日常验证、push 到 main 自动跑 | 构建约 3 分钟，含 macos 排队实测约 8 分钟 |
| `full` | 发版前、改了 UI 布局 | 约 29 分钟（含模拟器 UI 验收） |

推 `main` / 开 PR 会自动触发 `quick`；`full` 只在手动 dispatch 时跑。发版一律 `full`。

另外有个 `Preflight`（`ubuntu-latest`，**2 秒**）在每次 push/PR 上跑：版本三处一致、
内置固件逐文件校验、内部目录与凭据扫描。它与 build 里的同名检查是冗余第二道——
本地能跑的两个脚本先跑一遍，就不用等 CI：

```bash
scripts/bump-version.sh --check
python3 tools/check_bundled_firmware.py
```

发版流程见 [docs/发版清单.md](docs/发版清单.md)，六步，别跳。

## 不要碰的东西

- `02-交付/`、`03-历史构建/`、`04-资料/` 不入库（已在 `.gitignore`），别 `git add -f` 加回来
- 仓库历史做过重写（`02-交付` 已从全部历史移除）。**不要用 `git rebase` 或 force push 前不确认**——
  Release 的 tag 指向的提交 SHA 不能变，否则已发布的下载链接会断
- 分支保护只禁删除，force push 是**故意开着的**（历史重写需要）。这意味着推错了没法靠保护兜底

## PR 约定

- 一个 PR 一件事，标题写清「改了什么 / 为什么」
- 涉及行为改动（尤其是 BLE / OTA）请在描述里说明怎么验证的；没验证过就明说
- 修了已知未修问题里的项，在 PR 正文写 `Closes #N`，并同步更新 `docs/已知未修问题.md`

## 依赖与 Action 版本

workflow 里的 action **一律按 commit SHA 固定**，不跟浮标签（防上游改标签指向）。注释里
保留人类可读的版本号：

```yaml
- uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262  # v4
```

升级交给 dependabot（每周一 03:00，五个 action 编一组出一个 PR）。**不要手改 SHA**——
让 dependabot 提，然后看那一轮 CI 是否全绿再合。
