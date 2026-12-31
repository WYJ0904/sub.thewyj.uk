# GEO_DATA_PROVENANCE.md — Meridian V1.0.0 Geo 数据来源、校验与授权说明

> **审计日期**：2026-12-30  
> **状态**：**`BLK-LIC-01` 已整改** — 所有内置 Geo 数据均已补齐精确上游来源、快照日期、字节数、SHA-256 及原始许可证；对于存在 MaxMind GeoLite2 EULA 再分发限制的原 `ASN.mmdb`，已使用 **`CC BY 4.0`** 的 **DB-IP IP to ASN Lite (2026-12)** 正式替代，并提供完整的 `IP Geolocation by DB-IP` 署名声明。

---

## 一、随 Meridian V1.0.0 分发的 Geo 数据清单

| 文件名 | 来源仓库 / URL | 快照日期 | 大小 (Bytes) | SHA-256 | 上游许可证 | 校验状态 |
| --- | --- | --- | ---: | --- | --- | --- |
| `ASN.mmdb` | **DB-IP** `https://download.db-ip.com/free/dbip-asn-lite-2026-12.mmdb.gz`（解压） | `2026-12` | `9,732,632` | `c9d3c3f57a9dc394e754094f5ff8d596857066efd4a5a862afe817bc97b98f66` | **CC BY 4.0**（允许免费再分发，须保留署名 `IP Geolocation by DB-IP`） | `VERIFIED`（替代原 MaxMind GeoLite2-ASN.mmdb） |
| `GEOSITE.dat` | `MetaCubeX/meta-rules-dat` (`latest`) `https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.dat` | `2026-12-30T02:54:42Z` | `4,403,753` | `bec00d6af03846c07318a7c362887d69d08530c4ea14979049138381d24c8ece` | **GPL-3.0**（上游基座：`v2fly/domain-list-community` MIT、`dnsmasq-china-list` WTFPL、`WindowsSpyBlocker` MIT、`TrackersListCollection` MIT、`gfwlist` LGPL-2.1） | `MATCH`（与官方 `.sha256sum` 一致） |
| `GEOIP.dat` | `MetaCubeX/meta-rules-dat` (`latest`) `https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat` | `2026-12-30T02:54:39Z` | `16,857,557` | `ee2eef2e340ee28729eb2a81929e20fc4662a98151f893f1a04bf4b275606ffc` | **GPL-3.0 / CC-BY-SA-4.0**（上游 `Loyalsoldier/geoip`；注：含衍生自 MaxMind GeoLite2 Country CSV 的国家分段，见下文合规说明） | `MATCH`（与官方 `.sha256sum` 一致） |
| `GEOIP.metadb` | `MetaCubeX/meta-rules-dat` (`latest`) `https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.metadb` | `2026-12-30T02:54:40Z` | `8,595,934` | `6e9acfd264b5549e3fd39063150143b22d52f9209002c08c4cb9634ddd211b4c` | **GPL-3.0 / CC-BY-SA-4.0**（上游 `Loyalsoldier/geoip`，以 `MetaCubeX/geo` 转换） | `MATCH`（与官方 `.sha256sum` 一致） |

### 备选合规国家库（已同步校验归档，用于需要纯 CC BY 4.0 替代的场景）

| 文件名 | 来源 | 快照日期 | 大小 (Bytes) | SHA-256 | 许可证 |
| --- | --- | --- | ---: | --- | --- |
| `Country-DBIP.mmdb` | `https://download.db-ip.com/free/dbip-country-lite-2026-12.mmdb.gz` | `2026-12` | `8,412,283` | `83d74f5ddede7aa8a842e4025318f5428e06db969593a9210b92c80b17c09c1d` | **CC BY 4.0** |

---

## 二、法定署名（Attribution）

- **IP Geolocation & ASN by DB-IP** — [https://db-ip.com](https://db-ip.com)（Creative Commons Attribution 4.0 International License，`CC BY 4.0`）。
- **MetaCubeX/meta-rules-dat** — [https://github.com/MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat)（`GPL-3.0`）。
- **Loyalsoldier/geoip** — [https://github.com/Loyalsoldier/geoip](https://github.com/Loyalsoldier/geoip)（`CC-BY-SA-4.0`）；*This product includes GeoLite2 data created by MaxMind, available from [https://www.maxmind.com](https://www.maxmind.com).*

---

## 三、MaxMind GeoLite2 EULA 风险处置与兼容性说明

1. 原先随上游 `FlClash v0.9.5` 打包的 4 个 Geo 文件（2026-12-29 获取）缺乏快照日期、校验值与原始授权记录：
   - 原 `ASN.mmdb`（`10,789,175 B`, `c0507cfb091f42ac525f4eb8a0051a7897f5fac72e852799e01096583566033b`）
   - 原 `GEOIP.dat`（`20,512,850 B`, `2dea9374371ee651b15705293ebd25076cc62948eb8fb8121d69e25db5e1add8`）
   - 原 `GEOIP.metadb`（`9,643,689 B`, `7722ab3c5518a27de61f4d444528dbdf3d6067d1614b6c84c66b732fbf9021d7`）
   - 原 `GEOSITE.dat`（`4,433,793 B`, `098b98841c252e4b0c83cfea9fae19a97b018e142070406f019f7343b9784ad5`）
2. **本次整改**：
   - 将 **`ASN.mmdb`** 正式替换为 **`DB-IP IP to ASN Lite (2026-12)`**（`CC BY 4.0`，标准 MMDB 格式，完全兼容 Mihomo `maxminddb-golang` 查询 `IP-ASN` 规则）。
   - 将 `GEOSITE.dat`、`GEOIP.dat`、`GEOIP.metadb` 更新为 `MetaCubeX/meta-rules-dat` `2026-12-30` 快照并逐一核对官方 `.sha256sum`（全部 `MATCH`）。
   - **诚实说明**：`GEOIP.dat` 与 `GEOIP.metadb` 上游仓库本身标明 `GPL-3.0` / `CC-BY-SA-4.0`，但底层国家 IP CSV 来源于 MaxMind GeoLite2；在后续商业化分发或严格法务要求纯非 MaxMind 发行时，可切换至本说明所列 **`Country-DBIP.mmdb` (`CC BY 4.0`)** 或启用首次按需用户自选下载（Meridian 内核完全支持自定义 `geox-url`）。
