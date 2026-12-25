<p align="center">
  <img src="docs/assets/hero.svg" alt="Codex Usage Bar：在 macOS 菜单栏掌握额度。图中数值均为虚构示例。" width="100%">
</p>

<h1 align="center">Codex Usage Bar</h1>
<p align="center"><strong>额度，一眼掌握。专注，继续保持。</strong></p>
<p align="center">一个轻巧的 macOS 菜单栏工具：主动查询 Codex 额度，显示重置倒计时，随手调整原生设置。</p>

<p align="center">
  <a href="https://github.com/ZhengYitong2333/codex-usage-bar/actions/workflows/checks.yml"><img alt="Checks" src="https://github.com/ZhengYitong2333/codex-usage-bar/actions/workflows/checks.yml/badge.svg"></a>
  <img alt="macOS 13 or later" src="https://img.shields.io/badge/macOS-13%2B-202522?style=flat-square">
  <img alt="Python standard library" src="https://img.shields.io/badge/Python-standard%20library-29634C?style=flat-square">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-29634C?style=flat-square"></a>
</p>

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#它能做什么">功能</a> ·
  <a href="#数据从哪里来">数据来源</a> ·
  <a href="#隐私与安全">隐私</a> ·
  <a href="#开发与检查">开发</a>
</p>

## 它能做什么

| 你关心的事 | 菜单栏里的答案 |
| --- | --- |
| 还剩多少额度？ | 剩余或已用百分比，配合细进度条。 |
| 什么时候恢复？ | 重置倒计时；详情里保留准确日期。 |
| 数据够新吗？ | 明确区分接口查询、额度记录和本机扫描时间。 |
| 网络临时不通？ | 回退到本机日志，并明确显示查询失败。 |
| 没有 5 小时窗口？ | 弹层只列出本次额度快照提供的窗口。 |
| 想调得顺手？ | 原生 SwiftUI 设置，调整刷新周期、显示窗口、字号和提醒。 |
| 还用 OpenCode？ | Codex 卡片下方堆叠 OpenCode 卡片，展示 Go 的滚动/每周/每月额度与近 7 日统计。 |

菜单栏采用两行紧凑图形：上方为额度标签，下方按“通用 → 数字含义”统一显示剩余或已用百分比；悬停可查看窗口说明。在“设置 → 菜单栏”中从已添加的数据源选择额度指标，拖动或通过项目菜单调整顺序。顶部预览使用实际菜单栏绘制逻辑。可在“外观微调”中调整字号、字重、宽度和偏移。两行文字放不下时，应用会限制偏移并按比例缩小文字。Codex 自动主额度与固定窗口互斥；明确选定的窗口暂无数据时显示 `—`。

## 快速开始

需要 **macOS 13+**、已登录 ChatGPT 账号的 [Codex CLI](https://learn.chatgpt.com/docs/cli)，以及 Xcode Command Line Tools 提供的 `swiftc` 和 `/usr/bin/python3`。不再依赖 SwiftBar。OpenCode 支持是可选的：安装 [OpenCode CLI](https://opencode.ai) 后，可在设置侧栏点「＋」添加；Go/Console 额度还需要在 OpenCode 中登录。

```bash
xcode-select --install

git clone https://github.com/ZhengYitong2333/codex-usage-bar.git
cd codex-usage-bar
./install.sh
```

安装脚本会在本机编译原生菜单栏应用和设置程序，配置登录时启动，并清理旧版本写入的 SwiftBar 插件。默认刷新周期为 **5 分钟**，在“设置…”中可改为 **1 / 2 / 5 / 10 / 15 / 30 分钟**。点开菜单栏图标会显示毛玻璃弹层，额度进度条会从 0 增长到当前值。按住服务标题上下拖动，相邻服务会让出位置；松开后保存顺序，下次打开时沿用。

如不需要配置登录启动：

```bash
./install.sh --no-login-item
```

点开菜单栏图标后，可以选择“立即查询额度”“打开用量页面”或“设置…”。

**首次运行会连什么**

- **Codex**：自动连接。它复用已安装 Codex CLI 的登录状态，直接读取订阅额度；未登录时回退到本机日志，并在卡片上给出“登录”按钮（点击会在终端执行 `codex login`）。只有 API Key 的登录方式不适用于订阅额度查询。
- **OpenCode**：自动连接本地服务（首次会由 `opencode stats` 拉起 OpenCode 后台服务），读取本机统计。Go / Console 额度需要一次交互式登录，卡片上的“登录”按钮会打开终端执行 `opencode auth login`。
- 安装脚本本身不联网、不登录、不上传任何数据。

## Claude Code 订阅额度

在设置侧栏点「＋」添加 Claude，点「连接」接入 Claude Code 状态栏，再保存数据源。连接操作会立即更新本机 Claude Code 用户设置。已有状态栏继续接收原始输入并保留原有输出，点「断开」可恢复。状态栏在订阅会话收到响应后提供额度，本工具只保存窗口百分比、重置时间和采集时间。刷新菜单会读取最新本机记录，已过重置时间的窗口自动隐藏。可在「菜单栏外观」中选择 Claude 的 5 小时或每周额度。[Claude Code 状态栏字段](https://code.claude.com/docs/en/statusline)

## Antigravity 订阅额度

在设置侧栏点「＋」添加 Antigravity，即可复用本机已登录的 [Antigravity CLI](https://antigravity.google)（`agy`）主动查询各模型分组额度。查询仅执行只读命令 `agy usage --json`（不创建会话、不消耗模型 tokens），按 **Gemini 模型**与 **Claude / GPT** 两组分别展示 5 小时和每周额度与重置倒计时，并独立记住直连／代理线路两小时。未登录时命令只返回登录提示，不会在后台弹出浏览器授权页。可在“设置 → Antigravity”中勾选弹窗显示的模型分组与窗口，或在“设置 → 菜单栏”中任选 **Antigravity 主额度（自动）** 或各分组固定窗口。自动模式从未过期的窗口中选择剩余比例最低的一项，全部过期时显示 `—`。固定窗口保留上次读数，弹窗提示等待更新。未登录时卡片提供“登录”按钮（在终端执行 `agy acp --login`）。如果 CLI 要求验证 Google 账号，点击“打开终端”获取验证链接，在浏览器完成验证后刷新额度。应用不会保存该链接。

## DeepSeek 官方余额

点开菜单栏弹层，在 **DeepSeek 官方余额 → 配置密钥** 中输入开放平台 API Key，选择“保存”。卡片按币种显示总余额、充值余额、赠送余额和余额不足提示。在“设置 → DeepSeek”可单独刷新余额、管理密钥，或关闭菜单栏弹窗中的充值与赠送明细。启用且已配置密钥时，余额随定时刷新、打开弹层及手动刷新更新。

查询只调用官方 `GET /user/balance`，密钥以明文保存在本机应用支持目录的 `deepseek.key`，文件权限为 `0600`（仅当前用户可读写）。已在旧版配置过的用户可点“配置密钥 → 迁移旧密钥”；本机文件保存并校验成功后，应用会移除对应的旧钥匙串条目。DeepSeek 单独记住可用线路两小时。[官方接口说明](https://api-docs.deepseek.com/api/get-user-balance/)

## 数据从哪里来

```text
Codex 已有登录
      │
      ▼
codex app-server · stdio
      │ account/rateLimits/read
      ▼
当前额度快照 ─────────────► 原生菜单栏弹层 ◄── OpenCode 本地服务
      ▲                       ▲                    │
      │ 接口失败时回退          │ 今日 tokens：本机估算  │ Go/Console 额度
      └────── 本机会话日志 ─────┘                    │
                                          opencode stats --json
```

**额度**通过 Codex App Server 的 [`account/rateLimits/read`](https://learn.chatgpt.com/docs/app-server#6-rate-limits-chatgpt) 主动获取，复用 Codex 的登录管理。本工具不自行读取或保存登录令牌，不创建对话，不调用模型生成任务。

首次查询先尝试直连，连接失败时尝试代理。额度和每日用量共用最近成功的线路，重启后继续使用。距离上次选定线路满两小时后，下一次查询会重新从直连开始探测。期间遇到连接故障会立即尝试另一条可用线路；登录失效或接口限流仍显示原有提示。菜单栏可使用运行环境或 macOS 提供的 HTTPS 代理，也可使用安装时从终端 `HTTPS_PROXY` 或 `ALL_PROXY` 记录的地址。带凭据的代理地址仅在运行环境中使用。

**OpenCode** 并行查询额度和用量，额度返回后立即显示，统计完成后再补齐趋势。用量统计优先直连本地服务，服务不可用时回退到 `opencode stats --json`。Go/Console 额度优先走 OpenCode 本地服务的 `/api/experimental/usage/limits`；较旧的 OpenCode 没有这个接口，此时直接调用 OpenCode Console 的 `/zen/go/v1/usage` 与 `/api/policies/current-budgets`。

两张卡片共用统计布局：今日 tokens、更新时间、近 7 日 token 趋势及悬停明细。OpenCode 标注“本机统计”，每日用量由同一数据源的自然日累计窗口计算；费用和会话信息保留在说明中。“统计总计范围”影响合计与费用，趋势固定为近 7 日。已完成日期会缓存并用七日总量校验；常规刷新只查询七日合计和今日（30 日总计模式另查一次合计），跨日、统计来源或 CLI 变更、总量不一致时重算历史。关闭本地统计后不再运行 `opencode stats`。

OpenCode 的远程额度查询也会尝试直连和代理，并独立记住成功线路两小时。本地统计仍从本机获取。

OpenCode 用量行的悬停提示展示用量最高的前 5 个模型及 token 占比，趋势浮窗展示前 2 个。占比包含输入、输出、推理和缓存 tokens，按所选近 7 日或 30 日统计；浮窗会标注模型占比的周期，柱状趋势仍为近 7 日。未提供模型统计时保留原有提示。

这两种方式都复用 OpenCode 自己的登录状态：本地服务把地址和一次性服务密码写在 `~/.local/state/opencode/service.json`，Console 请求则使用 OpenCode 存储在 `~/.local/share/opencode/opencode.db` 里的账号凭据（Go 读取 `opencode-go`，Console 读取 `opencode`）。Go Key 仅用于 Go 额度查询，不用于 Console 预算接口；查询失败会显示错误，不再误报未登录。凭据只在内存中用于填充请求头，不复制、不落盘、不打印，也不会写进本工具的配置。

**窗口**按实际时长识别：300 分钟对应 5 小时，10080 分钟对应每周。接口中的 `primary` 与 `secondary` 不固定对应某个时长；弹层会保留接口返回的窗口，并明确标出接口未返回的窗口。菜单栏选中的 Antigravity 窗口没有接口数据时显示“未返回”。已到重置时间的窗口显示“待更新”。

**故障回退**只使用最新一条本机 Codex 额度快照，并明确标注来源。估算用量时逐行读取日志，跳过格式异常的记录。只需要额度时从文件末尾分块倒查，直到找到有效快照或读到文件开头。超过设定时间的记录显示过时提示；重置时间已经过去时显示“待更新”，不推算成新的剩余额度。

**Codex 今日 tokens**优先通过 App Server 的 [`account/usage/read`](https://learn.chatgpt.com/docs/app-server#7-token-usage-chatgpt) 读取账户每日 token 活动，按接口日期展示；未返回的日期显示“—”，悬停可查看说明，不补造输入、输出拆分。接口不可用时回退本机日志估算，并标明来源。账户口径可能与本机 Codex 日志范围不同，不直接换算套餐余额。OpenCode tokens 来自本机服务或 CLI 统计。Go API 只提供额度百分比和重置时间。

## 原生设置

首次安装默认添加 Codex。设置侧栏依次为“通用”“菜单栏”和已添加的数据源，记住上次查看的页面。点击侧栏底部“添加数据源”可加入 OpenCode、DeepSeek、Claude 或 Antigravity。

- **通用**：统一刷新周期、剩余／已用、每日用量与趋势、重置时间格式及提醒。用量统计适用于 Codex 和 OpenCode，低额度提示适用于提供百分比额度的来源。
- **菜单栏**：实时预览、已选项目列表、排序和添加入口；外观微调默认折叠。DeepSeek 可添加账户余额，显示货币金额，不受额度百分比选项影响；多币种优先显示人民币，否则显示接口返回的首个币种。
- **数据源**：账户、卡片显示及来源专属选项。Codex 额度提供总开关和 5 小时／每周勾选，控制弹窗中的额度窗口。移除来源同时移除其菜单栏项目和卡片，保留凭据与专属配置；至少保留一张卡片和一个菜单栏项目。
- **自动保存**：普通控件修改后自动应用，连续编辑合并写入；CLI 路径在回车或离开输入框时保存。失败后保留编辑内容并提供重试，关闭窗口前完成待保存写入。密钥、连接和断开仍通过显式按钮操作。
- **额度优先**：Codex 额度返回后立即更新，随后补齐每日用量和趋势；统计查询期间保留已有用量。关闭用量显示后跳过账户用量查询，额度和账户统计均成功时不再扫描本机日志。
- **即时显示**：调整字体、排序、数字含义、重置格式、OpenCode 额度窗口和费用显示时，应用直接重绘已有数据。新增来源或修改统计范围时仅刷新受影响来源。恢复默认仅作用于当前页面。
- 在 **关于** 页可以开关自动更新检查、手动检查或重置跳过记录。开启自动检查后，每天首次打开额度弹窗时查询 GitHub Releases。菜单栏和设置共享检查结果，当天手动或自动检查成功后不再自动查询。失败时，“关于”页会显示原因，5 分钟后再次打开弹窗会重试。
- 发现新版本后，弹层顶部和右键菜单会显示提示。可以跳过该版本，或选择 **立即更新** 并查看下载进度。缺少配套的 SHA-256 校验文件时只提供发布页下载入口。校验通过后，安装程序会先暂存两个应用和运行脚本，再替换并写入版本号。替换出错时尝试整体回滚，安装成功后重启。下载支持直连和代理。

### 版本发布推送（维护者）

推送语义化版本标签即可由 [release.yml](.github/workflows/release.yml) 自动测试、编译 Apple Silicon + Intel 通用二进制（Universal `.zip` + `.sha256` 校验文件）并发布到 GitHub Releases。开启自动检查的客户端会在下次检查时看到更新提示。

```bash
./script/release.sh 2.1.0 --push
```

也可在本地打包验证：

```bash
./script/package_release.sh --current-arch
```

升级时将原卡片和已选菜单栏指标的来源合并为 `enabled_sources`，保留选择与顺序。共用显示规则沿用原 Codex 的 `display`、`show_tokens`，旧来源专属字段同步为兼容别名。
设置保存在 `~/Library/Application Support/CodexUsage/settings.json`，不随仓库分发。

菜单栏指标由 Python 的 `metrics.py` 提供，设置页按已添加来源过滤可选项目。选择项使用对象格式，例如：

```json
{
  "menu_bar_items": [
    {"provider": "codex", "meter": "auto"},
    {"provider": "opencode", "meter": "rolling"}
  ]
}
```

旧字符串配置仍可读取，保存或安装时迁移为对象；未知设置和已有的未知指标保留。至少一张卡片、至少一项指标及自动额度与固定窗口互斥统一由 Python 校验。Swift 两个 App 共用 `Preferences.swift`，并通过测试核对设置键和默认值。

Go 区域的开关仅影响弹层，菜单栏指标在“外观”中独立选择。仅显示 OpenCode 时，“用量”按钮打开 OpenCode 页面。设置程序优先从菜单栏 App 的同级目录查找，支持移动安装位置。

## 隐私与安全

- 仓库只包含源码、测试和文档。展示图和测试中的数值均为示例。
- 不包含登录凭据、个人设置、账户标识、真实用量、会话内容或本机备份。
- 认证由已安装的 Codex CLI 处理。本工具的查询客户端只发送初始化和读取额度请求。
- 网络错误使用归类后的提示，不把原始服务响应、认证内容或进程错误输出写入菜单。
- `.gitignore` 排除运行数据；`script/check_privacy.py` 检查已跟踪文件中的常见凭据格式、本机绝对路径和禁止提交的文件。

这是社区工具，与 OpenAI 无隶属关系。日志回退记录未必属于当前登录账号，切换账号或发生查询失败时，应核对菜单中的来源与官方用量页面。

## 开发与检查

核心逻辑只使用 Python 标准库；测试不需要登录，也不发起真实网络查询。

```bash
python3 -m unittest discover -s . -p 'test_*.py' -v
python3 script/check_privacy.py
./script/build_and_run.sh --build-only
bash ./script/test_menu_bar.sh
bash ./script/test_settings.sh
bash ./script/test_hover.sh
```

日常开发可使用 `./script/build_and_run.sh`，它会重新编译、安装并打开菜单栏应用。Codex 项目的 Run 动作也使用同一入口。可选 `--verify`、`--debug` 和 `--logs`。

图表预览代码仅在 `DEBUG` 构建中编译；设置页面截图由测试程序生成。默认安装的发布版本不包含截图写文件或预览后退出的逻辑。

诊断命令在本机输出额度及估算统计，**分享输出前请自行去除个人用量**：

```bash
python3 codex_usage.py                     # 终端可读摘要
python3 codex_usage.py --json              # 原始统计
python3 codex_usage.py --ui-json           # 菜单栏应用使用的视图模型
python3 codex_usage.py --opencode-json     # OpenCode 额度与统计
python3 codex_usage.py --antigravity-json  # Antigravity 模型分组额度
python3 codex_usage.py --metrics           # 查询额度，输出统一指标读数
python3 codex_usage.py --metrics --catalog # 离线读取指标定义，不查询额度
python3 codex_usage.py --local-only --json # 只读本机日志
```

```text
codex_usage.py         日志统计、接口与视图模型的整合
opencode_usage.py      OpenCode stats 与 Go/Console 额度读取
antigravity_usage.py   Antigravity CLI 额度查询与分组归一化
AntigravityUsage.swift Antigravity 模型数据与弹窗过滤
app_updater.py         GitHub Releases 版本检查、下载校验、安装与失败回滚
AppUpdater.swift       更新状态管理与毛玻璃进度 HUD
quota_api.py           App Server 初始化、额度读取与归一化
settings.py           设置校验与持久化
metrics.py            指标目录、旧配置迁移与额度术语
Preferences.swift     两个 App 共用的设置类型与读取
CodexUsageApp.swift    原生菜单栏应用（毛玻璃弹层、动画进度条）
SettingsApp.swift     设置程序入口
SettingsView.swift    通用、菜单栏和来源设置页面
SettingsStore.swift   数据源管理、串行自动保存与重试
MenuBarRenderer.swift 菜单栏与设置预览共用的绘制逻辑
install.sh            独立安装入口
script/               构建与隐私检查
test_*.py             统计、设置、接口、OpenCode 和故障回退测试
docs/assets/hero.svg  使用虚构数据的项目展示图
```

## 常见问题

**为什么弹层只显示每周额度？**

接口不保证每个账号都返回两个窗口。本工具按本次响应显示，不借用历史快照凑齐。

**为什么接口查询失败后还会显示百分比？**

那是明确标注的本机日志回退记录。查看详情中的来源、记录时间和错误提示；必要时重新登录 Codex。

**能只读本机日志吗？**

可以使用 `--local-only` 命令行参数。默认安装的菜单栏应用使用主动查询。

**怎么停用？**

先退出菜单栏里的本工具，再取消登录启动：

```bash
launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.codex-usage.menubar.plist"
```

之后可将该 plist 文件移到废纸篓，并删除 `~/Applications/Codex Usage.app`。

## License

[MIT](LICENSE)。欢迎通过 Issue 提交问题，或通过 Pull Request 改进。
