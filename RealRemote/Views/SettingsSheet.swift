import AuthenticationServices
import PinnaceCloudflare
import PinnaceCore
import PinnaceProtocol
import SwiftUI
import UIKit

/// Matches IMG_5554, IMG_5555, IMG_5556: 互联 (iCloud/Tailscale/Cloudflare), 操作, 流量, 小窗
struct SettingsSheet: View {
  @Bindable var model: AppModel
  @Environment(\.dismiss) private var dismiss

  @State private var tailscaleExpanded = false
  @State private var cloudflareExpanded = false
  @State private var iCloudExpanded = false
  @State private var cfAPITokenInput = ""
  @State private var cfAuthMode: CFAuthMode = .apiToken
  @State private var showingTrafficAlert = false
  @State private var selectedGesture: GestureGuideItem = .tap
  @State private var copiedTSIP = false

  enum CFAuthMode: String, CaseIterable {
    case apiToken = "API Token（推荐本地直连）"
    case oauth = "OAuth PKCE"
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          interconnectSection
          operationSection
          audioAndVoiceSection
          trafficSection
          pipSection
          identityInfoSection
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
      }
      .background(Color(.systemGroupedBackground))
      .navigationTitle("设置")
      .navigationBarTitleDisplayMode(.large)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }
            .fontWeight(.semibold)
        }
      }
      .alert("流量统计", isPresented: $showingTrafficAlert) {
        Button("清零统计", role: .destructive) {
          model.traffic.resetAll()
        }
        Button("关闭", role: .cancel) {}
      } message: {
        Text(
          "累计流量：\(TrafficTracker.formatBytes(model.traffic.totalBytes))\n本次会话下行：\(TrafficTracker.formatBytes(model.traffic.sessionRxBytes))\n本次会话上行：\(TrafficTracker.formatBytes(model.traffic.sessionTxBytes))"
        )
      }
    }
  }

  // MARK: - 1. 互联 (iCloud / Tailscale / Cloudflare)

  private var interconnectSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("互联")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 8)

      VStack(spacing: 0) {
        iCloudRow
        Divider().padding(.leading, 56)
        tailscaleRow
        Divider().padding(.leading, 56)
        cloudflareRow
      }
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("即便离开同一局域网，也能与设备随时连接。")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
  }

  private var iCloudRow: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.snappy(duration: 0.2)) { iCloudExpanded.toggle() }
      } label: {
        HStack(spacing: 14) {
          Image(systemName: "cloud.fill")
            .font(.title2)
            .foregroundStyle(.blue)
            .frame(width: 30)

          VStack(alignment: .leading, spacing: 2) {
            Text("iCloud")
              .font(.body.weight(.medium))
              .foregroundStyle(.primary)
            Text(iCloudSubtitle)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }

          Spacer()

          Image(systemName: iCloudExpanded ? "chevron.down" : "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
      }
      .buttonStyle(.plain)

      if iCloudExpanded {
        VStack(alignment: .leading, spacing: 10) {
          Text("iCloud (CloudKit) 需付费 Apple 开发者账号并将同一 iCloud 容器签名到自编译 Mac Host 与移动端。如暂用免费本地无限续签，请直接使用下方 Tailscale 或 Cloudflare。")
            .font(.caption)
            .foregroundStyle(.secondary)

          TextField("自定义 iCloud 容器 ID（如 iCloud.com.yourname.pinnace）", text: Binding(
            get: { model.settings.customICloudContainerID },
            set: { model.settings.customICloudContainerID = $0 }
          ))
          .textFieldStyle(.roundedBorder)
          .font(.caption.monospaced())
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()

          HStack {
            Spacer()
            Button("应用并同步") {
              model.signaling.configureICloudIfAvailable()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
          }
        }
        .padding(.leading, 60)
        .padding(.trailing, 16)
        .padding(.bottom, 14)
      }
    }
  }

  private var iCloudSubtitle: String {
    switch model.signaling.iCloudPhase {
    case .on: "已连接 · \(model.signaling.iCloudHosts.count) 台主机"
    case .connecting: "正在同步…"
    case .unavailable(let reason): reason
    }
  }

  private var tailscaleRow: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 14) {
        TailscaleGridIcon()
          .frame(width: 30, height: 30)

        VStack(alignment: .leading, spacing: 2) {
          Text("Tailscale")
            .font(.body.weight(.medium))
          if let ip = model.tailscale.ipv4 {
            Text(ip)
              .font(.subheadline.monospaced())
              .foregroundStyle(.orange)
          } else {
            Text(model.tailscale.statusText)
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }

        Spacer()

        if let ip = model.tailscale.ipv4 {
          Button {
            UIPasteboard.general.string = ip
            copiedTSIP = true
            Task {
              try? await Task.sleep(for: .seconds(1.5))
              copiedTSIP = false
            }
          } label: {
            Image(systemName: copiedTSIP ? "checkmark" : "doc.on.doc")
              .foregroundStyle(copiedTSIP ? .green : .secondary)
          }
          .buttonStyle(.plain)
          .padding(.trailing, 6)
        }

        Button {
          withAnimation(.snappy(duration: 0.2)) { tailscaleExpanded.toggle() }
        } label: {
          Image(systemName: tailscaleExpanded ? "chevron.down" : "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 14)
      .contentShape(Rectangle())
      .onTapGesture {
        withAnimation(.snappy(duration: 0.2)) { tailscaleExpanded.toggle() }
      }

      if tailscaleExpanded {
        tailscaleDetails
          .padding(.leading, 60)
          .padding(.trailing, 16)
          .padding(.bottom, 14)
      }
    }
  }

  @ViewBuilder
  private var tailscaleDetails: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch model.tailscale.phase {
      case .off:
        HStack(spacing: 10) {
          Button("自定义 Headscale / AuthKey") {
            model.tailscale.configure()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)

          Spacer()

          Button("登录 Tailscale") {
            model.tailscale.signIn(custom: false) { url in
              UIApplication.shared.open(url)
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
        }

      case .configuring:
        VStack(alignment: .leading, spacing: 8) {
          TextField("控制服务器 URL（留空使用官方 Tailscale）", text: Binding(
            get: { model.tailscale.customControlURL },
            set: { model.tailscale.customControlURL = $0 }
          ))
            .textFieldStyle(.roundedBorder)
            .font(.caption)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          SecureField("Auth Key（可选，tskey-auth-...）", text: Binding(
            get: { model.tailscale.authKey },
            set: { model.tailscale.authKey = $0 }
          ))
            .textFieldStyle(.roundedBorder)
            .font(.caption)
          HStack {
            Button("取消") { model.tailscale.cancel() }
              .controlSize(.small)
            Spacer()
            Button("连接") {
              model.tailscale.signIn(custom: true) { url in
                UIApplication.shared.open(url)
              }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
          }
        }

      case .signingIn:
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
          Text(model.tailscale.authURL == nil ? "正在初始化节点…" : "请在浏览器完成授权")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Spacer()
          if let url = model.tailscale.authURL {
            Button("重新打开") { UIApplication.shared.open(url) }
              .controlSize(.small)
          }
          Button("取消") { model.tailscale.cancel() }
            .controlSize(.small)
        }

      case .on(let status):
        HStack {
          Text(status.connected ? "已在线 · \(status.peerCount) 台节点" : "正在重连…")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Spacer()
          Button("退出") {
            model.tailscale.signOut()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }

        if let failure = model.tailscale.failure {
          Text(failure.message)
            .font(.caption.monospaced())
            .foregroundStyle(.orange)
        }
      }

      if case .off = model.tailscale.phase, let failure = model.tailscale.failure {
        Text(failure.message)
          .font(.caption.monospaced())
          .foregroundStyle(.orange)
      }
    }
  }

  private var cloudflareRow: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 14) {
        Image(systemName: "cloud.sun.fill")
          .font(.title2)
          .foregroundStyle(.orange)
          .frame(width: 30)

        VStack(alignment: .leading, spacing: 2) {
          Text("Cloudflare")
            .font(.body.weight(.medium))
          Text(cloudflareSubtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }

        Spacer()

        Image(systemName: cloudflareExpanded ? "chevron.down" : "chevron.right")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 14)
      .contentShape(Rectangle())
      .onTapGesture {
        withAnimation(.snappy(duration: 0.2)) { cloudflareExpanded.toggle() }
      }

      if cloudflareExpanded {
        cloudflareDetails
          .padding(.leading, 60)
          .padding(.trailing, 16)
          .padding(.bottom, 14)
      }
    }
  }

  private var cloudflareSubtitle: String {
    switch model.signaling.cloudflarePhase {
    case .off: "未连接"
    case .signingIn: "正在连接…"
    case .on: "已连接"
    }
  }

  @ViewBuilder
  private var cloudflareDetails: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch model.signaling.cloudflarePhase {
      case .on(let accountName):
        HStack {
          Text("\(accountName) · \(model.signaling.cloudflareHosts.count) 台主机")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Spacer()
          Button("刷新") {
            Task { await model.signaling.refreshCloudflareHosts() }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          Button("退出") {
            model.signaling.signOutCloudflare()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }

        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("资源用量")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
            Spacer()
            Toggle("已开通付费版", isOn: Binding(
              get: { model.settings.cloudflarePaysForWorkers },
              set: { model.settings.cloudflarePaysForWorkers = $0 }
            ))
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.mini)
          }

          if let usage = model.signaling.cloudflareUsage {
            let meters = usage.meters(paysForWorkers: model.settings.cloudflarePaysForWorkers)
            ForEach(Array(meters.enumerated()), id: \.offset) { _, meter in
              VStack(alignment: .leading, spacing: 3) {
                HStack {
                  Text(meter.title)
                    .font(.caption.weight(.medium))
                  Spacer()
                  Text(meter.summaryText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                ProgressView(value: meter.fraction)
                  .tint(meter.fraction > 0.85 ? .orange : .blue)
              }
            }
          } else {
            Text("正在读取用量…")
              .font(.caption)
              .foregroundStyle(.secondary)
              .task { await model.signaling.refreshCloudflareUsage() }
          }
        }
        .padding(.top, 4)

      case .signingIn:
        HStack {
          ProgressView().controlSize(.small)
          Text("正在验证 Cloudflare 账户…")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }

      case .off:
        Picker("登录方式", selection: $cfAuthMode) {
          ForEach(CFAuthMode.allCases, id: \.self) { mode in
            Text(mode.rawValue).tag(mode)
          }
        }
        .pickerStyle(.segmented)

        if cfAuthMode == .apiToken {
          Text("在 Cloudflare 控制台创建拥有 D1:Edit 与 Realtime:Edit 权限的 API Token 即可免域名回调直连。")
            .font(.caption)
            .foregroundStyle(.secondary)
          SecureField("粘贴 Cloudflare API Token", text: $cfAPITokenInput)
            .textFieldStyle(.roundedBorder)
            .font(.caption)
          HStack {
            Spacer()
            Button("验证并连接") {
              Task {
                await model.signaling.signInCloudflareWithAPIToken(cfAPITokenInput)
                cfAPITokenInput = ""
              }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(cfAPITokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        } else {
          TextField("OAuth Client ID", text: Binding(
            get: { model.settings.customCloudflareClientID },
            set: { model.settings.customCloudflareClientID = $0 }
          ))
          .textFieldStyle(.roundedBorder)
          .font(.caption.monospaced())
          .textInputAutocapitalization(.never)
          TextField("Redirect URL", text: Binding(
            get: { model.settings.customCloudflareRedirectURL },
            set: { model.settings.customCloudflareRedirectURL = $0 }
          ))
          .textFieldStyle(.roundedBorder)
          .font(.caption.monospaced())
          .textInputAutocapitalization(.never)
          HStack {
            Spacer()
            Button("浏览器 OAuth 登录") {
              Task {
                let anchor = UIApplication.shared.connectedScenes
                  .compactMap { $0 as? UIWindowScene }
                  .flatMap(\.windows)
                  .first(where: \.isKeyWindow)
                await model.signaling.signInCloudflareOAuth(anchor: anchor)
              }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
          }
        }
      }

      if let err = model.signaling.cloudflareFailure {
        Text(err)
          .font(.caption)
          .foregroundStyle(.orange)
      }
    }
  }

  // MARK: - 2. 操作 (Input Mode & Gesture Guide Card)

  private var operationSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("操作")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 8)

      VStack(spacing: 0) {
        HStack {
          Text("默认显示模式")
            .font(.body)
          Spacer()
          Picker("默认显示模式", selection: Binding(
            get: { model.settings.remoteDisplayMode },
            set: { model.setRemoteDisplayMode($0) }
          )) {
            ForEach(RemoteDisplayMode.allCases, id: \.self) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)

        Divider().padding(.leading, 16)

        HStack {
          Text("默认操作方式")
            .font(.body)
          Spacer()
          Picker("默认操作方式", selection: Binding(
            get: { model.settings.inputMode },
            set: { model.settings.inputMode = $0 }
          )) {
            ForEach(InputMode.allCases, id: \.self) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)

        Divider().padding(.leading, 16)

        HStack(alignment: .top, spacing: 12) {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(GestureGuideItem.allCases, id: \.self) { item in
              Button {
                withAnimation(.snappy(duration: 0.2)) { selectedGesture = item }
              } label: {
                VStack(alignment: .leading, spacing: 2) {
                  Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selectedGesture == item ? .blue : .primary)
                  if selectedGesture == item {
                    Text(item.subtitle(for: model.settings.inputMode))
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                  selectedGesture == item ? Color.blue.opacity(0.1) : Color.clear,
                  in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
              }
              .buttonStyle(.plain)
            }
          }
          .frame(maxWidth: .infinity)

          GesturePreviewMockup(selected: selectedGesture)
            .frame(width: 130, height: 220)
        }
        .padding(14)
      }
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("直观，简单的触控操作。")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
  }

  // MARK: - 3. 音频与语音

  private var audioAndVoiceSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("音频与语音")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 8)

      VStack(spacing: 0) {
        HStack {
          Text("声音输出")
            .font(.body)
          Spacer()
          Picker("声音输出", selection: Binding(
            get: { model.settings.audioOutputMode },
            set: { model.setAudioOutputMode($0) }
          )) {
            ForEach(AudioOutputMode.allCases, id: \.self) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)

        Divider().padding(.leading, 16)

        HStack {
          Text("麦克风输入")
            .font(.body)
          Spacer()
          Picker("麦克风输入", selection: Binding(
            get: { model.settings.voiceInputMode },
            set: { model.settings.voiceInputMode = $0 }
          )) {
            ForEach(VoiceInputMode.allCases, id: \.self) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)

        if model.settings.voiceInputMode == .thisDeviceDictation {
          Divider().padding(.leading, 16)

          HStack {
            Text("语音听写语言")
              .font(.body)
            Spacer()
            Picker("语音听写语言", selection: Binding(
              get: { model.settings.voiceInputLocale },
              set: { model.settings.voiceInputLocale = $0 }
            )) {
              ForEach(VoiceInputLocale.allCases, id: \.self) { locale in
                Text(locale.title).tag(locale)
              }
            }
            .pickerStyle(.menu)
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
        }
      }
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("默认输出与语音输入均在远控端。把 iPad/手机当副屏时，可将声音输出切到「Mac 本机输出」，声音仍走 Mac 原音频频道；也可在远控界面「⋯」中随时切换并自动记忆。")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
  }

  // MARK: - 4. 流量

  private var trafficSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("流量")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 8)

      VStack(spacing: 0) {
        Button {
          showingTrafficAlert = true
        } label: {
          HStack {
            Text("流量统计")
              .foregroundStyle(.primary)
            Spacer()
            Text(TrafficTracker.formatBytes(model.traffic.totalBytes))
              .foregroundStyle(.secondary)
              .monospacedDigit()
            Image(systemName: "chevron.right")
              .font(.footnote.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 14)
        }
        .buttonStyle(.plain)

        Divider().padding(.leading, 16)

        Toggle("自适应流量节省", isOn: Binding(
          get: { model.settings.adaptiveBandwidthSaver },
          set: { model.settings.adaptiveBandwidthSaver = $0 }
        ))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      }
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("若使用蜂窝网络或连接到计费的网络时，在设备连接性能的配置基础上自动地调整配置以节省更多流量。")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
  }

  // MARK: - 4. 小窗

  private var pipSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("小窗")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 8)

      VStack(spacing: 0) {
        Toggle("自动进入小窗", isOn: Binding(
          get: { model.settings.autoPiP },
          set: {
            model.settings.autoPiP = $0
            model.videoController.setAutoPiP($0)
          }
        ))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      }
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("默认关闭后台自动画中画；仅在开启本项或手动点击「小窗」时触发画中画。")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
  }

  // MARK: - 5. 本机设备公钥

  private var identityInfoSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("本机加密身份")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 8)

      HStack {
        Text("P-256 指纹")
          .font(.subheadline)
        Spacer()
        Text(model.ownIdentity.map { String($0.key.prefix(16)) + "…" } ?? "不可用")
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 14)
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }
}

private enum GestureGuideItem: CaseIterable {
  case tap, doubleTap, secondaryClick, drag, scroll, pinch

  var title: String {
    switch self {
    case .tap: "点按"
    case .doubleTap: "连按两次"
    case .secondaryClick: "辅助点按"
    case .drag: "拖移"
    case .scroll: "滚动"
    case .pinch: "放大或缩小"
    }
  }

  func subtitle(for mode: InputMode) -> String {
    switch (self, mode) {
    case (.tap, .touchscreen): "单指轻点"
    case (.tap, .trackpad): "单指轻点左键"
    case (.doubleTap, _): "快速轻点两下"
    case (.secondaryClick, .touchscreen): "静止长按或双指轻点"
    case (.secondaryClick, .trackpad): "双指轻点或长按"
    case (.drag, .touchscreen): "单指长按后拖动"
    case (.drag, .trackpad): "移动光标并拖拽"
    case (.scroll, .touchscreen): "单指或双指上下左右滑动"
    case (.scroll, .trackpad): "双指上下左右滑动"
    case (.pinch, _): "双指张开或捏合"
    }
  }
}

private struct GesturePreviewMockup: View {
  let selected: GestureGuideItem

  var body: some View {
    RoundedRectangle(cornerRadius: 22, style: .continuous)
      .fill(Color(.systemBackground))
      .overlay(
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .stroke(Color(.separator).opacity(0.4), lineWidth: 2)
      )
      .overlay {
        VStack(spacing: 10) {
          Capsule()
            .fill(Color(.tertiaryLabel).opacity(0.4))
            .frame(width: 28, height: 4)
            .padding(.top, 10)

          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(0..<6, id: \.self) { idx in
              RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(idx == 2 && selected == .tap ? Color.blue : Color.blue.opacity(0.7))
                .frame(height: 24)
            }
          }
          .padding(.horizontal, 12)

          VStack(spacing: 4) {
            ForEach(0..<5, id: \.self) { _ in
              Capsule()
                .fill(Color(.quaternaryLabel))
                .frame(height: 5)
            }
          }
          .padding(.horizontal, 12)

          Spacer()

          Image(systemName: iconForGesture)
            .font(.title3)
            .foregroundStyle(.blue)
            .padding(.bottom, 10)
        }
      }
  }

  private var iconForGesture: String {
    switch selected {
    case .tap: "hand.tap.fill"
    case .doubleTap: "hand.tap"
    case .secondaryClick: "contextualmenu.and.cursorarrow"
    case .drag: "hand.draw.fill"
    case .scroll: "arrow.up.and.down"
    case .pinch: "arrow.up.left.and.arrow.down.right"
    }
  }
}

/// 3x3 Tailscale dot grid icon matching IMG_5554.
struct TailscaleGridIcon: View {
  var body: some View {
    VStack(spacing: 3) {
      HStack(spacing: 3) {
        dot(active: false); dot(active: false); dot(active: false)
      }
      HStack(spacing: 3) {
        dot(active: true); dot(active: true); dot(active: true)
      }
      HStack(spacing: 3) {
        dot(active: false); dot(active: true); dot(active: false)
      }
    }
  }

  private func dot(active: Bool) -> some View {
    Circle()
      .fill(active ? Color.primary : Color.secondary.opacity(0.35))
      .frame(width: 5.5, height: 5.5)
  }
}
