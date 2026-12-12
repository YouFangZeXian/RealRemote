# 更新日志（Changelog）

本文档记录每次推送到 GitHub 的新增功能与问题修复说明。

---

## 2026-12-12（v2）

### 修复问题
1. **修复 iPad / iPhone 移动端语音听写报错及无法识别问题**
   - 修复 `AudioPlayer` 与 `VoiceDictationService` 同时占用 `AVAudioEngine` / 切换 `AVAudioSession` 类别时的冲突：听写开始前先暂停远端音频播放器引擎，使用兼容组合（`.playAndRecord` + `.default` + `[.defaultToSpeaker, .allowBluetoothHFP]`，必要时回退 `.record`），每次新建干净的 `AVAudioEngine` 并严格校验非零硬件输入采样率与声道后再安装音频 Tap；听写结束后自动恢复播放会话。
   - 修复听写刚上屏触发 Mac `textInputMoved` 时，[SessionView.swift](file:///Users/alvin/Developer/Codex-program/RealRemote/RealRemote/Views/SessionView.swift) 误判焦点改变而频繁销毁重启识别器的问题（改为仅在文本框区域改变且非本机刚提交后才分段重启）。
   - 修复 `kAFAssistantErrorDomain 1110`（短暂停顿无语音）误报异常的问题，并为支持离线识别的语言增加端侧 `requiresOnDeviceRecognition` 自动降级兜底。

---

## 2026-12-12

### 新增功能
1. **双显示模式（「副屏不黑屏」与「黑屏隐私远控」）及启动记忆**
   - 新增 `RemoteDisplayMode`（`.secondaryScreen` 副屏不黑屏 / `.privacyBlackout` 黑屏隐私远控），自动记忆上次选择并在重启与重连时保持同步。
   - **副屏模式（不黑屏 + 窗口强隔离）**：Mac 实体屏幕保持常亮，不锁定 Mac 的程序坞（`DockHold`）与输入法（`KeyboardLayoutHold`）；平板/手机选定打开的应用适配设备分辨率独立留在虚拟屏上，Mac 实体屏上播放视频或切换其他软件不会抢占或顶掉副屏中的应用窗口。
   - **入口前快捷切换**：在设备预览卡片下直接提供「副屏模式 / 黑屏隐私」两个模式按钮（横屏位于快捷程序栏同排右侧，竖屏位于快捷程序栏正下方），同时支持在会话内「`⋯`」菜单、控制中心与设置页中实时热切换。
2. **设备卡片锚定快捷软件与直达启动**
   - 扩展 `PinnedAppsStore`，持久化缓存各 Mac 的程序坞软件、已同步应用列表与本地 PNG 图标缓存。
   - 首页设备卡片下方直接展示与远控内「快捷程序坞」同步的应用快捷入口，支持点击图标直达连接并打开对应应用，并新增首页「管理快捷软件」排序/增删弹窗。
3. **独立的声音输出与麦克风语音输入选项**
   - 在远控界面「`⋯`」菜单、控制中心与设置页中新增独立且自动记忆的 **声音输出**（`本设备` / `Mac 本机`）与 **语音输入**（`本机听写` / `Mac 原麦`，支持听写语言选择）。
   - 副屏模式下可将声音输出切至「Mac 本机」，让 Mac 继续通过自身原有音频频道正常播放视频/音乐；同时保留手机/平板端语音输入功能，并在听写结束后自动恢复 `AVAudioSession`。
4. **iPad 连续互通（通用控制）键鼠优化**
   - `InputOverlayView` 新增 `UIHoverGestureRecognizer` 悬停光标追踪、`indirectPointer` 鼠标左键拖拽与右键点击、以及 `allowedScrollTypesMask = .all` 滚轮与触控板滚动支持。

### 修复问题
1. **修复切后台及关闭画中画（PiP）后断连、衔接不紧密问题**
   - 在切后台及后台关闭 PiP 时启用 `UIApplication.beginBackgroundTask` 宽限保活，并在建立桌面会话及触发小窗前预激活 `AVAudioSession`。
   - 新增保留当前桌面画面的自动无感重连状态机（切回前台或网络恢复时自动重连、自动跳过同设备自我接管提示），修复 `.closed` 状态在 `PairingAuthOverlay` 中显示空白页以及断线只能退回设备列表的问题。
2. **修复关闭画中画回到前台后分辨率变化且无法恢复问题**
   - 过滤后台/PiP 过渡期 `GeometryReader` 的临时尺寸抖动，并在 `HostSession.resizeDisplay` 中暂存握手期尺寸，在切回前台、PiP 结束和进入 `.running` 时强制重新对齐分辨率。
   - 修复 `VideoHostUIView` 在 PiP 关闭后未重新同步 `AVSampleBufferDisplayLayer` 几何变换与布局的问题。
   - 修复服务端 `ScreenStreamer` 降级到 `0.5x` / `0.75x` 低分辨率阶梯后，在静止画面（低于 `16 KB/250ms`）下长期卡住无法回升至 `1.0x` 原生分辨率的问题。
3. **修复禁用远程音频时 Mac 本机仍被静音的问题**
   - 修复服务端 `ScreenStreamer` 无条件开启带 `.mutedWhenTapped` 的 `SystemAudioTap` 的问题：在 `audio == false` 或切换到「Mac 本机输出」时停止并释放 `SystemAudioTap`，恢复 Mac 正常音频输出。
4. **修复设备卡片右上角「`...`」菜单模式入口重复**
   - 移除卡片更多菜单中重复的「副屏不黑屏」入口，保留单一「连接远程桌面」动作，模式切换统一放在入口前与会话内「`⋯`」菜单。

---

## 2026-12-06

- `3193b65`：预置编译好的 `PinnaceCore` FFI xcframework，支持直接使用 Xcode 构建工程。
- `cfd9398`：RealRemote 开源初始版本发布（iOS/iPadOS 客户端 + macOS 多虚拟屏协同服务端）。
