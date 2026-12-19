# Changelog

## 1.9.2 — 2026-12-19

- “电池与供电”在每个未充电和慢充原因码旁显示中文说明。说明随实测功率和系统状态更新，无法确认的原因会给出核对方法。
- 原始码可选中复制。短说明与数字并排，长说明换行。没有档位或非零原因码时，隐藏空的诊断区。

## 1.9.1 — 2026-12-18

- 增加“连续运行”，关闭面板后保持所选档位。由运行中的应用维持控制，睡眠、退出、失联、热保护或手动停止后交还系统。
- 增加 70% 的 20 秒试转、已运行时长、实时状态和独立的自动模式恢复按钮。
- 修复模式写入后立即回读旧状态造成的误判。按每只风扇复查模式和目标，恢复时主动交还触及的风扇，并连续核对自动模式。保留提速失败提示。
- 增强服务改为 XPC v4。旧构建需要从右键菜单选择“启用或更新增强采样…”授权更新一次。

## 1.9.0 — 2026-12-18（并入 1.9.1 发布）

- 通用包包含 arm64 和 x86_64 两种架构，部署目标为 macOS 13。桌面机隐藏电池专用选项，缺少能量计数时优先显示应用 CPU 占用。
- 固定菜单栏宽度、弹窗尺寸和页脚位置。概览从 420 × 660 缩至 396 × 495 点，增加风扇转速、曲线时间范围、悬停读数和五个快捷入口。
- 打开与关闭界面只调整本地刷新频率，避免反复启动增强服务。服务缺失或版本不匹配时保留标准采样，升级用户可在右键菜单主动更新一次。
- 增加应用排行、搜索、暂停和正常退出确认。应用 CPU 平均功率按可识别进程的能量差估算，支持部分覆盖标记和退出前身份复查。
- 增加近 5 分钟温度趋势与风扇定时提速。兼容的一至两只风扇的 Apple 芯片 Mac 可设置 70%、85% 或 100%，限时 5、10 或 15 分钟。增强服务 XPC v3 负责能力检查、回读、停止和异常恢复。
- 在 M1 Pro 上验证只读数据和实际弹窗，用 Rosetta 验证 Intel 程序启动。风扇写入、回滚和保护逻辑经过模拟，其他物理机型和实际提速待验证。

## 1.8.0 — 2026-12-18（并入 1.9.1 发布）

- 新增菜单栏功率选择。右键可切换整机功耗、适配器输入或带正负号的电池净功率。
- 新增接电统计与最近 15 分钟电池曲线，分开统计充入和输出，显示有效观测时长。
- 增加独立的充电达标提醒，目标为 50%–100%，默认关闭。由系统管理充电上限。
- 重绘 SVG 图标、环形电量表和能量流向，调整深浅外观、详情导航和设置布局。
- 修复 CPU 能量计数器延迟更新造成的大量零值和功耗尖峰。macOS 27 上优先使用已识别的 AppleCLPC CPU 计数器，其他机型按可用通道读取。
- 修复电量缺失误显示 0%、拔电后残留接电状态、异步输入与负载差值被误判为电池功率等问题。保留真实零值。
- 继续读取 1.7.0 历史和电池档案。升级后需要从右键菜单主动更新增强采样服务，标准采样可直接使用。

## 1.7.0 — 2026-09-23

- 将详情整理为“活动与读数”“历史与任务”“电池与散热”“设置与节能”四页，增加外观选择与菜单快捷键。
- 增加两次任务的能耗、耗时、有效覆盖率和平均功率比较。
- 增加最近 90 天的电池健康摘要和最多 180 条睡眠记录；睡眠耗电明确标注为端点估算，原始电量／容量／循环数缺失时保留未知，不回填为 0。
- 增加风扇当前、目标、上下限转速与模式的只读显示，保留真实 0 RPM；充电上限使用系统设置入口。
- 将历史及电池档案的紧凑 JSON 编码、原子保存移到串行后台队列，退出时等待最新快照写完；保留损坏档案副本。
- 增强服务升级为 XPC v2，支持 2／5／10 秒白名单采样档位，以及用户主动操作的电池／接电低功耗模式切换与回读确认。自动启动和重连不发起安装授权。
- 补充通知偏好、后台保存、原始电池字段、风扇和 helper 策略回归，以及隔离数据目录、明暗界面渲染和 Debug 生命周期集成检查入口。

低功耗设置已覆盖模拟执行、参数限制和回读失败等测试；本轮未实际执行 root 写设置验证。不同机型、真实睡眠唤醒和管理员写入仍需单独验收。

## 1.6.0 — 2026-09-22

- Correct signed battery flow, including AC plus battery supply; preserve genuine idle zero and avoid classifying asynchronous SMC residuals as charging.
- Use continuous IOReport energy deltas with per-domain availability and reset/recovery handling.
- Keep raw readings, source windows and history separate from visual budget adjustments; replace invented component allocations with an unattributed residual.
- Add charging diagnostics, memory pressure/Swap, native CPU/GPU process activity, network/disk rates and active sleep assertions.
- Add bounded local history, task energy estimates, CSV/JSON exports, and opt-in sustained-condition notifications.
- Add adaptive sampling, sleep recovery, enhanced-stream stall recovery, and macOS27 MetricKit/StateReporting self-diagnostics.
- Include Stats and macmon reference licenses with the existing MIT notices.


## 1.5.4 — 2026-09-21 (local build)

- Automatic startup now connects silently. Installation/update authorization is available only through the explicit context-menu action.
- Allow up to 16 connection attempts for a matching helper during cold login. Exhausted connection retries no longer trigger reinstallation.
- Check the installed client identity as well as the helper binary, so an app-only update is detected before XPC retries.
- Invalidate queued reconnects across stop/restart and ignore duplicate enhanced-start requests without corrupting model state.
- Add production-runner regression tests and a read-only `--diagnose-startup` snapshot.


## 1.5.3 — 2026-08-07

- Fixed charging power being understated because AppleSMC `PPBR` was
  incorrectly treated as a bidirectional battery-flow magnitude; `PPBR` is now
  used only for battery discharge.
- Kept adapter input, system load and battery charge from the same
  `PowerTelemetryData` sample together, so the energy-flow diagram preserves
  `adapter input = system load + battery charge` instead of mixing asynchronous
  readings.
- Added AppleSMC `PDTR - PSTR` as the live fallback, cross-checked it against
  independent whole-pack power, derived a missing third leg from the remaining
  two values, and briefly retained the last coherent tuple across partial frames.
- Limited `CHCC` to corroborating charging state rather than supplying battery
  watts, while retaining public power-source and IORegistry state as the
  authoritative direction signals.
- Separated the adapter's real-time input voltage, current and power from its
  negotiated voltage/current ceiling, and labeled the latter as a negotiated
  maximum rather than live consumption.

## 1.5.2 — 2026-08-06

- Reconciled raw AppleSmartBattery flags with the public IOPowerSources state,
  `AppleRawExternalConnected`, charger activity and the known SMC `CHCC`
  signal, so cable and charging transitions no longer depend on one lagging
  boolean.
- Added an IOPowerSources change watcher for immediate refresh when AC power or
  charging state changes, while retaining the regular two-second sample loop.
- Made live SMC `PPBR` the preferred battery-flow magnitude and stopped using
  the charger's single-cell voltage as the primary whole-pack power estimate.
- Kept active charging ahead of a stale full flag, while suppressing `CHCC`
  residue when the system has already confirmed a fully charged battery.
- Restored the percent sign in the main battery rail and added explicit
  “正在充电 · 充入 xW”, “电池输出” and “已接电源 · 未充电” states.
- Rebuilt the battery branch as a directional flow: charging uses a green
  left-pointing arrow into the battery, discharge points toward the system,
  and an idle/full battery leaves only a thin neutral connection.
- Extended the charging preview to exercise the complete main panel instead of
  tinting only the menu-bar icon, and added six battery-state regression tests.

## 1.5.1 — 2026-08-01

- Expanded the native system About panel with a polished project summary
  containing the GitHub repository, live version/build metadata, an explicit
  dependency statement, five open-source acknowledgements, and bundled full
  license documents.
- Accepted complete XML plist documents as immediate powermetrics frame
  boundaries in addition to NUL delimiters. This removes the one-frame startup
  delay seen when macOS prefixes each frame with NUL and prevents a healthy
  enhanced stream from racing the startup watchdog.
- Kept an immediately decoded first frame even when it arrives before the XPC
  start reply, and prevented that later reply from downgrading active sampling
  back to its startup state.
- Fixed intermittent CPU-power disappearance when `powermetrics` publishes a
  zero or partial `cpu_power` frame while CPU activity remains nonzero.
- Added the same-frame `cpu_energy / elapsed_ns` average-power fallback used by
  established Apple Silicon monitors, covering CPU, GPU and ANE domains.
- Added a combined-package residual, standard IOReport value and conservative
  local estimate as ordered CPU fallbacks instead of letting a zero enhanced
  field suppress every lower-priority source.
- Reconciled CPU and GPU together when asynchronous candidates exceed their
  shared system budget, so GPU evaluation order no longer makes only CPU vanish.
- Switched the privileged plist stream to unbuffered output, paired guarded
  immediate-sample requests with explicit flush signals, and extended the cold
  startup safety window so a delayed first frame does not disable enhancement.
- Added eight host-free regression tests for plist energy conversion, zero and
  partial frames, fallback priority, invalid intervals and budget allocation.

## 1.5.0 — 2026-07-31

- Rebuilt the main energy-flow graphic around continuously weighted ribbons
  and dedicated label-safe destination nodes, so low-power branches no longer
  overlap, clip, or hide text as values change.
- Reworked the adapter and battery presentation into compact independent nodes
  and removed visible measured/estimated/approximation markers from the app UI.
- Enumerated the complete local AppleSMC capability table at startup while
  mapping only independently known read-only keys into the product UI.
- Preserved missing, unsupported, failed, and real zero-value SMC outcomes;
  added safe numeric decoding for float, integer, and fixed-point SMC types.
- Added direct Wi-Fi and USB rail support when the corresponding known SMC keys
  exist, while retaining dynamic residual allocation when a rail is absent.
- Increased the IOReport energy-delta window from 100 ms to 500 ms after
  device testing reproduced zero frames and misleading one-frame GPU spikes;
  continuous live QA now keeps CPU/GPU branches stable and power-balanced.
- Added a same-frame physical budget guard: a clearly impossible standard GPU
  sample falls back to the latest recent valid value, an impossible enhanced
  GPU sample falls back to the standard channel, and CPU/display values are
  bounded before the residual branch is calculated.
- Fixed enhanced sampling incorrectly timing out before `powermetrics` produced
  its first complete sample on a cold launch.
- Added initial-sample signalling, stale-child reconciliation, bounded session
  handoff retries, and durable XPC callback ownership for reliable relaunches.
- Avoided permanently marking a known SMC key missing unless the complete,
  uncapped `#KEY` index walk succeeded without a single enumeration failure.

## 1.4.1 — 2026-07-31

- Fixed “登录时启动” on a clean installation: `.notFound` now performs the
  initial `SMAppService.mainApp.register()` call instead of being treated as a
  terminal path error.
- Added explicit pending-approval state, a direct shortcut to Login Items
  settings, delayed status refresh, and clearer errors for registration races.
- Replaced the empty “其他功耗分项” state with a live 4–6 item estimate that
  reacts to system load, memory bandwidth, chip activity, and fan speed.
- Kept directly readable ANE/DRAM/media/ISP/Fabric/PCIe channels separate from
  estimated items; every modeled value is marked with `≈` and the modeled sum
  is bounded by the residual “other” power budget.
- Verified the expanded 420-point panel with six estimate cards and no text
  overflow.

## 1.4.0 — 2026-07-31

- Added dynamic CPU, GPU, display, and residual-power branches whose widths,
  labels, and terminal caps adapt to live power values.
- Added conservative CPU-power fallback estimation when a privileged
  `powermetrics` field is unavailable.
- Kept every flow label inside its animating ribbon, including the
  secondary battery path.
- Compact menu-bar battery now places the number inside the icon, omits the
  percent sign and separator gap, and turns green only while charging.
- Added a narrowly scoped launchd root helper so the same 1.4.0 binary needs
  administrator approval only once, including across relaunches and reboots.
- Added fixed-path staging, identifier plus CDHash validation, client UID
  validation, and a three-method XPC API with no arbitrary command surface.

### Known limitations

- Apple Silicon and macOS 13 or newer are required.
- The downloadable build is hardened ad-hoc signed but not Apple notarized.
- Rebuilding or upgrading changes the exact CDHash and requires one new
  approval. Stable cross-version identity requires Developer ID signing,
  notarization, and migration to `SMAppService`.
