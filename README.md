# RealRemote

原生 SwiftUI 打造的 **iPhone / iPad + macOS** 开源低延迟远控套件：基于开源加密传输内核与 macOS 私有虚拟显示器，支持**双移动设备同时独立远控同一台 Mac 上的不同软件**（各享独立虚拟显示器与各自屏幕比例，互不抢屏）、**默认不黑屏**保持 Mac 主屏幕常亮，并针对手机单手操作、iPad 蓝牙键盘与中文语音输入做了深度适配。

---

## 核心特性

### 1. 真双端独立多虚拟屏协同（macOS `RealRemote.app`）
- **独立 `ClientStage` 架构**：每台连入的 iPhone / iPad 各自拥有独立的 `VirtualDisplay`（1:1 对齐各自设备的分辨率、横竖屏比例与动态 HDR 协商）、独立 `StageWindows` 窗口隔离与 `ScreenStreamer` 推流。
- **接管 vs 协助动态切换**：
  - **接管远控**：把另一台设备当前正在使用的软件平滑迁移到自己设备的虚拟屏幕上并自动适配分辨率；
  - **协助模式**：各自操控完全不同的 Mac 软件（例如 iPad 写代码 / 看 Antigravity，iPhone 同时看 Quark / Muse，互不覆盖、各自拥有独立的顶部应用菜单栏与 Touch Bar）。
  - **动态解锁**：当首台设备切换到其他软件后，另一台设备会实时解除原软件的独占锁定。
- **默认不黑屏**：连接后 Mac 物理主屏幕默认保持正常显示（不遮蔽黑屏）；如在公共场合需要隐私遮屏，可在 Mac 菜单栏 `RealRemote → 设置` 中手动开启「连接时黑屏遮蔽 Mac」。

### 2. 原生 iOS / iPadOS 客户端（`RealRemote`）
- **自适应界面布局**：
  - 竖屏模式：底部正中「上拉横条」唤起启动台（支持半拉快速切窗、全拉与长按拖拽固定至顶部快捷程序坞），下方对称 4 钮（当前应用菜单栏 | 语音 | 控制中心 | 更多）；
  - 横屏模式：启动台改从**右侧滑入停靠**（支持半拉 / 全拉向中间展开，避免误触系统底部 Home 条），右侧竖向功能栏直达控制中心、当前应用菜单栏、启动台、语音、键盘与更多。
- **全能键盘与语音输入**：
  - 软键盘顶部带**实时输入与拼音组词预览条**，盲打不丢字；输入时根据光标位置智能上移远控画布，不挤压 Mac 虚拟屏比例；
  - 完整支持 **iPad 蓝牙/外接硬件键盘**：方向键（↑/↓/←/→）、Backspace、Return、Forward Delete、Esc、Tab 及 `⌘/⌥/⌃/⇧` 组合快捷键直达 Mac（并在中文拼音候选框激活时自动放行选词）；
  - 系统原生语音听写（点按持续听写 / 长按说话上滑取消，焦点切换自动分段上屏）。
- **加密通信**：内置后量子混合密钥协商（`X25519MLKEM768` + TLS 1.3 ALPN `pinnace/1`）与 QUIC/TCP 双栈传输，支持局域网 Bonjour、IP 直连、Tailscale 与可选 Cloudflare 远程中继。

---

## ⚠️ 重要使用与免费开源提醒（自签名续期 & 账号说明）

**本项目所有核心远控功能均完全免费开源使用，无需购买任何第三方订阅。** 关于 Apple 账号签名与权限限制，请特别注意以下几点：

### 1. 免费个人 Apple ID 即可编译使用（7 天自签名续期提醒）
- **Mac 服务端（`/Applications/RealRemote.app`）**：
  - 使用**免费个人 Apple ID** 即可直接在 Xcode 编译并安装到本机 `/Applications/RealRemote.app`，**无 7 天过期限制**，可永久免费运行。
- **iOS / iPadOS 客户端（iPhone / iPad）**：
  - 使用**免费个人 Apple ID** 通过 Xcode 线刷或局域网推送安装到自己的手机与平板**完全免费**；
  - 受苹果官方个人免费证书政策限制，**免费自签名 App 的描述文件有效期为 7 天**。超过 7 天后系统会提示无法打开，此时只需：
    - 方式 A：用 Mac 重新打开 Xcode `Cmd+R` / 运行安装脚本重推一次即可无缝续期 7 天（本地配置与已配对主机记录不会丢失）；
    - 方式 B：导出未签名/个人签名包后配合 **SideStore / AltStore / Sideloadly** 等个人自签名工具定期自动或一键续期。

### 2. 唯一需要付费 Apple Developer 账号的功能：iCloud 远程发现
- **需要付费账号（$99 / 年）的情况**：
  - 仅 **iCloud（CloudKit 设备目录 + APNs 静默推送唤醒）** 需要付费 Apple Developer 账号（苹果仅向付费账号开放 `com.apple.developer.icloud-container-identifiers` 与 `aps-environment` 推送权限）。
- **其他所有连接方式均 100% 免费，无需付费苹果账号**：
  - **局域网直连（Bonjour 自动发现 / 局域网 IP）**：免费、零延迟、即配即用；
  - **Tailscale 跨网直连**：免费组网穿透，出门在外通过 Tailscale 虚拟局域网同样点对点直连家中 Mac；
  - **Cloudflare 远程通道（可选）**：使用 Cloudflare 免费套餐（Workers / D1 / TURN）即可免费打通公网信令与转发，不依赖苹果付费服务。

### 3. Mac 首次运行授权提示
- 首次启动自编译的 Mac 端 `/Applications/RealRemote.app` 时，请按引导在 Mac「系统设置 → 隐私与安全性」中授予 **辅助功能**、**屏幕录制**（及按需开启**系统音频录制**）权限，然后在 iPhone / iPad 客户端中输入 Mac 面板显示的 6 位配对码完成首次信任配对。

---

## 快速编译与部署

仓库内已预置编译好的 `Vendor/PinnaceHost/Packages/PinnaceCore/pinnace_ffiFFI.xcframework`，**无需在本机安装 Rust / Cargo 环境**，直接使用 Xcode 即可编译全部双端代码。

### 1. 配置个人签名 Team ID
1. 复制客户端签名配置模板并填入你自己的 Apple Team ID（在 Xcode Settings → Accounts 中可查看，个人免费账号也有 Team ID）：
   ```zsh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```
2. 复制 Mac 端签名配置模板：
   ```zsh
   cp Vendor/PinnaceHost/Config/Local.xcconfig.example Vendor/PinnaceHost/Config/Local.xcconfig
   ```
3. 编辑两份 `Local.xcconfig`，填入你的 `DEVELOPMENT_TEAM` 与自定义 Bundle ID 前缀（例如 `com.yourname`）。

### 2. 编译并安装 Mac 服务端（`RealRemote.app`）
```zsh
set -euo pipefail
xcodebuild -project Vendor/PinnaceHost/PinnaceHost.xcodeproj \
  -scheme PinnaceHost -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/MacDerivedData \
  -allowProvisioningUpdates build

pkill -x RealRemote || true
rm -rf /Applications/RealRemote.app
ditto .build/MacDerivedData/Build/Products/Release/RealRemote.app /Applications/RealRemote.app
open -n /Applications/RealRemote.app
```

### 3. 编译并安装 iOS / iPadOS 客户端
打开根目录的 `RealRemote.xcodeproj` 选中你的 iPhone / iPad 直接运行，或使用命令行编译安装：
```zsh
set -euo pipefail
xcodebuild -project RealRemote.xcodeproj \
  -scheme RealRemote \
  -destination 'generic/platform=iOS' \
  -derivedDataPath .build/DerivedData \
  -allowProvisioningUpdates build

# 将 <DEVICE_UDID> 替换为 xcrun devicectl list devices 查到的设备 UDID
xcrun devicectl device install app --device <DEVICE_UDID> \
  .build/DerivedData/Build/Products/Debug-iphoneos/RealRemote.app
```

---

## 目录结构
- `RealRemote/`：原生 SwiftUI iOS & iPadOS 客户端源码（协议会话、视频硬解、音频、触控/蓝牙键盘/语音输入、启动台与控制面板）
- `Config/`：iOS/iPadOS 工程签名、Info.plist 与权限配置（不含个人敏感配置）
- `Vendor/PinnaceHost/`：基于开源 [PinnaceHost](https://github.com/hiouttime/PinnaceHost)（Apache-2.0）改造的 Mac 服务端（`ClientStage` 多虚拟屏隔离、默认无黑屏、RealRemote 定制界面与内核 Swift Package）

---

## 开源协议与致谢
- 本项目基于 **Apache License 2.0** 开源（详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)）。
- 传输核心与 Mac 虚拟显示底层基于开源项目 [PinnaceHost](https://github.com/hiouttime/PinnaceHost) 进行多屏重构与跨端功能扩展。
