# vendor/ 来源与指纹

`xtbox-protocol.js`、`ota.js`、`ble-web.js` 三个文件来自原厂「XT盒子刷写台」镜像站，
**字节级未做任何修改**；加载顺序为 `xtbox-protocol.js` → `ota.js` → `ble-web.js`。

## 来源

| 项 | 值 |
| --- | --- |
| 镜像站 | `https://xt.api4ccd.com`（原厂刷写台，抓取时 2026-12-04 13:45–13:57） |
| 本地包 | `04-资料/原始参考/XT盒子刷写台-镜像站.zip` |
| 压缩包 sha256 | `8cda1bace488bcd637313b9a27b2a33bba496a05ede27e394db317eceb7a931d` |
| 镜像自证 | 内含 `README.md` / `SUMS256.txt` / `snapshots/20261204-154229/` / 逆向报告 |

## 三个文件的 sha256（与镜像 `SUMS256.txt` 一致）

```
4f518566d42c5f08f3f9e350e6229b93c130dcc2e9618bb70b83a28169ad3f9c  vendor/xtbox-protocol.js
04f309b5a8d0d99e43b89abad7ee41e1f08e97ed26dbc828b5a80572bc3a2169  vendor/ota.js
6fd9f09729860722160ba8fb688727a5c700844abd2f4ae566c82b4777886e56  vendor/ble-web.js
```

`tools/check_web_fw.py` 会逐项核对这三个 sha256；改动 vendor 会导致 Preflight 失败。

## 与 Apple 侧（XiaoteBox/）的对照结论（实测）

| 项 | vendor | Swift 侧 | 结论 |
| --- | --- | --- | --- |
| 帧格式 | `55 AA cmd sub len(BE16) payload sum&0xFF` | 同 | 一致 |
| 命令字 | `CMD_BOX=0x90(144)`、`CMD_OTA=0x72(114)` | 同 | 一致 |
| 开关位 | `AP_293 0x01` / `TLSSC_3FD 0x02` / `DND 0x04` / `GOG 0x08` / `GOG_GATE 0x10` / `EAP·AUTOPARK 0x20` / `SUMMON 0x40` | 同 | 一致 |
| 状态页 | `'XT'` 页帧 18 字节，页数据 12，4 页，ver=3，magic `0x58543430` | 同 | 一致 |
| CRC32 | 从偏移 256 起、每 256 字节、高位分支 ceil、无最终取反 | 同 | 一致 |
| md5t | 读固件头 `0x25A..0x269` 的 16 个 ASCII（**不是**算 MD5） | 同 | 一致 |
| OTA | `0x72/02` info → `0x72/03` 逐包（包长 256）→ `0x72/04` 取校验 | 同 | 一致 |

11 个固件（`web/fw/*.bin`）与 `XiaoteBox/Resources/Firmware/` 逐字节相同
（sha256 11/11 一致，总数 11 个 / 598820 字节）。

## 为什么不采用另一份镜像

`04-资料/原始参考/xtbox原始镜像站-20261208.zip`（原厂 `user.html` 产品页）属于**上一代**：
其协议库 `xtbox-core.js` 的位定义是 `TLSSC_331 0x20` / `TLSSC_331_NR 0x40` / `FSD_UI 0x80`，
与我们的 `EAP 0x20` / `SUMMON 0x40` / `FLAG_ALL 0x7F` 不是一套；其固件只有 2 个且与我们的不是同一批文件。
该包只作 UI/交互参考，**不作协议来源**，其固件也不进 `web/fw/`。
