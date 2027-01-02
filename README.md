# Meridian

<p align="center">
  <img src="assets/branding/meridian-logo.svg" width="96" height="96" alt="Meridian M3 Logo" />
</p>

**Meridian** is a cross-platform proxy client by **TheWYJ** built on **Flutter** and the **Mihomo** routing kernel (upstream architecture derived from **FlClash v0.9.5**, licensed under **GPL-3.0**).

## Windows x64 & Android · v1.5.0

[安装版](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/Meridian-1.5.0-windows-x64-setup.exe) · [便携版](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/Meridian-1.5.0-windows-x64-portable.zip) · [Android ARM64](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/Meridian-1.5.0-android-arm64-v8a.apk) · [Android x86_64](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/Meridian-1.5.0-android-x86_64.apk) · [源码、校验值与 SBOM](https://github.com/WYJ0904/sub.thewyj.uk/releases/tag/v1.5.0)

Windows 版提供订阅与节点管理、规则分流、系统代理、TUN、网络诊断和加密备份。Android 版提供原生 `VpnService`（默认 `mips` 协议栈）、分应用代理、真实出口节点国旗记录与加密备份。请自行提供可信配置。Windows 安装版和便携版均未进行数字签名，Windows 可能提示未知发布者；Android 提供 `arm64-v8a` 与 `x86_64` 官方签名版。请在运行前核对 SHA-256。

Both Windows distributions are unsigned; verify SHA-256 before running. Android APKs (`arm64-v8a` and `x86_64`) are signed with the official Meridian release key.

## 更新与验证

通过「更多功能 → 应用与工具 → 检查更新」手动检查新版。软件冷启动时也会在后台检查。软件内更新需要独立的 Ed25519 签名清单和安装包 SHA-256 校验。Windows 便携版需退出后手动解压。Android 由系统安装器确认升级。

[SHA-256](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/SHA256SUMS.txt) · [更新清单](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/meridian-release-manifest.json) · [清单签名](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/meridian-release-manifest.sig.json)

## Third-Party Attributions & Legal

Meridian preserves all upstream licenses and attributions:

- **FlClash** (`GPL-3.0`) — https://github.com/chen08209/FlClash
- **Mihomo (Clash.Meta)** (`GPL-3.0`) — https://github.com/MetaCubeX/mihomo
- **ZXing Core 3.5.3** (`Apache-2.0`) — Android QR decoding
- **Twemoji v17.0.3** (`CC BY 4.0` graphics / `MIT` code)
- **flag-icons v7.10.0** (`MIT`)
- **JetBrains Mono** (`SIL OFL 1.1`)
- **Geo databases** — see `GEO_DATA_PROVENANCE.md` for exact source, snapshot date, SHA-256, and licensing notes.

## Corresponding Source & Reproducible Builds

See `BUILD_REPRODUCTION.md`, `UPSTREAM_LOCK.md`, and `THIRD_PARTY_NOTICES.md` for pinned SDK versions, Go module locks, build commands, and full GPL-3.0 corresponding source instructions.

## Privacy

Meridian never bundles personal subscriptions, node credentials, private configs, or signing keys.
