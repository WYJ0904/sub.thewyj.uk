# Meridian

<p align="center">
  <img src="assets/branding/meridian-logo.svg" width="96" height="96" alt="Meridian M3 Logo" />
</p>

**Meridian** is a cross-platform proxy client by **TheWYJ** built on **Flutter** and the **Mihomo** routing kernel (upstream architecture derived from **FlClash v0.9.5**, licensed under **GPL-3.0**).

## Windows x64 · v1.0.0

[安装版](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.0/Meridian-1.0.0-windows-x64-setup.exe) · [便携版](https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.0/Meridian-1.0.0-windows-x64-portable.zip) · [源码、校验值与 SBOM](https://github.com/WYJ0904/sub.thewyj.uk/releases/tag/v1.0.0)

Windows 版提供订阅与节点管理、规则分流、系统代理、TUN、网络诊断和加密备份。请自行提供可信配置。安装版和便携版均未进行数字签名，Windows 可能提示未知发布者。请在运行前核对 SHA-256。

**Android 适配完善中**，网络转发问题仍在处理，本次仅发布 Windows x64。

Both Windows distributions are unsigned. Verify SHA-256 before running. Android support is in development due to a traffic forwarding issue. No APK is distributed.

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
