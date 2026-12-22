<div align="center">

# OpenSkydive

**跟你的 Mac 说话，看着它替你干活。也能让任何 AI Agent 看见并操作 macOS。**

开源版的 OpenAI Skydive：一个 macOS 语音操控电脑的 app，同时也是一个 MCP 服务，
让 Claude Code、Codex、Gemini CLI、Cursor 等任何 Agent 都能快速地看见和操作你的 Mac。

[![CI](https://github.com/caoxing9/openskydive/actions/workflows/ci.yml/badge.svg)](https://github.com/caoxing9/openskydive/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![MCP](https://img.shields.io/badge/MCP-server-6E56CF)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[English](README.md) · 简体中文

<a href="https://caoxing9.github.io/openskydive/"><img src="docs/zh/demo.png" width="760" alt="OpenSkydive 在聊天应用里给 Boris 发消息：胶囊、状态条、它自己的指针，你的鼠标没被动过"></a>

**[看在线演示 →](https://caoxing9.github.io/openskydive/)**

</div>

按 **⌃⌥Space**，说"把桌面图标排成心形"或者"在飞书给 Boris 发：三点见"，
它会用自己的指针在屏幕上帮你做完，模型一边做一边跟你说话，你的鼠标留在原地。按 **Esc** 随时收回控制权。

## 为什么用 OpenSkydive

- **模型自己选**：Gemini Live 或 OpenAI Realtime，用你自己的密钥；也可以接任意 OpenAI 兼容服务（OpenRouter、DeepSeek、Anthropic…）、通过 Codex 用你的 ChatGPT 套餐，或用 Ollama / LM Studio 完全本地运行。没有我们的云服务，也不需要订阅。
- **所有 Agent 都能用**：同一个引擎就是 MCP 服务，Claude Code、Codex、Gemini CLI、Cursor、Aries 等都能直接调用 `observe`、`act`、`click`、`type`……
- **快**：几十毫秒读完 macOS 辅助功能树，按名字（"保存"、`button:发送`）定位，不靠猜像素；一次往返执行多步；等界面稳定，而不是固定等待。
- **不抢鼠标和键盘**：它有自己的箭头，滑到每个目标；点击通过辅助功能直接按下控件，或直接发给应用窗口；文字通过辅助功能直接写进输入框，或只发给那个应用，你可以同时在别处打字；桌面图标由 Finder 摆放。密码框的内容从不读取。只有程序坞、菜单栏和展开的菜单会借一下真鼠标，用完立刻放回。
- **看得见**：胶囊下面的状态条写着每一步（“打开 飞书”“输入“你好””），思考时转着 Aries 的魔法阵；每次点击都有波纹。按 Esc 在下一步停下。
- **话少**：动手前不播报（状态条已经写着），回复只有一句短话；房间里不是对它说的话一律不接。
- **原生、轻量**：一个 Swift 可执行文件，没有 Electron、Python 或浏览器。MIT 协议。

## 快速开始

需要 macOS 14+，以及 Xcode 26+ 来编译（完全本地的语音需要 macOS 26）。

```sh
git clone https://github.com/caoxing9/openskydive && cd openskydive
make install-app        # 安装到 ~/Applications/OpenSkydive.app
open ~/Applications/OpenSkydive.app
```

设置引导会带你开两个权限：系统设置底部会出现一条拖拽栏，把 app 拖进列表就行。然后填一个模型密钥（免费的 Gemini 密钥就可以），保存后自动开始第一次会话。

<p align="center">
  <img src="docs/zh/setup-permissions.png" width="380" alt="设置：权限">
  <img src="docs/zh/setup-key.png" width="380" alt="设置：模型密钥">
</p>

### 可以这样说

- "打开飞书，找到 Boris，给他发你好"
- "把桌面图标排成心形" · "恢复桌面"
- "打开 Safari 查一下明天巴黎的天气"

它会用你说的语言回答（内置中文和英文）。你让它做的事它直接做，只有发消息或邮件、付款、删除之前会先问你。

## 给 Agent 用（MCP）

```sh
make install                                   # 安装到 ~/.local/bin/openskydive
claude mcp add openskydive -- ~/.local/bin/openskydive
```

Codex、Gemini CLI、Cursor 的配置见 [英文 README](README.md#use-it-from-your-agent-mcp)。macOS 会把辅助功能和屏幕录制权限给启动这个服务的 app（终端、Claude、Codex、Cursor 等），在系统设置 → 隐私与安全性里允许一次即可。`openskydive doctor` 会告诉你缺什么。

工具列表、工作原理和本地模型的用法也见英文 README。

## 欢迎贡献

欢迎提想法和 PR，见 [CONTRIBUTING.md](CONTRIBUTING.md)。觉得有用的话，点个 ⭐ 能让更多人看到它。

## 许可

[MIT](LICENSE)。与 OpenAI 无关，"Skydive" 是 OpenAI 的产品名。
