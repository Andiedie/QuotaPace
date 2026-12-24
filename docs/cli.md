# QuotaPace 命令行

在 Mac 终端运行 `quotapace` 查看周额度。程序直接使用 Mac 应用的连接、本地保存的设备凭据、视角和账号数量显示设置。查询不会打开菜单栏应用、修改设置、触发采集或写入额度缓存。

## 常用查询

```sh
quotapace
quotapace claude
quotapace codex
quotapace gemini
quotapace opencode-go
quotapace calendar
quotapace --all
quotapace --all --json
```

按供应商查询会显示账号表和七天预测。复制表格里的代号接在供应商后面，例如 `quotapace codex A71C`。代号跟随账号，后四位冲突时会自动加长。也能输入完整邮箱，但终端可能把它记入历史。邮箱重复时请用代号。`--all` 展开所有账号的全部窗口和权益。

进度条填充表示已用，`│` 是匀速位置，`┆` 是低于原始额度的上限。单个账号的进度条用原始额度作刻度。上限 80%、原始已用 48% 时，有效额度已用 60%。红色表示消耗偏快，绿色表示有富余。`—` 表示缺少读数。重置变化按额度池的百分点计算，假设期间没有新增消耗。Fable 的进度条、配速和独立预测使用有效额度：逐账号取 Fable 剩余与通用周剩余的最小值作为可再用余量，加上已用 Fable 容量得到有效额度。全局日历只列通用周额度。

上限来自各来源自己的设置：Claude 和 Codex 读 Magpie 的账号上限；服务器上的 Gemini CLI 在 QuotaPace 的「设置 → 来源 → Gemini CLI」按账号分别设置 5 小时和每周百分比，两项互相独立，留空按 100% 计算。在 Magpie 手动停用的账号不会出现在查询结果、汇总或预测中；系统自动临时停用仍照常显示。

- `--used` 或 `--remaining` 只改变这次的文字输出。剩余视角下，重置恢复 10 个百分点显示 `+10%`，已用视角下显示 `-10%`。
- `--hide-email` 将备注名、邮箱、代号和账号标识一起替换成供应商内的编号，也适用于 JSON、重置卡和日历。编号可能随账号排序变化。向别人分享前建议打开此选项。
- `--no-color` 关闭颜色。重定向、管道和设置了 `NO_COLOR` 的终端默认关闭颜色。
- `--help`、`--version` 不需要联网或读取保存的设备凭据。

## 脚本调用

```sh
quotapace --json | jq '.providers[] | {provider, status, remaining: .weekly.remainingPct}'
quotapace codex --json | jq '.accounts[] | {code, remaining: .windows["7d"].remainingPct}'
quotapace calendar --json --hide-email | jq '.events[] | {at, provider, recoveryPp, owners}'
```

`--json` 在标准输出返回一个 JSON 对象。`schemaVersion` 为 1，`asOf` 是本次计算时间。时间带时区，`readAt` 是实测时间，`cachedAt` 是只有缓存时的时间，`checkedAt` 是快照同步时间。服务器提供的是共用的最早检查时间。百分比字段以 `Pct` 结尾，`paceUsedPp` 是已用减去匀速应使用的百分点，`recoveryPp` 是自然恢复的正百分点。机器字段不跟随显示视角。数值缺失用 `null`，真实零值保留。没有对应窗口时省略该窗口。

| 查询 | 主要字段 |
| --- | --- |
| 默认 | `providers[]` 下的 `provider`、`status`、`weekly`、`fable`、`wallet` |
| 供应商 | 上述字段以及 `accounts[]`、`weekly.events[]` 和适用的 `fable.events[]` |
| 单账号 | `accountKey`、`code`、`email`、`remark`、`plan`、`windows`、`status`、`providerStatus` 和适用的 `wallet` |
| 日历 | `events[]` 按时间排序，`owners` 列出对应账号 |
| 全部 | `providers[]` 包含全部账号和独立预测，`events[]` 是通用日历 |

`windows` 的键为 `5h`、`7d`、`fable/7d` 和 `month`（OpenCode Go 月额度）。每个窗口的 `usedPct`、`remainingPct` 按生效上限折算；`fable/7d` 使用有效额度，`effectiveUsedPct`、`effectiveRemainingPct` 和 `effectiveExpectedUsedPct` 是同一口径的明细；`rawUsedPct` 是原始用量，`capPct` 是生效上限。`wallet.quantity` 是有效卡数，`expiries` 中每张无日期的有效卡保留一个 `null`。过期卡排除。未授予钱包权限时 `walletAllowed` 为 `false`。请用 `accountKey` 跨次关联账号，不要依赖表格行号。

读取成功返回 0。供应商状态可为 `ok`、`auth`、`missing`、`stale`、`partial`、`estimated`，单账号还可能是 `failed`。遇到个别供应商异常时，仍保留其他供应商的数据。查询整体失败时标准输出为空，错误写到标准错误。退出码 2 表示参数错误，3 表示应用设置或授权不可用，4 表示快照或网络错误，5 表示供应商或账号无法唯一匹配。

## 如何判断是否需要处理

`status` 只描述当前对象。查看 `issues[]` 的 `code`、`message`、`affects` 和 `actionRequired`，可选的 `window` 指明额度窗口。单账号查询同时提供 `providerIssues`，方便脚本单独处理来源故障。没有问题时 `issues` 为空数组。

- 成功读取后，窗口原始用量为零且没有重置时间时，`status` 为 `unused`，用量为 0，配速和重置时间为 `null`；不显示无待恢复额度的占位说明。已有时间的零读数照常计算。Claude 的 Fable 窗口用量为零且未返回 Fable 重置时间时，改用同账号通用周额度的重置时间作为周期，按正常零用量窗口输出。
- 有消耗但没有重置时间时，`missing_reset_time` 只影响该窗口的配速和预测。重置后等待新的实测值时显示 `estimated`，并保留估算标记。
- `stale` 可能仅表示读数已超过自动刷新间隔。查看 `refresh_failed`、`source_unavailable`、`login_required` 和 `no_enabled_accounts` 区分刷新失败、来源不可用、需要登录和没有启用账号的情况。不要仅凭 `stale` 触发登录或重试。
- 账号都在 Magpie 手动停用时，供应商 `status` 为 `missing`，`issues` 包含 `no_enabled_accounts`（没有启用的账号），`accountCount` 为 0。

在支持 [agys](../Server/README.md#gemini-profiles) 的采集服务器上，`quotapace gemini --json` 仍读取同一个 Gemini 额度池。`accounts` 仅包含已启用且去重后的账号。`gemini_partial` 表示部分入口缺少可计入的读数；`refresh_failed` 表示刷新未成功，可能包含上次实测值。请在来源设置中检查登录和启用状态。CLI 不读取 OAuth 文件。

## 数据来源与安装

服务器模式每次只请求一次 `GET /v1/mac`，沿用应用已有的明细权限。授权失败时不回退到旧数据。应用退出后仍能查询。本地模式只读应用最近保存的快照，快照不保存邮箱，可用代号查询。同一供应商有多个本地来源时，按供应商查询的 JSON 用 `providers[]` 分列各来源。

命令入口 `scripts/quotapace` 调用 `~/Applications/QuotaPace.app/Contents/MacOS/QuotaPace --cli`。首次安装时，将 1.6.0 或更高版本的应用放入 `~/Applications`，再把入口安装到 `PATH` 下的 `~/.local/bin/quotapace`。设备凭据和网关密钥保存在 `~/.config/quotapace/secrets.json`（权限 `0600`），不需要钥匙串授权。命令没有单独的登录或配置步骤。
