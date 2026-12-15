# Xiaote Box 2.0 · GitHub Actions 构建

GitHub 仓库：[XTBox-refresh](https://github.com/yige5d/XTBox-refresh)。正常应用的工程入口是 `XiaoteBox.xcodeproj`，Scheme 为 `XiaoteBox`。在已同步命名的构建分支上，仓库根目录应直接包含 `XiaoteBox.xcodeproj/`、`XiaoteBox/` 和 `.github/`。

## 选择构建模式

在 **Actions → Build unsigned IPA → Run workflow** 选择待构建的分支和 `build_mode`，再手动启动。两种模式使用同一个正常应用工程，功能相同，区别在于是否执行完整模拟器 UI 验收。

| 模式 | 运行内容 |
| --- | --- |
| `quick`（快速生成 IPA） | 核心回归、Release 编译、架构及包内固件检查；跳过模拟器 UI 验收。 |
| `full`（完整 UI 验收） | 同一份源码和核心回归，另跑默认、XXXL、AX3 模拟器 UI 回归；交付须确认 UI 验收通过，再核对同一提交的 IPA。 |

## 下载和核验

1. 打开本次运行，核对分支、提交 SHA 和模式。检查 `Regression test actual switch engine and BLE queue`、`Verify binary`、`Verify bundled firmware`；`full` 还需核对 UI 测试结果和证据。
2. 从 Artifacts 下载 `xiaote-box-2.0-unsigned-ipa`，其中是 `XiaoteBox-2.0-unsigned.ipa`。`xiaote-box-core-regression-evidence` 含模式和核心日志；`full` 另查 `xiaote-box-firmware-ui-regression`。
3. 产物不提交进仓库：未签名 IPA 挂到 Release，校验报告与截图证据留在本机工作区的 `02-交付/XiaoteBox-delivery/` 同一批次目录（该目录不进 Git）。IPA 为 arm64 未签名包，安装前需签名。软件验收不替代真机 BLE 验证。

## 排查

- Scheme 找不到：确认构建分支含 `XiaoteBox.xcodeproj/xcshareddata/xcschemes/XiaoteBox.xcscheme`；只改仓库名称不会重命名源码。
- 编译输入找不到：核对 `XiaoteBox/Core/` 与 Xcode 的文件引用，查看报错步骤，不要用别的提交的 IPA 冒充本轮成品。
- 旧构建记录仍显示当次的项目、包名和 Artifact 名称，按当次报告核验，不回写历史记录。
