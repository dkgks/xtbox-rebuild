# 截图来源

README 顶部与「界面一览」用的 5 张图，全部取自真实运行，不是画的示意图。

| 文件 | 界面 | 来源 |
| --- | --- | --- |
| `01-连接.jpg` | 连接页 | run 50449897148 · `firmware-default-tab-连接` |
| `02-开关.jpg` | 开关页 | run 50449897148 · `firmware-default-switch-header-and-actions` |
| `03-固件.jpg` | 固件页 | run 50449897148 · `firmware-default-firmware-final` |
| `04-诊断.jpg` | 诊断页 | run 50449897148 · `firmware-default-diagnostics-log-summary` |
| `05-刷写预检.jpg` | 预检与固件说明浮层 | run 50449897148 · `firmware-default-popup-preflight` |

全部五张于 v2.0.26.3 出包时整批重取，跑的是同一次构建的同一批附件，不混用不同 run 的图。
这轮 `02` 反映「全部关闭」按钮已与「读取当前开关」等宽；`04` 的诊断页「扩展诊断」默认折叠；
`05` 使用解锁版固件的完整长说明，展示预检与说明全文。其余界面结构未变，整批重取是为了与同一 run 的状态栏时间一致。

## 生成方式

原始附件在 `xiaote-box-firmware-ui-regression` artifact 的 `ui-attachments/firmware-ui/` 下，
来自 `FirmwarePopupUITests/testDefaultBuild26FirmwareAndLogs()`，设备 iPhone 13 Pro Max / iOS 18.5。

```bash
vips resize "<原始附件>.png" /tmp/_t.jpg 0.4984                      # 1284 → 640 宽
vips jpegsave /tmp/_t.jpg "<目标>.jpg" --Q 88 --strip --optimize-coding
```

1284×2778 缩到 640×1385，5 张合计约 386 KB。**只做缩放与压缩，不裁剪、不修图、不改任何界面元素。**

## 两点自觉说明

- 截图里顶部的「本机不支持 BLE」是模拟器没有蓝牙硬件导致的，真机不会出现。保留它是因为
  这一栏是真的，抹掉反而成了假图。
- 预检浮层里的固件说明文案是 App 内既有内容，原样呈现。

换了界面记得一起换图，别让 README 和 App 对不上。
