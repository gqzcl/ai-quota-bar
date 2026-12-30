# AI Quota Bar

[![CI](https://github.com/gqzcl/ai-quota-bar/actions/workflows/ci.yml/badge.svg)](https://github.com/gqzcl/ai-quota-bar/actions/workflows/ci.yml)

一款原生 **macOS 菜单栏 AI 订阅与 API 额度统计工具**（SwiftUI + AppKit + WebKit），**个人自用、无账号数量限制**，所有凭证与登录态仅保存在本机。

## 下载与安装

前往 [GitHub Releases](https://github.com/gqzcl/ai-quota-bar/releases) 下载对应版本的：
- `AI-Quota-Bar-v*-macos-arm64.zip`（解压后将 `AI Quota Bar.app` 拖入 `/Applications`）
- `ai-quota-bar-chrome-extension-v*.zip`（可选，用于同步 Chrome 中已登录的 Gemini / ChatGPT 网页额度）

> 首次打开 ad-hoc 签名的应用若被 macOS Gatekeeper 拦截，可在「系统设置 → 隐私与安全性」点击「仍要打开」，或执行 `xattr -cr "/Applications/AI Quota Bar.app"`。

## 支持的服务

| 服务 | 接入方式 | 展示内容 |
| :--- | :--- | :--- |
| **ChatGPT / Codex** | 自动读取 `~/.codex/auth.json`（只读）或内置网页登录 | 5 小时 / 每周额度剩余百分比、重置倒计时、代码审查额度、额外点数 |
| **Gemini / Google AI** | **Chrome 浏览器同步（推荐）** / 内置网页登录 / 本地 `~/.gemini/oauth_creds.json` | 复用 Chrome 已有登录态，自动同步 `gemini.google.com/usage` 的 `Current usage` / `Weekly limit` 剩余百分比与重置时间 |
| **Google Antigravity (AGY)** | 调用官方 `agy usage --json`（自动检测 `~/.local/bin/agy`） | 个人账号展示 Gemini 与第三方模型的 5 小时 / 每周额度剩余百分比与重置倒计时；Workspace 账号展示配额汇总信息 |
| **OpenRouter API** | API Key（推荐 Management Key） | 账户总余额 / 单 Key 剩余限额与消费 |
| **DeepSeek API** | API Key | CNY / USD 可用余额（充值 + 赠送拆分） |
| **OpenAI API** | Admin API Key | 本月累计消费、今日消费（填入月度预算后自动计算剩余） |
| **Anthropic API** | Admin API Key | 本月累计消费、今日消费（自动将美分换算为美元，支持月度预算） |
| **硅基流动 SiliconFlow** | API Key | 人民币总余额（充值 + 赠送拆分） |

## 多账号隔离 & 安全性

- **无限账号**：可同时添加多个 ChatGPT、Gemini 或不同 API Key，无免费版数量限制。
- **独立 Cookie 存储**：每个使用「内置网页登录」的账号都拥有独立的 `WKWebsiteDataStore(forIdentifier:)`，互不干扰。
- **本地 CLI 只读读取**：绝不修改或覆写 `~/.codex/auth.json` / `~/.gemini/oauth_creds.json`，避免触发 CLI 的 refresh token 冲突。
- **本地权限保护**：API Key 与网页缓存 token 保存在 `~/Library/Application Support/AIQuotaBar/secrets.json`（权限 `0600`）。

## 运行与打包

```bash
# 运行单元测试
swift test

# 构建 release 并打包为 dist/AI Quota Bar.app
bash scripts/build_app.sh

# 启动应用
open "dist/AI Quota Bar.app"
```

也可以将 `dist/AI Quota Bar.app` 拖入 `/Applications` 目录方便日常启动。

## Chrome 浏览器同步插件（推荐）

如果你已在 Chrome 登录了 Google / ChatGPT，无需在 App 内重新输入账号密码：

1. 在 Chrome 地址栏打开 `chrome://extensions`
2. 开启右上角 **开发者模式**
3. 点击 **加载已解压的扩展程序**，选择本项目中的 `chrome-extension/` 文件夹（也可在 App「管理订阅」窗口点击 **Chrome 插件目录** 一键打开）
4. 打开 `https://gemini.google.com/usage`（或点击插件图标里的「同步 Gemini 网页额度」），插件会自动通过本机 `127.0.0.1:48921` 把实时额度同步到菜单栏！

## 提示

- **本地 Token 消耗统计（只读、零侵入）**：自动增量扫描 Codex（`~/.codex/sessions/**/*.jsonl`）与 Google Antigravity（`~/.gemini/antigravity*/brain/*/.system_generated/logs/transcript_full.jsonl` 及只读读取 `conversations/*.db` 步耗时元数据），在额度卡片底部展示「今日 / 7 天 / 本月」摘要，并在弹窗「Token」标签页与独立统计窗口中支持 **快捷查询最近几小时（1~168h）**、**精确到小时级的自定义时间范围**、**多选模型 / 自定义模型关键字筛选**、**按模型颜色分层堆叠的小时 / 日消耗趋势图**、**Token 消耗速率（tok/h、tok/m）与 Codex / AGY 实测输出生成速率（tok/s、首字耗时 TTFT）**，以及 **按模型缓存命中率与折合官方 API 费用 / 缓存节省估算**（内置最新价目表并自动按 24 小时节流缓存 `models.dev` 价格）。
- **远端主机多设备 Token 汇总（SSH 免密、零部署）**：在「管理订阅与设置 → 远端主机」中添加局域网或 Tailscale 上的 Linux/macOS 主机后，后台通过 SSH 执行内置无依赖只读 Python 脚本，增量解析远端 Codex 与 AGY 日志并仅回传精简统计 JSON（不含对话正文）。结果缓存在本机 `remote_token_cache.json`，主机离线时自动沿用缓存；在 Token 统计窗口和弹窗顶部支持按 **设备筛选（全部设备 / 本机 / 远端主机）**。macOS 首次从菜单栏 App 访问局域网主机时，需在「系统设置 → 隐私与安全性 → 本地网络」中允许 `AI Quota Bar`。
- 左键点击顶部菜单栏仪表盘图标展开额度卡片，右键可快捷刷新、打开 Token 统计窗口、打开设置或退出。
- 在「管理订阅与设置」窗口中，可将某个核心账号「固定到菜单栏」以实时显示数字，并自定义自动刷新间隔（1~60 分钟）。
- 菜单栏图标已配置稳定的 `autosaveName` 与默认右侧位置偏好（在 macOS 上可通过按住 `⌘` 拖动随时调整并记住位置，避免被左侧折叠箭头 `«` 隐藏）。
- 首次启动会自动扫描 `~/.codex/auth.json` 和 `~/.gemini/oauth_creds.json`；后续也可随时点击「扫描本地 CLI」一键导入。
