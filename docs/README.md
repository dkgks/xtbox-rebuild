# 文档索引

按用途分组。全部为中文，路径相对本目录。

## 上手

| 文档 | 内容 |
| --- | --- |
| [安装与使用](安装与使用.md) | 固件页、开关、诊断与日志的日常操作说明 |
| [没有 Mac 怎么编译](没有Mac怎么编译.md) | 没有 Mac 时把源码变成可安装 App 的三条路径 |
| [GitHub Actions 构建](GitHub-Actions-从零开始.md) | 云端 `quick` / `full` 两种出包模式、下载与核验 |
| [发版清单](发版清单.md) | 六步发版流程、版本命名规则、哪些改动必须重新出包 |

## 参考

| 文档 | 内容 |
| --- | --- |
| [版本记录](版本记录.md) | 逐版改动、失败定位、云端耗时对照 |
| [Agent 配置：Issue tracker](agents/issue-tracker.md) | GitHub Issues 操作约定 |
| [Agent 配置：Triage labels](agents/triage-labels.md) | 五个 triage 角色与标签映射 |
| [Agent 配置：Domain docs](agents/domain.md) | single-context 领域文档读取规则 |
| [已知未修问题](已知未修问题.md) | 静态审查确认存在但未修复的问题、影响与修法，含前置条件 |
| [UI 适配评审](UI适配评审.md) | iPhone 13 Pro Max 的布局、字号与触控适配评审 |

## 设计与实现记录（归档）

每篇对应一次具体改动的设计依据与验收范围，**按版本从新到旧**。

这些是过程记录——保留了当时的推理和踩坑，但描述的是已经落地的改动。
要了解「现在是什么样」请读上手的几篇和[版本记录](版本记录.md)；这里用于回溯
「当时为什么这么做」。不再逐篇列进主索引，避免索引随版本数线性膨胀。

| 文档 | 版本 |
| --- | --- |
| [build26 R1 · Apple 设计改进实施稿](build-log/Apple设计改进-build26.md) | build 26 |
| [build25：修复固件页运行日志展开空白](build-log/固件页日志显示修复-build25.md) | build 25 |
| [build24：固件页内查看运行日志](build-log/固件页运行日志迁移-build24.md) | build 24 |
| [build22：统一抽屉动效，运行日志加高](build-log/抽屉动画与日志加高-build22.md) | build 22 |
| [build21：从 build19 重做诊断页底部](build-log/诊断页底部收紧-build21.md) | build 21 |
| [build19：诊断常显，运行日志向上展开](build-log/诊断常显与日志上展-build19.md) | build 19 |
| [build18 诊断来源重整](build-log/诊断来源重整-build18.md) | build 18 |
| [刷写自动收尾与复制日志 · build17 未构建源码候选](build-log/刷写自动收尾与复制日志-build17.md) | 2.0 (17) |
| [build16 开关规则对齐（未构建源码候选）](build-log/开关规则对齐-build16.md) | build 16 |
| [build15：统一 V3 固件入口](build-log/V3固件入口-build15.md) | build 15 |
| [build14 R2：未识别开关保持未连接占位](build-log/未识别开关-build14-R2.md) | build 14 |
| [中文简洁日志 · build14 R1 候选](build-log/中文简洁日志-build14.md) | build 14 |
| [刷写「没反应 / 写入超时」根因定位（build13）](build-log/刷写失败定位-build13.md) | build 13 |
| [固件页点击修复 · 2.0 (3)](build-log/固件浮层点击修复.md) | 2.0 (3) |

## 素材

| 目录 | 内容 |
| --- | --- |
| [README 截图](assets/screenshots/README.md) | 主页 5 张界面的来源 run、缩放命令，以及「为什么不去掉模拟器的 BLE 提示」 |
