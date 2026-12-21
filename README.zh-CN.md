<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>

<h1 align="center">
  <img src="docs/images/icon.png" width="76" alt=""><br>
  QuotaPace
</h1>

<p align="center"><strong>还剩多少额度，什么时候重置？</strong><br>
在浏览器、Mac 菜单栏、iPad 和 Android 桌面查看 Claude、Codex、Gemini 和 OpenCode Go 的额度与消耗配速；一个共享服务端让各端保持同步。</p>

<p align="center">
  <a href="https://github.com/Andiedie/QuotaPace/actions/workflows/ci.yml"><img alt="macOS CI" src="https://github.com/Andiedie/QuotaPace/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Andiedie/QuotaPace/commits/main/"><img alt="主分支最近提交" src="https://img.shields.io/github/last-commit/Andiedie/QuotaPace/main?label=updated&amp;color=276e78"></a>
  <a href="https://github.com/Andiedie/QuotaPace/releases/latest"><img alt="最新可下载版本" src="https://img.shields.io/github/v/release/Andiedie/QuotaPace?label=release&amp;color=286895"></a>
</p>

<p align="center"><a href="#多端支持"><strong>多端支持</strong></a> · <a href="#安装">安装</a> · <a href="#首次使用">首次使用</a> · <a href="https://github.com/Andiedie/QuotaPace/issues">问题反馈</a></p>

<p align="center">
  <img width="398" src="docs/images/overview.png" alt="Codex、Claude、Fable 和 Gemini 的剩余额度、配速和下次重置时间">
  <img width="330" src="docs/images/windows.png" alt="深色模式下两个 Claude 账号的备注名加粗显示在浅色邮箱前，并列出 5 小时、7 天和 Fable 额度及重置预测">
</p>

<p align="center"><em>macOS 截图使用示例账号和额度。</em></p>

## 多端支持

QuotaPace 由 Web、macOS、iPad、Android 四个客户端和一个共享服务端组成。四端读取同一份服务器快照，桌面小组件也保持同步；Mac 还可以直接读取本机 Magpie 来源。

| 客户端 | 功能 | 系统要求 | 获取方式 |
| --- | --- | --- | --- |
| [Web](Web/) | 可安装的 PWA，电脑、平板和手机浏览器都能用 | 现代浏览器和 HTTPS 服务端 | 自行部署 `QuotaPace-Web-1.7.1.zip` 或 [`Web/`](Web/) |
| macOS | 菜单栏应用、完整窗口、设置和命令行 | macOS 13 及以上，Apple 芯片 | 下载 `QuotaPace-1.7.1-arm64.zip`，或从源码构建 |
| iPad | 原生应用和桌面小组件 | iPadOS 17 及以上；SideStore 或个人签名 | 下载 `QuotaPace-iPad-SideStore-1.1.1.ipa`；见 [iPad/README.md](iPad/README.md) |
| Android | 原生应用和桌面小组件 | Android 8.0 及以上 | 下载 `QuotaPace-Android-1.1.1-debug.apk`；见 [Android/README.md](Android/README.md) |
| [服务端](Server/README.md) | 为所有客户端和小组件提供共享快照 | 带 Python 3.9+ 和 Magpie 网关的 Linux 主机 | 按 [`Server/`](Server/README.md) 部署 |

先部署一次 [QuotaPace Server](Server/README.md)，启动时配置一个共享 Token。Web、Mac、iPad 和 Android 都填同一服务器地址与 Token，四端和桌面小组件就会读取同一份快照；网页版可添加到主屏幕。Mac 原有的本机来源继续可用。服务端启用 `QUOTAPACE_MANAGE=1` 后，新的共享 Token 连接可以在四端管理来源和自动刷新时间。Claude、Codex 和 OpenCode Go 的账号及额度在 Magpie 管理；Gemini CLI 的 5 小时和每周百分比上限在 QuotaPace 的设置中调整。OpenCode Go 显示 5 小时、7 天和月额度，月额度不是可调上限。在 Magpie 手动停用的账号不会出现在 QuotaPace。已有只读连接保持原权限。

**Gemini 多账号。** 在采集服务器上把 [agys 0.2.0 或更新版本](https://github.com/Andiedie/agys/releases/latest) 和 `agy` 安装在同一目录，用 `agys add work --no-browser` 登录。下一轮采集后，在「设置 → 来源 → Gemini CLI」启用新发现的 Profile，选择套餐，分别设置 5 小时和每周上限。新 Profile 默认关闭。不安装 agys 仍可使用原生账号。额度列表中的 agys 账号以 Profile 名加邮箱显示，样式与 Magpie 备注名加邮箱一致；原生 agy 只显示邮箱。[配置与隐私说明](Server/README.md#gemini-profiles)

<p align="center">
  <img width="482" src="docs/images/gemini-accounts.png" alt="Mac 上的 Gemini CLI。原生账号和 agys Profile 可分别启停、选择套餐和设置上限">
</p>

**Claude 还剩 28%**。红色的 `-14%` 表示比匀速预期多用了 14 个百分点。点开 Claude，能看到两个账号的周额度分别还剩 6% 和 50%。明天第一个账号重置时，剩余额度会增加 **47 个百分点**。

## 安装

各端安装包都在 [v1.7.1 发布页](https://github.com/Andiedie/QuotaPace/releases/tag/v1.7.1) 的附件里，每个包都有对应的 `.sha256` 文件。下载后在目录中运行 `shasum -a 256 -c <文件名>.sha256`，看到 `OK` 再继续。

### Web

自行部署网页版：下载 `QuotaPace-Web-1.7.1.zip`，把文件解压到 `/srv/quotapace/`，并按 [Web/README.md](Web/README.md) 配置服务端。部署完成后用自己的服务器地址在浏览器打开，再用服务器 Token 连接；iPad 或 Android 可在浏览器菜单里选「添加到主屏幕」安装为 PWA。

### macOS

Apple 芯片版下载 `QuotaPace-1.7.1-arm64.zip`（macOS 13 及以上），校验后解压并移入 `~/Applications`。应用使用本地临时签名，未经 Apple 公证；如果 macOS 阻止打开，请阅读 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)。

从源码构建时，安装 Xcode 或 Xcode 命令行工具后执行：

```sh
git clone https://github.com/Andiedie/QuotaPace.git
cd QuotaPace
sh build.sh
open build/QuotaPace.app
```

### Android

下载 `QuotaPace-Android-1.1.1-debug.apk`（Android 8.0 及以上）。这是调试签名包，安装时允许浏览器或文件管理器安装应用。打开应用连接服务器后，再从系统桌面添加小组件。构建和验证步骤见 [Android/README.md](Android/README.md)。

### iPad

下载 `QuotaPace-iPad-SideStore-1.1.1.ipa`（iPadOS 17 及以上）。这是使用临时签名的 SideStore 导入包，不是 App Store 或 TestFlight 版本；用 SideStore 以个人团队重新签名，或按 [iPad/README.md](iPad/README.md) 在 Xcode 中构建。打开应用连接服务器后，再从系统桌面添加小组件。

### 服务端

在 Linux 主机按 [QuotaPace Server](Server/README.md) 部署，配置共享 Token，并让所有客户端连接它的 HTTPS 地址。

## 首次使用

**使用服务器**　填写 HTTPS 根地址和 Token。地址无需加 `/v1`，网页版会自动填入本站地址。Mac 用户在「设置 → 来源」点「连接服务器」。在设置里点「删除服务器」并确认后，只有这台设备会移除连接，Mac 会自动恢复原来的本机来源。iPad 和 Android 用户先在应用内连接服务器，再从系统桌面添加小组件。

在设置的「额度视角」里选择「已用」或「剩余」，每台设备单独保存。点击 Mac 菜单栏图标打开概览，点齿轮或按 ⌘, 打开设置。

**在 Mac 上直接读取 Magpie**

1. 点菜单栏图标，打开「设置 → 来源」。本机默认地址是 `http://127.0.0.1:3425`。点「编辑」可以修改地址，点「添加来源」可以连接远端 HTTPS 网关。
2. 如果网关需要鉴权，填入网关密钥。修改后点「保存并检测」，勾选想看的供应商。
3. 在「菜单栏」页拖动供应商调整顺序。每家供应商右侧可勾选「菜单栏」，最多勾选 3 项，菜单栏图标按列表顺序显示这些项；未勾选的仍保留在弹窗里。全部不勾选时只显示 QuotaPace 图标。

<details>
<summary>查看来源设置、菜单栏排序和账号上限的读取方式</summary>

<p align="center">
  <img width="362" src="docs/images/sources.png" alt="来源设置，本机选择 Gemini，另一个来源选择 Codex 和 Claude">
</p>

读取本机账号的启用状态和自设上限，需要 Magpie 桌面版或命令行工具，以及 `/usr/bin/python3`（Python 3.9 或更高版本）。连接远端时，可填写账号所在主机的 SSH 别名。也可以勾选「没有 SSH 时，按返回账号的原始额度计算」，这种方式无法读取远端的自设上限，也无法排除已停用的账号。

</details>

## 看懂菜单栏（macOS）

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
    <img width="350" src="docs/images/menu.png" alt="菜单栏显示一至三行，左列为剩余，右列为已用，同一份 Codex 额度剩余 72%，已用 28%">
  </picture>
</p>

左列看「剩余」，右列看「已用」。切换视角时，配速的正负号会变。**绿色表示有富余，红色表示用得偏快**，偏离匀速越多，颜色越明显。

- **填充部分**始终表示已用额度。灰色细线表示如果每小时用量相同，现在应该用到哪里。
- **紫线**标出账号上限：可以是 Magpie 中为 Claude 或 Codex 设置的自设上限，也可以是 QuotaPace 中为 Gemini CLI 设置的 5 小时或每周上限。账号百分比和填充按完整额度显示，紫线标出上限在整条上的位置。展开供应商后，各账号会按实际情况并排显示 `5h`、`7d` 和 `Fable 7d`。
- **倒计时**显示离重置还有多久，悬停可看准确时间。展开供应商，还能看到未来 7 天每次重置能恢复多少额度。合计时会考虑各账号的套餐倍率和上限。

<details>
<summary>查看 Codex 余额和即将到期的重置卡</summary>

点击 Codex 卡片的任意位置可查看各账号的积分、可用重置卡数量和最近到期时间。点账号可查看逐张到期时间。账号列表下方按到期顺序列出卡片和归属，不足 24 小时标成橙色。无日期的卡只计入张数。为零或缺失的权益会隐藏。查看不会消耗积分或重置卡。

<p align="center">
  <img width="346" src="docs/images/accounts.png" alt="两个 Codex 账号的周额度、余额和下次重置时间">
  <img width="377" src="docs/images/wallet.png" alt="按账号查看 Credits 和三张按到期时间排序的重置卡">
</p>

</details>

<details>
<summary>为什么刚同步过，读数还是几小时前的？</summary>

同步读取已有状态。自动刷新只设置一个时间，默认 30 分钟。某个账号的实测读数超过这个时间，或没有可用读数时，才向来源请求新数据。刚完成同步的读数也可能来自更早的测量。

</details>

## 隐私与反馈

四个客户端的账号明细默认按 Magpie 备注显示身份：备注名加粗在前，邮箱以较浅的常规字重跟在后面；没有备注时只显示邮箱。分享屏幕前，点工具栏的眼睛会把备注名、邮箱地址和账号标签一起换成编号；同一个账号在完整列表和 Fable 中使用同一个编号。点带斜线的眼睛可以恢复显示。选择只在当前浏览器标签或应用会话内生效，额度、套餐和余额仍会显示。服务器私有快照包含备注、邮箱、用量、余额和到期时间。Mac 本地快照不保存邮箱和卡片 ID，但会保留备注名用于本机显示。Mac 的设备凭据和网关密钥保存在 `~/.config/quotapace/secrets.json`，仅当前用户可读写（文件 `0600`、目录 `0700`）。

欢迎用中文或英文[反馈问题](https://github.com/Andiedie/QuotaPace/issues/new?template=bug_report.md)或[提出建议](https://github.com/Andiedie/QuotaPace/issues/new)。请写明平台、设备和应用版本、操作步骤及预期结果。举例时请用虚构数据，别上传密钥、网关地址、配置文件或快照。

[Mac 命令行与 JSON](docs/cli.md) · [使用与排查指南](docs/usage.md) · [参与开发](CONTRIBUTING.md) · [MIT 许可](LICENSE) · [LobeHub 图标许可](Logos/LICENSE.txt)
