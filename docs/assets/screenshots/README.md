# 截图来源

README 顶部与「界面一览」用的 5 张图，全部取自真实运行，不是画的示意图。

| 文件 | 界面 | 来源 |
| --- | --- | --- |
| `01-连接.jpg` | 连接页 | run 49489757377 · `firmware-default-tab-连接` |
| `02-开关.jpg` | 开关页 | run 49489757377 · `firmware-default-switch-header-and-actions` |
| `03-固件.jpg` | 固件页 | run 49489757377 · `firmware-default-firmware-final` |
| `04-诊断.jpg` | 诊断页 | run 49489757377 · `firmware-default-diagnostics-log-summary` |
| `05-刷写预检.jpg` | 预检与固件说明浮层 | run 49489757377 · `firmware-default-popup-preflight` |

全部五张于 v2.0.26.2 出包时整批重取，跑的是同一次构建的同一批附件，不混用不同 run 的图。
这次诊断页新增「写缓冲区未排空」「上次结果帧 CRC」两行，旧图缺这两行，所以必须换；
其余四张界面没变，换只是为了与 `04` 同一次 run、状态栏时间一致。

## 生成方式

原始附件在 `xiaote-box-firmware-ui-regression` artifact 的 `ui-attachments/firmware-ui/` 下，
来自 `FirmwarePopupUITests/testDefaultBuild26FirmwareAndLogs()`，设备 iPhone 13 Pro Max / iOS 18.5。

```bash
vips resize "<原始附件>.png" /tmp/_t.jpg 0.4984                      # 1284 → 640 宽
vips jpegsave /tmp/_t.jpg "<目标>.jpg" --Q 88 --strip --optimize-coding
```

1284×2778 缩到 640×1385，5 张合计约 400 KB。**只做缩放与压缩，不裁剪、不修图、不改任何界面元素。**

## 两点自觉说明

- 截图里顶部的「本机不支持 BLE」是模拟器没有蓝牙硬件导致的，真机不会出现。保留它是因为
  这一栏是真的，抹掉反而成了假图。
- 预检浮层里的固件说明文案是 App 内既有内容，原样呈现。

换了界面记得一起换图，别让 README 和 App 对不上。
