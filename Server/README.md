# QuotaPace Server

QuotaPace 在运行 Magpie 的 Linux 主机上收集订阅用量，供已连接的设备查看。服务只监听 `127.0.0.1:3436`。运行管理命令需要使用部署服务的同一 Linux 用户。

## 运行前

- Python 3.9 或更高版本、systemd 用户服务、可用的 `~/.local/bin/magpie`。使用已有 Magpie 的本机额度卡接口。要确保用户退出 SSH 后服务继续运行，需要主机支持该用户的常驻服务。
- 如果使用 Gemini，请先安装官方 `~/.local/bin/agy`，本人在服务器终端登录 Google 订阅。Linux 后台与首次登录必须使用同一存储方式。示例用户服务采用官方 CLI 的文件存储选项，适用于没有图形密钥环的专用主机。请限制用户目录权限。已有其他登录方式时先核对，不要复制浏览器或令牌文件。
- 启动前运行 `python3 -m unittest -v`。测试使用临时目录和虚构数据。`sh install.sh` 安装个人服务，创建接口与采集定时器。在同一目录明确执行 `sh install.sh --update` 可更新已有部署。更新会重启 QuotaPace，保留账号与连接状态。

## 配置连接

HTTP 服务每次启动时先读取环境变量 `QUOTAPACE_TOKEN`。未设置时读取 `$XDG_CONFIG_HOME/quotapace/token`，默认位置为 `~/.config/quotapace/token`。文件只写一行 Token，无需变量名或引号。可用 1 到 256 个可见 ASCII 字符，区分大小写，不能含空格。建议用随机生成的 32 字节密钥。空值或格式错误会阻止启动。两处都未配置时，旧版邀请仍可用，Token 登录关闭，数据接口仍需授权。

首次安装可用以下命令创建私有文件。文件已存在时命令会停止。已安装的用户只需重启读取接口，定时采集照常运行。

```sh
(
  set -euC
  umask 077
  folder=${XDG_CONFIG_HOME:-$HOME/.config}/quotapace
  mkdir -p "$folder"
  python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > "$folder/token"
  systemctl --user restart quotapace.service
)
```

若用环境变量，请将变量传给运行 `serve` 的进程。例如在 `systemctl --user edit quotapace.service` 的 `[Service]` 段指定 `EnvironmentFile=%h/.config/quotapace/server.env`，在权限为 `0600` 的文件中设置 `QUOTAPACE_TOKEN`，然后重启。该变量优先于单行文件。请勿把 Token 放进网址、命令参数、公开仓库或网页资源。

在 Mac、Android 或 iPad 填写 HTTPS 根地址和同一个 Token。网页版预填当前站点地址。登录后可以访问概览、预测、带邮箱的账号明细、积分和重置卡。设备单独保存登录凭据。修改 Token 后重启 `quotapace.service`，通过旧 Token 登录的所有设备需要重新连接。撤销单台设备只结束该次连接，持有共享 Token 的人仍可再次登录。离线设备可能暂时保留旧快照。

```sh
~/.local/bin/quotapace status
~/.local/bin/quotapace devices
~/.local/bin/quotapace revoke DEVICE_ID
```

旧版通过邀请建立的授权保留原权限，独立于共享 Token，仍可按设备编号撤销。仅旧版客户端需要 `quotapace invite --scope detail` 生成一次性邀请。

在 HTTPS 反向代理中将本服务独立域名的 `/v1/pair`、`/v1/summary`、`/v1/pools/claude`、`/v1/pools/codex`、`/v1/pools/gemini`、`/v1/pools/opencode-go`、`/v1/forecast`、`/v1/mac`、`/v1/settings`、`/healthz` 转发给回环端口。禁止缓存、禁止记录请求头或连接请求体，外部不得直接访问内部端口。公开的 `/healthz` 只确认 HTTP 服务在运行。采集是否成功需通过已授权的概览或 `status` 查看。

## 共享设置

各端共享来源、Gemini CLI 上限和自动刷新时间，外观与额度视角保存在设备上。Claude、Codex 和 OpenCode Go 的账号启用状态和额度由 Magpie 管理；OpenCode Go 以 Magpie 的账号密钥和 provider 级额度卡为准，显示 5 小时、7 天和月额度三个窗口。QuotaPace 根据上游套餐计算 Claude、Codex 的倍率；Gemini CLI 的 5 小时和每周额度百分比上限存于当前共享设置，两项独立，留空按 100% 计算。在 Magpie 手动停用的账号会从快照、列表、积分和预测中隐藏；系统自动临时停用不受影响。agys Profile 在 Gemini 账号明细中显示 Profile 名加邮箱。账号明细直接显示邮箱，没有邮箱时显示简短编号。能查看明细的设备都能看到邮箱，分享截图前请遮挡。

默认只读。仅在共享 Token 由可信管理者持有时，才在 `quotapace.service` 的 `[Service]` 段加入 `Environment=QUOTAPACE_MANAGE=1`。重启服务后，用同一地址和 Token 新建的连接会获得 `manage` 权限。原来的连接和邀请保留原权限。需要新权限时，在当前设备的设置中选择「删除服务器」并确认，再用原地址和 Token 连接。移除变量并重启会立即关闭管理接口。需要永久撤销已发权限时请撤销对应连接或轮换 Token。

- 内置来源使用服务器本机的 Magpie。可以暂停、改名或选择供应商。其他来源使用可通过公网 IPv4 访问的 HTTPS 网关，填写根地址、可选转发前缀、网关密钥和供应商。检测读取一次额度卡列表，不保存草稿。新增、停用或移除一个来源不改变其他来源的设置。Gemini CLI 可在「来源」启用或暂停，并分别设置 5 小时和每周百分比上限（0.01 至 100，最多两位小数；留空按 100）。
- 网关密钥仅写入服务器用户的 `settings.json`，文件权限为 `0600`，路径与私有快照同目录。客户端只收到 `hasKey`。同地址留空保留原值，变更地址需重新填写或明确清除。此文件含机密，禁止公开、提交或打入客户端包。
- 自动刷新只设置一个时长。以 30 分钟为例，刚同步到 20 分钟前的读数时，还会继续使用这条读数。等到实测时间距现在超过 30 分钟，采集端才会向对应来源请求刷新。缺少读数时主动补取。此设置不会改变上游账号或消耗重置卡。
- 原生端用 `GET /v1/settings`，浏览器用 `GET /web/settings`。返回 `revision`、`sources`、`geminiEnabled`、`geminiCaps` 和 `refresh`。向同一路径提交 JSON 时带上当前 `revision` 和 `action`，浏览器还须带 `deviceId`。`source` 和 `test` 带 `source` 对象，`remove` 带 `id`，`gemini` 带布尔值 `enabled`，`geminiCaps` 带同时包含 `5h`、`7d` 的对象（数值为 0.01 至 100，或 `null` 表示 100），`refresh` 带 `"refresh":{"staleMinutes":30}`，分钟数是 1 至 1440 的整数。旧版的账号管理请求会被拒绝。收到 `409` 时重新加载，`422` 表示来源检测失败。

<a id="gemini-profiles"></a>
## Gemini 多账号（可选）

1. 由运行采集服务的同一 Linux 用户安装 [agys 0.2.0 或更新版本](https://github.com/Andiedie/agys/releases/latest) 和该版本支持的官方 `agy`，路径分别为 `~/.local/bin/agys`、`~/.local/bin/agy`。原生 `agy` 不改名。没有 agys 时仍按原方式采集。
2. 在该用户的终端执行 `agys doctor`，再用 `agys add work --no-browser` 登录额外账号。用 `agys ls --json` 检查本地状态。`saved` 只表示存在非空凭据文件。凭据由官方客户端保存在服务器本地，排除 `~/.agys` 的同步和备份。不要把登录文件上传到 QuotaPace。
3. 保持 Gemini CLI 总开关开启。定时采集约每分钟离线发现一次 Profile。重新打开有管理权限的「设置 → 来源 → Gemini CLI」，选择 Profile，启用并按实际订阅选择套餐。Profile 名称对管理者可见，不要使用敏感名称。未启用的 Profile 不发起登录状态或用量查询。停用不退出 Google 账号。
4. 各入口独立计时、重试和保存上次读数。依据 `login --status` 返回的邮箱去重（不区分大小写），先用原生入口，再按 Profile 名称排序。只有首个入口贡献额度；同一邮箱下的组织空间不能区分。身份不明时不新增计数。更换账号后旧数据退出汇总，需重新确认套餐和上限并启用。套餐无法由用量推断，未知时可能无法计算合计。删除 Profile 后下次成功发现会移除其读数；工具暂时不可用时保留旧读数并标记异常。

启用多账号的服务端在管理接口额外返回 `geminiAccounts`。用 `action: "geminiAccount"` 提交单个入口，附带当前 `revision`、返回的 `id`、布尔值 `enabled`、`plan`（`unknown`、`pro`、`ultra`、`ultra-5x` 或 `ultra-20x`）和 `caps`（`5h`、`7d` 两个键都必需，值可为 `null`）。浏览器还需 `deviceId`。`geminiCaps` 继续对应原生账号。设置响应不包含账号邮箱和凭据。

## 采集与读数

- 定时器约每分钟检查 Magpie 缓存。只有实测读数已超过设定时间或数据缺失的启用账号才会触发额度查询。按来源从最旧的读数开始，每个来源最多同时刷新两个账号。外部网关需支持相应的刷新请求，账号状态和额度上限以网关实际提供的数据为准。Gemini 由 `agy` 使用同一时长独立查询。
- 客户端同步读取服务器快照。`observedAt` 是最早实测时间，`checkedAt` 是采集端上次检查时间，`generatedAt` 是计算时间。来源失败时保留最近成功的读数。经过重置时间尚无新实测值时标记估算。七天重置列表按时间显示每次恢复幅度，已用减少，剩余增加。
- 默认时长 30 分钟。旧设置中的 `staleMinutes` 与来源保留，旧账号开关、账号上限和倍率覆盖不再生效；旧 Gemini 账号默认加池覆盖会迁移为当前 5 小时和每周两项的有效值。旧版 Magpie 只标识 `team` 时，沿用已核实的席位类型。`agy` 的用量报告无法区分套餐，迁移时原生入口保留服务器原有的 Gemini 套餐信息与上限。
- 权限和含有邮箱的私有快照默认位于 `~/.local/state/quotapace/`，只允许部署用户读写。禁止公开、提交或打入客户端包。概览、预测和设置响应不包含账号邮箱。

## HTTP 接口

`POST /v1/pair` 接收 JSON 字符串字段 `token` 和可选的 `device` 标签，返回 `serviceId`、`deviceId`、`token` 和 `scopes`。响应中的 `token` 为独立的设备凭据，后续请求用它做 HTTP Bearer 认证。`401` 表示需重新连接，`403` 表示当前设备没有此项权限。连接成功后，服务器只持久保存设备令牌的摘要。

`GET /v1/summary` 返回按 Claude、Codex、Gemini、OpenCode Go 排序的 `pools`。各比例用 0 至 100 的数值表示，配速用百分点，未知值为 `null`。时间用 UTC ISO 8601。`GET /v1/pools/{id}` 返回账号额度窗口与可选钱包信息；OpenCode Go 的窗口键包含 `5h`、`7d` 和 `month`。`GET /v1/forecast` 按时间返回未来七天的重置。`GET /v1/mac` 提供兼容 Mac 客户端的 Swift Codable 格式，此接口时间按 2001 年起的秒数表示。

### Claude 重置预测

`GET /v1/pools/claude` 和 `/web/data` 的 `details.claude` 在有 Fable 读数时返回 `fable.events`。Fable 的 `usedPct`、`remainingPct`、`expectedUsedPct`、`paceUsedPp` 和 `events` 使用有效额度：逐账号已用 Fable 容量加上 Fable 剩余与通用周剩余中的较小值；`usableFablePct` 是有效剩余比例。账号窗口另含 `effectiveUsedPct`、`effectiveRemainingPct`、`effectiveExpectedUsedPct` 和 `effectivePaceUsedPp`。每项事件含 `at`、`recoveryPp` 和 `afterUsedPct`，按七天内的重置时间升序排列，只在重置后真实可用余量增加时出现。`/v1/forecast` 只汇集各供应商的通用额度事件。客户端按 `recoveryPp` 显示变化量。连接旧服务器时，如缺少 `fable.events`，可用 `fable.nextResetAt` 和 `fable.recoveryPp` 显示下一次重置。

### Codex 账号钱包

`GET /v1/pools/codex` 与 `/web/data` 中的 `details.codex` 使用相同字段。`detail` 权限允许查看 `accounts[].accountKey`。这个不透明标识用于在刷新和排序后定位同一账号，不能用邮箱或行号代替。`wallet` 权限允许同时查看汇总和各账号的钱包。没有该权限时，汇总 `wallet` 为 `null`，账号行省略 `wallet`。旧服务器可能只返回汇总，此时客户端保留汇总，不猜测归属。

- `accounts[].wallet.credits` 是该账号的余额。`quantity` 是仍可用的重置卡数量。`0` 表示已确认用尽，`null` 表示未知。
- `expiries` 按 UTC 到期时间升序排列，每张可用卡对应一项。已到期的卡不计入，有卡但日期未知时在末尾保留 `null`。不会返回上游卡片标识。
- 汇总 `wallet` 保留原有的 `credits`、`expiries` 和 `partial`，增加 `quantity`、`creditsPartial` 和 `cardsPartial`。各自只合计有读数的账号，全部未知时数值为 `null`。`partial` 表示至少一项不完整。仅缺少某张卡的日期不影响张数统计。
- `/v1/mac` 沿用原有格式，客户端按相同的时刻扣除过期卡。概览、预测和桌面组件不展示钱包或账号标识。

## 可选的网页入口

按 [Web 部署说明](../Web/README.md) 在同一 HTTPS 域名提供静态文件和浏览器接口。浏览器发出请求时需要 `X-QuotaPace: web`，写请求还需同源 `Origin`。`POST /web/pair` 接受 `token` 和可选的 `device`，只通过安全的 HttpOnly Cookie 保留浏览器凭据。`GET /web/data` 从同一份快照返回范围内的概览、预测和明细。`POST /web/logout` 接受当前 `deviceId`，撤销此浏览器授权。旧客户端仍可在这两个登录接口提交 `code` 和 `device`。

## 停用

先从反向代理移除本站点，再执行 `systemctl --user disable --now quotapace-collect.timer quotapace.service`。已启动的一次性采集任务可用 `systemctl --user stop quotapace-collect.service` 停止。保留私有状态与配置后可以恢复原来的设备连接。
