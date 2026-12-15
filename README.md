# AlwaysDive

**让 Skydive 全天候待命，指令只说一遍。**

让 Skydive 一直开麦，哪怕你没说话，[也会消耗额度](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac)。和同事聊天时，一句随口说的话也可能被当成任务。

AlwaysDive 是 Mac 菜单栏里的语音助手。开启监听后，它替 Skydive 在后台待命。你问同事“PDF 放哪儿了？”或者随口哼两句，它会尽量跳过。说一句“把这份 PDF 保存到桌面”，AlwaysDive 就会唤起 Skydive 并转交指令，不用等窗口弹出再说一遍。

**只有 AlwaysDive 在听时，不消耗 Skydive 额度。** Skydive 开始收听、接收文字或执行任务后，仍会计入用量。语音转写和指令判断都能在本机完成，默认使用云端服务，可能另行计费。

**[下载 v0.1.14 · Apple 芯片 ZIP](https://github.com/DaxYang-03/AlwaysDive/releases/download/v0.1.14/AlwaysDive-v0.1.14-macos-arm64.zip)** · [校验值](https://github.com/DaxYang-03/AlwaysDive/releases/download/v0.1.14/SHA256SUMS) · [版本记录](CHANGELOG.md)

<p align="center">
  <a href="https://github.com/DaxYang-03/AlwaysDive/releases/download/v0.1.14/AlwaysDive-vertical.mp4"><img src="media/vertical.webp" width="23%" alt="竖屏短片，点击下载有声 MP4"></a>
  <a href="https://github.com/DaxYang-03/AlwaysDive/releases/download/v0.1.14/AlwaysDive-screencast-1080p.mp4"><img src="media/screencast.webp" width="73%" alt="横屏录屏，点击下载有声 MP4"></a>
</p>

**下载有声 MP4** · [竖屏短片 · 13.5 秒](https://github.com/DaxYang-03/AlwaysDive/releases/download/v0.1.14/AlwaysDive-vertical.mp4) · [横屏录屏 · 18.5 秒](https://github.com/DaxYang-03/AlwaysDive/releases/download/v0.1.14/AlwaysDive-screencast-1080p.mp4) · [查看 X 原帖](https://x.com/paradax/status/2132838818323816918?s=19)

演示含剪辑或合成片段，并非全程实录。

## 安装

1. 准备一台运行 macOS 26 或更高版本的 Apple 芯片 Mac。先确认能在这台 Mac 上自行打开、登录并使用 Skydive。AlwaysDive 是独立开发的非官方工具，安装包不含 Skydive。
2. 下载 ZIP，解压后将 `AlwaysDive.app` 拖入“应用程序”。建议从最终安装位置启动，再授予权限。
3. 从菜单栏打开 AlwaysDive 的“设置”。应用没有常驻 Dock 图标。初次安装默认关闭监听。

发布包采用 **ad-hoc 本地签名，未经 Apple 公证**。若系统提示无法验证开发者，请先确认下载来源和校验值，阅读 [Apple 的 App 安全说明](https://support.apple.com/zh-cn/102445)，也可选择[从源码构建](#从源码构建)。更新后系统可能要求重新授权。

在 ZIP 和 `SHA256SUMS` 所在目录可执行以下命令核对下载完整性。

```sh
shasum -a 256 -c SHA256SUMS
```

## 第一次使用

先分别配置**语音转写**和**指令判断**。两项可独立选择本地或云端，安装包不附服务密钥。模型可能误判，建议打开监听前先在“判断”里试几句话。

| 设置页 | 操作 |
| --- | --- |
| 通用 | 选择麦克风。允许“麦克风”用于采音，允许“辅助功能”用于识别和操作 Skydive 的输入框。 |
| 语音 | 选择转写服务，按界面填写 API Key，或下载本地识别模型。 |
| 判断 | 选择判断服务并配置密钥或本地模型。在“试一句”输入一条明确指令，再试一句闲聊。测试只调用判断服务，不提交到 Skydive。 |
| 通用 | 选择 Skydive 输入模式，然后打开“语音监听”。使用菜单栏开关可随时停用。 |
| 记录 | 查看是否识别成指令，以及写入和提交结果。若服务不可用，先检查所选模型、服务地址和账户权限。 |

### 使用本地识别与判断

以下是一组可选配置。初次准备环境和下载模型需要联网。

1. 安装 [uv](https://docs.astral.sh/uv/getting-started/installation/) 和 [Ollama](https://ollama.com/download/mac)。本地语音服务需要 Python 3.11 或更高版本，应用会调用 uv 准备独立环境。
2. 启动 Ollama，运行 `ollama pull qwen3.5:0.8b` 下载[判断模型](https://ollama.com/library/qwen3.5:0.8b)。
3. 在“语音”选“本地”与 **SenseVoice-Small**，点击“下载”。在“判断”选“本地”与 **Qwen 3.5 0.8B（轻量）**。默认连接本机 Ollama 的 11434 端口。
4. 回到“判断”验证模型能响应。若本地识别环境未准备好，请参阅[本地语音服务说明](runtime/local-asr/README.md)。

也可直接在“语音”选“在线”、“判断”选“云端”，使用自己有权限的服务。仅使用云端时无需安装 uv 或 Ollama。预设能否使用取决于服务方当前提供的模型、区域和账户权限。

## 使用时会发生什么

- **自动让出麦克风。** 检测到输入法、会议软件或 Skydive 等其他应用开始采音时，暂停新语音识别，清除受打断的语段。输入稳定空闲后再恢复。只打开空白文字条不会让监听暂停。
- **文字输入。** 默认优先使用文字模式。若开启“自动设置 Skydive 输入模式”，新唤起时会设置 Skydive 的输入偏好，也可能影响下次手动打开时的模式。可以在“通用 → 高级选项”关闭。
- **语音和输入框。** 选用后，AlwaysDive 会尝试在同一输入框开启语音。首句仍通过文字投递，语音接通后可继续对 Skydive 说话。过程中可能短暂将 Skydive 切到前台，休眠文字条也可能需要短暂移动指针。未检测到用户接管时，应用会尝试恢复原来的前台应用。
- **避免覆盖与重复。** 如果有草稿、正在执行的任务或目标不明，应用会停止投递。少数确定未写入的失败允许在两分钟内主动复制一次指令。出现“结果未确认”时请先检查 Skydive，应用不会自动重发。

## 隐私与费用

- 启用云端转写会向所选服务发送音频。云端判断可能收到转写文本、近期语句及前台应用名称。普通对话也可能在判断前经过这些服务。
- 使用本地模型只改变转写和判断的处理位置。提交给 Skydive 的指令和后续语音仍由 Skydive 处理。第三方 API 和语音会话可能分别计费，请留意额度及服务条款。
- 设置中保存的密钥使用 macOS 钥匙串。常规设置保存在应用支持目录，近期事件保存在内存。请勿在自定义地址中嵌入密钥。自动投递不使用剪贴板，只有主动复制才会修改剪贴板。
- 需要私密交谈时请关闭语音监听。使用语音接续时，还要确认 Skydive 自己的语音会话已结束。

## 从源码构建

需要 macOS 26 SDK、Swift 6.2 或更高版本及 Git。Swift 主应用没有外部 SwiftPM 包依赖。

```sh
git clone https://github.com/DaxYang-03/AlwaysDive.git
cd AlwaysDive
./scripts/bundle-app.sh --release
```

打开 `dist/AlwaysDive.app`。脚本还会生成 `dist/AlwaysDiveCLI` 和单独的测试应用 `dist/MockSkydive.app`。只需要编译时可执行 `swift build -c release`。运行离线测试请使用 `./scripts/test-offline.sh`。

## 已知限制

功能依赖 Skydive 暴露的 macOS 辅助功能控件。客户端升级、焦点转移和网络状态都可能影响交付。实机分阶段验证中，曾观察到原输入框接收定向按键并清空草稿，语音仍保持连接。未独立确认服务端回复。输入框清空只说明客户端消费了文字。

本项目与 OpenAI 及 Skydive 的提供方没有隶属或背书关系。模型和服务另有使用条款，见[第三方说明](THIRD_PARTY_NOTICES.md)。

## 开源协议与友链

- 许可协议：[MIT](LICENSE)
- 友情链接：[LINUX DO](https://linux.do/)
