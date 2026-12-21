<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

<h1 align="center">
  <img src="docs/images/icon.png" width="76" alt=""><br>
  QuotaPace
</h1>

<p align="center"><strong>Check your quota and next reset.</strong><br>
Check Claude, Codex, Gemini and OpenCode Go usage in a browser, in the Mac menu bar, or on iPad and Android home screens. One shared server keeps every client in sync.</p>

<p align="center">
  <a href="https://github.com/Andiedie/QuotaPace/actions/workflows/ci.yml"><img alt="macOS CI" src="https://github.com/Andiedie/QuotaPace/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Andiedie/QuotaPace/commits/main/"><img alt="Last commit on main" src="https://img.shields.io/github/last-commit/Andiedie/QuotaPace/main?label=updated&amp;color=276e78"></a>
  <a href="https://github.com/Andiedie/QuotaPace/releases/latest"><img alt="Latest downloadable release" src="https://img.shields.io/github/v/release/Andiedie/QuotaPace?label=release&amp;color=286895"></a>
</p>

<p align="center"><a href="#multi-device-support"><strong>Multi-device support</strong></a> · <a href="#install">Install</a> · <a href="#first-run">First run</a> · <a href="https://github.com/Andiedie/QuotaPace/issues">Issues</a></p>

<p align="center">
  <img width="398" src="docs/images/overview.png" alt="Weekly quota remaining for Codex, Claude, Fable and Gemini, with the next reset for each">
  <img width="330" src="docs/images/windows.png" alt="Two Claude accounts in dark mode with remarks in bold before muted email addresses, plus 5-hour, weekly and Fable limits">
</p>

<p align="center"><em>The macOS screenshots use sample accounts and quota readings.</em></p>

## Multi-device support

QuotaPace has four clients and one shared server. The [web app](Web/), macOS app, iPad app and Android app read the same server snapshots, and their home screen widgets stay in step. The Mac can also read Magpie sources locally.

| Client | What you get | Requirements | Get it |
| --- | --- | --- | --- |
| [Web](Web/) | Installable PWA for desktop and mobile browsers | A current browser and an HTTPS server | Self-host `QuotaPace-Web-1.7.1.zip` or deploy from [`Web/`](Web/) |
| macOS | Menu bar app, full window, Settings and CLI | macOS 13+ on Apple silicon | Download `QuotaPace-1.7.1-arm64.zip`, or build from source |
| iPad | Native app and home screen widgets | iPadOS 17+; SideStore or personal signing | Download `QuotaPace-iPad-SideStore-1.1.1.ipa`; see [iPad/README.md](iPad/README.md) |
| Android | Native app and home screen widgets | Android 8.0+ | Download `QuotaPace-Android-1.1.1-debug.apk`; see [Android/README.md](Android/README.md) |
| [Server](Server/README.md) | Shared snapshots for every client and widget | Linux host with Python 3.9+ and the Magpie gateway | Deploy from [`Server/`](Server/README.md) |

Deploy [QuotaPace Server](Server/README.md) once and configure a shared token at startup. Enter the server URL and the same token on the web app, Mac, iPad and Android. The installable web app, native apps and widgets then use the same snapshots. Local sources remain available on the Mac. When the server owner enables `QUOTAPACE_MANAGE=1`, new shared-token connections can manage sources and one refresh threshold on all four platforms. Manage Claude, Codex and OpenCode Go accounts and limits in Magpie; set Gemini CLI 5-hour and weekly percentage caps in QuotaPace settings. OpenCode Go shows 5-hour, 7-day and monthly allowances; the monthly allowance is not a configurable cap. Accounts disabled manually in Magpie are hidden from QuotaPace. Existing read-only connections retain their permissions.

**Multiple Gemini accounts.** Install [agys 0.2.0 or later](https://github.com/Andiedie/agys/releases/latest) next to `agy` on the collection server. Run `agys add work --no-browser` there, finish sign-in and enable the new profile under **Sources → Gemini CLI** after the next collection. Choose its plan and set separate 5-hour and weekly limits. New profiles are off by default. The native account still works without agys. In quota lists, an agys account shows its profile name followed by the mailbox, matching the Magpie remark-plus-email style; the native agy account shows only its mailbox. [Setup and privacy](Server/README.md#gemini-profiles)

<p align="center">
  <img width="482" src="docs/images/gemini-accounts.png" alt="Gemini CLI on Mac with the native account, selected agys profiles, and per-account plans and limits">
</p>

**Claude has 28% left.** The red `-14%` means you’ve used 14 percentage points more than an even pace would suggest. Click Claude to see which account is running low. One has 6% left for the week and the other has 50%. The next reset restores **47 percentage points** of the combined quota.

## Install

Download the package for your platform from the [v1.7.1 release](https://github.com/Andiedie/QuotaPace/releases/tag/v1.7.1). Every package has a matching `.sha256` file; run `shasum -a 256 -c <file>.sha256` in the download folder and continue after `OK`.

### Web

Self-host the static web app: download `QuotaPace-Web-1.7.1.zip`, extract its files into `/srv/quotapace/` and configure the server as described in [Web/README.md](Web/README.md). Then open your own server URL in a browser and connect with the server token. On iPad or Android, use **Add to Home Screen** to install it as a PWA.

### macOS

Download `QuotaPace-1.7.1-arm64.zip` for Apple silicon (macOS 13+), unzip the app and move it to `~/Applications`. This build is ad hoc signed and has no Apple notarization. If macOS blocks it, review [Apple's guidance on opening downloaded apps](https://support.apple.com/en-us/102445).

To build from source, install Xcode or its Command Line Tools and run:

```sh
git clone https://github.com/Andiedie/QuotaPace.git
cd QuotaPace
sh build.sh
open build/QuotaPace.app
```

### Android

Download `QuotaPace-Android-1.1.1-debug.apk` for Android 8.0+. It uses a debug signature, so allow installation from your browser or file manager. Open the app, connect to the server, then add a home screen widget. Build and verification steps are in [Android/README.md](Android/README.md).

### iPad

Download `QuotaPace-iPad-SideStore-1.1.1.ipa` for iPadOS 17+. It is a SideStore import package with a temporary signature, not an App Store or TestFlight build. Import it into SideStore to sign it with your personal team, or build the Xcode project in [iPad/README.md](iPad/README.md). Open the app and connect to the server before adding a home screen widget.

### Server

Deploy [QuotaPace Server](Server/README.md) on Linux, configure the shared token, and point all clients at its HTTPS URL.

## First run

**Using a server** · Enter the HTTPS base URL without `/v1` and the server token. The web app fills in its own address. On the Mac, choose **设置 → 来源 → 连接服务器**. To remove a server from this device, select **删除服务器** in Settings and confirm. The Mac resumes its saved local sources. Other devices keep their connections. On iPad and Android, connect in the app before adding a home screen widget.

Choose **额度视角** in Settings to display usage or remaining quota on this device. The menu bar button opens the overview. Use the gear or ⌘, in the overview to open Settings.

**Reading Magpie directly on a Mac**

1. Click the menu bar icon, then **设置 → 来源** (Settings → Sources). The local address is `http://127.0.0.1:3425`. Choose **编辑** (Edit) to change it or **添加来源** (Add Source) for a remote HTTPS gateway.
2. Enter the gateway key if required. Click **保存并检测** (Save and Detect) after editing, then select the providers you want to track.
3. In **菜单栏** (Menu Bar), drag providers into your preferred order. Check **菜单栏** on up to three providers to choose which rows appear in the menu bar icon; unchecked providers remain in the popover. Check none to show only the QuotaPace icon.

<details>
<summary>View source settings, provider order and account limits</summary>

<p align="center">
  <img width="362" src="docs/images/sources.png" alt="Sources tab with local Gemini and a second Magpie source for Codex and Claude">
</p>

For local account status and custom limits, you need Magpie Desktop or the Magpie CLI and Python 3.9+ at `/usr/bin/python3`. For a remote gateway, provide an SSH alias for the machine holding the accounts, or select **没有 SSH 时，按返回账号的原始额度计算** to use the raw quotas. With raw quotas the app cannot check custom limits or exclude disabled accounts on that host.

</details>

## Read the menu bar (macOS)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
    <img width="350" src="docs/images/menu.png" alt="One, two and three menu bar rows. The same Codex balance shows 72% remaining or 28% used.">
  </picture>
</p>

The left column shows **剩余** (remaining) and the right shows **已用** (used). Switching views flips the sign. **Green** means you have room to spare. **Red** means you’re using quota faster than an even pace. Larger gaps get stronger colors.

- **The fill** always shows usage. The thin gray line shows where you’d be if you used the same amount each hour.
- **The purple line** marks an account cap: one set in Magpie for Claude or Codex, or the 5-hour or weekly Gemini CLI cap set in QuotaPace. Account percentages and the fill use the full allowance; the violet line marks where that cap falls. Each account shows the windows Magpie reports, such as `5h`, `7d` and `Fable 7d`.
- **The countdown** tells you when each window resets. Hover for the exact time. Expand a provider to see how resets over the next seven days affect its total, weighted by plan size and account limits.

<details>
<summary>Check Codex credits and expiring reset cards</summary>

Open Codex anywhere on its card to see each account’s credits, available reset cards and next expiry. Expand an account for its dates. Below the account list, dated cards appear in expiry order with their owners. Orange marks less than 24 hours remaining. Undated cards count toward the total. Empty balances and unavailable benefits stay hidden. Viewing these details spends no credits or cards.

<p align="center">
  <img width="346" src="docs/images/accounts.png" alt="Two Codex accounts with weekly balances, credits and upcoming resets">
  <img width="377" src="docs/images/wallet.png" alt="Credit balances by account and three reset cards sorted by expiry">
</p>

</details>

<details>
<summary>Why does a reading still look old after a sync?</summary>

Sync reads the latest stored measurements. Set one age threshold for automatic refresh, 30 minutes by default. The collector requests a fresh reading when an account’s measurement is older than that threshold or missing. Syncing does not change the measurement time.

</details>

## Privacy and support

On all four clients, account details show Magpie remarks before email addresses by default: the remark is emphasized and the mailbox follows in muted text, while accounts without a remark still show the mailbox. Before sharing your screen, select the eye in the toolbar to replace remarks, addresses and account labels with temporary numbers together. The same account keeps its number in the full list and in Fable. Select the crossed-out eye to show both again. The choice applies to the current browser tab or app session. Quotas, plans and balances remain visible.

Private server snapshots include remarks, email addresses, usage, balances and expiry dates. Local Mac snapshots omit emails and card IDs but keep remarks for local display. The server stores gateway keys for managed sources. Local mode stores its device credential and gateway keys in `~/.config/quotapace/secrets.json` with owner-only permissions (`0600`, directory `0700`).

[Report a problem](https://github.com/Andiedie/QuotaPace/issues/new?template=bug_report.md) or [suggest a feature](https://github.com/Andiedie/QuotaPace/issues/new) in English or Chinese. Include your platform, device and app versions, what you did and what you expected to see. Please use fictional numbers and leave out keys, gateway addresses, configuration files and snapshots.

[macOS CLI and JSON (Chinese)](docs/cli.md) · [User guide in Chinese](docs/usage.md) · [Contributing](CONTRIBUTING.md) · [MIT license](LICENSE) · [LobeHub icon license](Logos/LICENSE.txt)
