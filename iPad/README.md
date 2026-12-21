# QuotaPace · iPadOS

1.1.2（构建 10）使用 SwiftUI、WidgetKit 和 App Intents，最低支持 iPadOS 17。打开 `QuotaPace.xcodeproj`，选择共享方案 `QuotaPace`。工程不依赖第三方包。

## 安装与签名

也可以在 [发布页](https://github.com/Andiedie/QuotaPace/releases) 查找对应版本的 `QuotaPace-iPad-SideStore-1.1.2.ipa`（SideStore 导入包，临时签名），由 SideStore 使用个人团队重新签名。下面的步骤说明从源码在 Xcode 中构建和签名。

1. 在 Xcode 中为 `QuotaPace` 和 `QuotaPaceWidget` 选择同一开发团队。工程没有写入团队标识。应用标识为 `fun.ssoo.quotapace`，扩展标识为 `fun.ssoo.quotapace.widget`。
2. 在两个目标的 Signing & Capabilities 中核对 App Groups 和 Keychain Sharing。两者使用相同的 `Shared/QuotaPace.entitlements`，共享容器为 `group.fun.ssoo.quotapace`，钥匙串访问组为 `$(AppIdentifierPrefix)fun.ssoo.quotapace.shared`。描述文件需要覆盖对应权限。如自行更换标识，请同时修改两个 Info.plist 的 `SharedKeychainGroup`、共享权限文件和 `Shared/Storage.swift` 的容器标识。

## 连接服务器

未连接时，填写 **HTTPS 服务器地址** 和 **Token**，轻点「连接服务器」即可同步。应用会沿用已有连接。

- 请核对服务器地址后再提交。地址可含路径前缀，不能含账号、密码、查询参数或片段。应用拒绝重定向。
- 使用服务器启动时读取的共享 Token，同一个 Token 可供多台设备连接。应用会去掉首尾空白，保留大小写和连字符。去掉首尾空白后，Token 必须由 1 至 256 个可见 ASCII 字符组成，不能含空格。
- 应用向 `POST /v1/pair` 提交 JSON 字段 `token` 和 `device`，自动将 `device` 设为 `iPad`。服务器返回 `token`、`serviceId`、`scopes` 和 `deviceId`。其中 `token` 是可单独撤销的设备凭证，后续同步由应用和小组件使用该凭证完成。

首次同步后长按主屏幕，选择「编辑」→「添加小组件」，搜索 QuotaPace。长按组件可以单独选择视角，并在三个有序槽位中选择最多三家供应商；槽位留空即跳过，重复的供应商只显示一次，三个槽位都留空时按服务顺序显示最多三家。小号显示两家或三家时改用紧凑的三行布局，按优先顺序只保留图标、名称、百分比和进度条，系统字号或实际空间不足时减少行数；只显示一家时保留完整明细。中号、大号的供应商行可打开详情，右上角按钮可同步。系统决定实际刷新时刻。

## 概览与详情

- 轻点整张供应商卡进入详情，Fable 和积分都在同一入口内。宽屏保留概览侧栏，窄分屏可从固定在上方的供应商栏直接返回概览。下拉可同步。旧版 Fable 和积分链接仍可打开对应供应商。
- Claude 详情同时显示通用周额度、Fable 进度与实际可用量。每个账号只出现一次，各窗口分别显示倍率、完整额度用量、重置时间与配速。点按账号可查看读数更新时间、上限与匀速应使用量。
- 七天预测按重置时间排列。通用列表取自 `/v1/forecast` 中对应供应商的事件。Claude 的 Fable 列表独立读取 `/v1/pools/claude` 的 `fable.events`。旧服务器没有该字段时，显示 `nextResetAt` 和 `recoveryPp` 对应的一次变化，空数组表示没有事件。已用视角显示减少的百分点，剩余视角显示增加的百分点，变化值缺失时显示「—」。
- 有 `wallet` 权限时，Codex 概览和详情显示非零积分、有效重置卡张数及最近到期时间。另有 `detail` 权限时，可在同一份账号列表中查看各账号的积分和重置卡，展开账号查看逐张到期时间。账号下方按到期时间列出卡片和归属。旧服务器只提供汇总时保留汇总与日期，不推测卡片归属。
- 积分或卡片缺失、为零时分别省略，两者都没有时整行隐藏。没有到期日的卡片只计入张数。已到期的卡片不计入，距离到期不足 24 小时才用橙色提示。刷新后按 `accountKey` 保持账号展开，隐藏邮箱时卡片归属沿用账号编号。

## 设置

轻点右上角齿轮，在「本机显示」的「关于」中查看 QuotaPace 版本和构建号。未连接或离线时也可查看。

- 「来源」管理 Magpie 网关和 Gemini CLI 总开关。支持多账号的服务器会在总开关下列出「原生 agy」和「agys / 名称」。新账号默认关闭，仅当总开关和账号开关都开启时，服务器才会采集。看到「账号已变化」时，请核对账号后重新开启。
- 轻点 Gemini 账号旁的「编辑」，可修改套餐、5 小时额度和每周额度的上限。两个上限各自留空按 100% 计算，不继承其他账号或旧设置。旧服务器不返回 `geminiAccounts` 时，保留原有的 Gemini CLI 开关和服务器支持的「上限」入口。
- 「自动刷新」只设置「账号状态超过 30 分钟时刷新」，默认 30 分钟，可输入 1 至 1440 的整数。来源和刷新设置在连接到同一服务器的设备间共享。应用通过设备凭证读取 `GET /v1/settings`，使用当前版本提交 `POST /v1/settings`。来源检测不会保存改动。服务器拒绝并发修改时，应用重新载入设置并提示重新编辑。
- 服务器需要支持设置接口，连接需要 `manage` 权限。旧服务器或只读连接仍可查看已授权的额度和调整本机显示。已有连接和 `perspective` 视角偏好可直接沿用。
- 打开「设置」默认进入「本机显示」，窄屏可用顶部分段栏切换设置页。下滑弹窗或轻点关闭图标即可返回原页面。编辑来源、Gemini 账号和刷新阈值时，使用「保存」或「取消」。进入「来源」或「自动刷新」时才读取共享设置。
- 在「本机显示」→「额度视角」切换「已用」或「剩余」。概览、侧栏和明细在百分比前标明当前视角。视角、账号数和外观只保存在此设备。桌面小组件保留各自的供应商和视角选择。
- 在「设置」→「本机显示」中轻点「删除服务器」并确认，可清除这台 iPad 的连接和缓存，返回连接页。取消会保留原连接和数据。删除不影响服务器和其他设备，也会保留本机显示偏好。
- 获得明细权限后，账号行默认按 Magpie 备注显示身份：备注名加粗在前，邮箱以较浅的常规字重跟在后面；没有备注时显示邮箱，缺少邮箱时显示服务器提供的账号标签或备注。在概览或明细顶部轻点眼睛即可把备注名、邮箱和标签一起隐藏，再点带斜杠的眼睛即可恢复。隐藏时按各供应商的原始顺序显示「账号 1」「账号 2」等，Fable 沿用 Claude 的编号。切换页面、分屏或同步时保留当前选择，退出应用后重新启动会恢复显示。
- Claude 和 Codex 的账号、套餐和倍率由 Magpie 管理。小组件只读取汇总，不显示邮箱和积分。

## 数据边界

- 输入框隐藏 Token，提交后立即清空。应用不保存共享 Token，也不将它写入日志。设备凭证仅存入本机共享钥匙串。App Group 文件仅保存汇总快照、本地连接标识、接收时间和离线状态。明细、积分、预测和共享设置只保存在应用内存中。网关密钥只在更换或检测时按需提交，界面不回显服务器中已保存的密钥。应用重新启动后若处于离线状态，仅能查看汇总。
- 应用在前台定期同步，也可以手动同步。普通读数显示「刚刚」「5 分钟前」等相对时间，保留估算、缺失和异常提示。读数时间来自 `observedAt`，同步时间来自本机。服务返回相同版本时只更新同步时间。仅因读数超过刷新阈值时，应用和小组件只显示读数年龄。刷新失败但有历史读数时注明沿用时间，缓存时间未知、登录失效、估算及缺少用量分别提示。
- 5h 窗口尚未使用且没有重置时间时，显示「已用 0%」或「剩余 100%」和「尚未使用」，省略配速和匀速刻度。已有用量却缺少重置时间时，仅在对应窗口说明无法计算配速。七天预测会区分尚无消耗与用量数据不足。
- 首次连接返回 400 或 401 时，请核对服务器地址和 Token。403 表示权限不足。已连接后，数据请求返回 401 时清除本机凭证和缓存，需重新连接。返回 403 时隐藏对应内容。断网保留最近汇总。如需撤销设备权限，请在服务器上操作。
- 原始轨道始终显示已用比例。整池细线表示匀速进度。账号紫线代表实际生效的上限，匀速刻度按该账号上限折算，重置时间未知时隐藏。Fable 实际可用量包含通用周额度的限制。切换至剩余视角会反转配速与恢复差值的符号，颜色含义保持一致。

## 离线测试

在本目录执行以下命令。测试使用临时容器和注入的本地响应，未连接外部服务。

```sh
work=$(mktemp -d "${TMPDIR%/}/QuotaPace.XXXXXXXX")
python3 -B Tests/SurfaceTests.py
swiftc -j 1 -warnings-as-errors Shared/*.swift Tests/Checks.swift -o "$work/checks" && "$work/checks"
xcodebuild -jobs 1 -project QuotaPace.xcodeproj -scheme QuotaPace -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/DerivedData" \
  CODE_SIGNING_ALLOWED=NO build-for-testing
xcodebuild -jobs 1 -project QuotaPace.xcodeproj -scheme QuotaPace -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/Simulator" \
  CODE_SIGNING_ALLOWED=NO build
```

`Tests/Checks.swift` 检查 Gemini 新旧设置、单账号提交和两个上限的显式空值，并用固定时间检查独立权限、零值及缺项隐藏、有效卡计数、过期边界和两种 Fable 预测响应。`Tests/RenderTests.swift` 检查 Gemini 长列表滚动和编辑表单，另保持汇总不变，交换两个合成账号的完整钱包，验证重排、到期、隐藏邮箱、两种视角、横竖屏滚动和 320 点分屏大字号。可将测试进程的 `QUOTAPACE_TEST_IMAGES` 指向其可写的临时目录，导出 `gemini-*.png`、`claude-*.png`、`wallet-*.png`、`mounted-*.png` 和组件渲染图。

在 Xcode 选择独立 iPad 模拟器，按 ⌘U 执行契约与视图渲染测试。联调时检查首次连接、Token 被拒绝、已有连接恢复、断网、权限变更、旋转与窄分屏，并从每种尺寸的桌面组件逐行验证跳转和刷新。模拟器构建无法验证真机签名和系统调度。