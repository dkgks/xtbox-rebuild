# 截图来源

README 顶部与「界面一览」用的 5 张图，全部取自真实运行，不是画的示意图。

| 文件 | 界面 | 来源 |
| --- | --- | --- |
| `01-连接.jpg` | 首页 | run 52446288315 · `firmware-default-home` |
| `02-开关.jpg` | 开关设置页 | run 52446288315 · `firmware-default-switch-header-and-actions` |
| `03-固件.jpg` | 固件升级页 | run 52446288315 · `firmware-default-firmware-geometry` |
| `04-诊断.jpg` | 设备诊断页 | run 52446288315 · `firmware-default-diagnostics-log-entry` |
| `05-刷写预检.jpg` | 预检与固件说明浮层 | run 52446288315 · `firmware-default-popup-preflight` |

全部五张于 v2.0.30 出包时整批重取，来自同一次 `full` 构建的同一批附件，不混用不同 run 的图。
这轮对应代码审查整改后的界面：设备诊断「盒子回报」移除与「通信通道」重复的读取通道行，其余视觉与 v2.0.29 一致。

## 生成方式

原始附件在 `xiaote-box-firmware-ui-regression` artifact 的 `firmware-ui.xcresult` 下，
来自 `FirmwarePopupUITests/testDefaultBuild26FirmwareAndLogs()`，设备 iPhone 13 Pro Max / iOS 18.5。

从 xcresult 的 `Attachments` 表按名称取 `xcResultKitPayloadRefId`，对应 `Data/data.<payload>` 为 zstd 压缩 PNG：

```bash
zstd -d -c "Data/data.<payload>" > /tmp/shot.png
python3 - <<'PY'
from PIL import Image
im = Image.open('/tmp/shot.png')
im.resize((640, round(im.height * 640 / im.width)), Image.LANCZOS)\
  .convert('RGB').save('docs/assets/screenshots/01-连接.jpg', quality=88, optimize=True)
PY
```

1284×2778 缩到 640×1385，5 张合计约 489 KB（489,287 B）。**只做缩放与压缩，不裁剪、不修图、不改任何界面元素。**

## 两点自觉说明

- 截图里顶部的「本机不支持 BLE」是模拟器没有蓝牙硬件导致的，真机不会出现。保留它是因为
  这一栏是真的，抹掉反而成了假图。
- 预检浮层里的固件说明文案是 App 内既有内容，原样呈现。

换了界面记得一起换图，别让 README 和 App 对不上。
