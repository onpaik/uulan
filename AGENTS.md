# uulan Fork 仓库持久化开发与上游合并规范

本仓库（`origin: onpaik/uulan`）为上游 `upstream: jizizr/uulan` 的定制分支，主要运行于**跨城公司 VPN（MTU 1400、正常基线 RTT 40~55 ms）**环境，同时维护双架构 macOS 部署与鸿蒙客户端。

---

## 一、跨城 VPN 特殊调优（严禁在合并上游时覆盖或回退！）

后续执行 `git merge upstream/main`、重构或同步协议/流控模块时，**绝不允许直接 `checkout upstream/main` 覆盖以下 5 项跨城 VPN 调优参数**；若上游迁移了所在文件，必须将对应调优同步移植到新路径：

| 项目 | 所在文件 | 必须保留的配置 | 严禁回退的上游默认值及原因 |
| :--- | :--- | :--- | :--- |
| 视频单包负载上限（Rust） | `crates/core/src/proto.rs` | `pub const MAX_PAYLOAD: usize = 1200;`（保留 `SMALL_PAYLOAD = 1176`） | 禁止改回 `1376`：整包 1428 B 超过 1400 MTU VPN 会走 IP 分片丢包且不触发黑洞小包探测 |
| 视频单包负载上限（Swift） | `host/Sources/UulanAppleCore/Proto.swift` | `public static let maxPayload = 1200` | 禁止改回 `1376`，必须与 Rust 端严格一致 |
| 默认大帧平滑发送速率 | `crates/host-core/src/udp.rs` | `pub const DEFAULT_PACE_MBPS: u64 = 60;` | 禁止改回 `750`：关键帧微突发直接打爆 VPN 缓冲，引发数千重传与 2 秒级延迟 |
| Pacing 速率上下限 | `crates/host-core/src/adapt/pace.rs` | `pub const MIN_MBPS: u32 = 20;`、`pub const MAX_MBPS: u32 = 150;` | 禁止改回 `100` / `900`：下限 100 Mbps 撞墙无法保护跨城 VPN 隧道 |
| 高 RTT 拥塞判定逻辑 | `crates/host-core/src/adapt/controller.rs` | 仅按相对基线排队延迟判断：`queue_us > (base / 2).max(15_000)`；必须保留单测 `high_rtt_vpn_baseline_does_not_cut_bitrate` | **严禁恢复 `m.rtt_min_us > 25_000` 绝对 RTT 阈值**：跨城 VPN 正常空载 RTT 为 40~55 ms，会每秒误判拥塞并把分辨率锁死在 `1720×720` 永不恢复 |

> 注意：`crates/core/src/net.rs` 测试中的 `black_hole` 模拟极小路径 MTU 需保持 `rx.mtu = 1240`（介于 `SMALL_PAYLOAD` 整包 1228 B 与 `MAX_PAYLOAD` 整包 1252 B 之间）。

---

## 二、本 Fork 其余必保独有能力（合并上游时逐项核对）

1. **鸿蒙客户端完整移植**：保留 `mobile/ohos/`、`tools/build-ohos-ffi.sh`、`crates/core/src/update.rs` 中的 `Channel::Ohos` 更新渠道以及 `crates/mobile-ffi/src/lib.rs` 的 `target_env = "ohos"` hilog 日志输出。
2. **macOS 跨架构编译与新版 SwiftPM 兼容**：保留 `client/build.rs` 中的 `--arch` 跨架构构建与 `--show-bin-path` 路径解析，以及 `tools/package-mac.sh` 的 `--target` 参数。
3. **macOS 静态/锁屏画面 resize 补发关键帧**：保留 `host/Sources/UulanMac/HostAdapters.swift` 中 `resize(...)` 末尾的 `cap.reemitLastFrameIfIdle()`。
4. **仅控制端响应快捷键管理**：保留 `crates/core/src/config.rs`（`LocalShortcut`）、`crates/ui/src/view.rs` 设置页与 `host/Sources/UulanMac/ViewerWindow.swift` 中基于 `localShortcuts` 的精准放行逻辑（存在 `localShortcuts` 时不关闭 `SystemHotkeys`，交由 EventTap 精细放行）。
5. **Fork 更新源与双架构发布**：保留 `.github/workflows/build.yml`、`crates/core/src/update.rs`、`crates/ui/src/update.rs`、`mobile/android/.../Updates.kt`、`mobile/ios/.../UpdateChecker.swift` 中的 `onpaik/uulan` 更新源与双架构 macOS 资产名。

---

## 三、每次合并 `upstream` 后的强制自检清单

合并提交前**必须**执行以下核对，全部通过后方可提交与部署：

```bash
# 1. 核对 5 项跨城 VPN 核心调优未被上游覆盖
rg -n "MAX_PAYLOAD: usize = 1200|maxPayload = 1200|DEFAULT_PACE_MBPS: u64 = 60|MIN_MBPS: u32 = 20|MAX_MBPS: u32 = 150|high_rtt_vpn_baseline_does_not_cut_bitrate" \
  crates/core/src/proto.rs \
  host/Sources/UulanAppleCore/Proto.swift \
  crates/host-core/src/udp.rs \
  crates/host-core/src/adapt/pace.rs \
  crates/host-core/src/adapt/controller.rs

# 确认 controller.rs 代码行未恢复 25ms 绝对 RTT 阈值（应无匹配）
! rg -n "\|\|\s*m\.rtt_min_us\s*>\s*25_000" crates/host-core/src/adapt/controller.rs

# 2. 全工作区编译测试与 arm64 跨架构校验
PATH="$HOME/.cargo/bin:$PATH" cargo test --workspace
(cd host && swift build)
PATH="$HOME/.cargo/bin:$PATH" cargo check --target aarch64-apple-darwin -p uulan
```
