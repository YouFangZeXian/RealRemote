import PinnaceCore
import PinnaceProtocol
import SwiftUI

/// macOS-inspired Control Center panel presented in the top-right corner of the remote session.
struct MacControlCenterView: View {
  @Bindable var model: AppModel
  @Bindable var session: HostSession
  let onOpenMenuBar: () -> Void
  let onOpenSettings: () -> Void
  let onOpenConnectionInfo: () -> Void
  let onToggleKeyboard: () -> Void
  let onDismiss: () -> Void

  @State private var volumePreview: Double = 0.75

  var body: some View {
    VStack(spacing: 12) {
      // Header: Mac name + active controller + close
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(session.mac.displayName)
            .font(.subheadline.weight(.bold))
          Text(controllerSummary)
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        Spacer()
        if case .other = session.controller {
          Button("接管") {
            session.takeControl()
          }
          .font(.caption.weight(.semibold))
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(Color.blue, in: Capsule())
          .foregroundStyle(.white)
        }
        Button(action: onDismiss) {
          Image(systemName: "xmark.circle.fill")
            .font(.title3)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
      }

      // Row 1: Connectivity + Display/Quality
      HStack(spacing: 10) {
        // Connectivity module
        Button {
          onDismiss()
          onOpenConnectionInfo()
        } label: {
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
              circleBadge(icon: "wifi", color: .blue)
              VStack(alignment: .leading, spacing: 1) {
                Text(pathShortTitle)
                  .font(.caption.weight(.semibold))
                Text(session.rttMs > 0 ? "\(session.rttMs) ms" : session.carrier == .quic ? "QUIC" : "TCP")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
            }
            Divider()
            HStack(spacing: 8) {
              circleBadge(
                icon: model.tailscale.isConnected ? "point.3.connected.trianglepath.dotted" : "globe",
                color: model.tailscale.isConnected ? .mint : .orange
              )
              Text(model.tailscale.isConnected ? "Tailscale 在线" : (model.signaling.hasAnyRemoteMailbox ? "远程信箱就绪" : "局域网直连"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)

        // Display & Input quick tiles
        VStack(spacing: 10) {
          Button {
            model.settings.zoomToFit.toggle()
          } label: {
            HStack(spacing: 8) {
              Image(systemName: model.settings.zoomToFit ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(model.settings.zoomToFit ? .blue : .white)
              Text(model.settings.zoomToFit ? "铺满屏幕" : "1:1 视网膜")
                .font(.caption.weight(.medium))
              Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
          }
          .buttonStyle(.plain)

          Button {
            model.settings.inputMode = model.settings.inputMode == .touchscreen ? .trackpad : .touchscreen
          } label: {
            HStack(spacing: 8) {
              Image(systemName: model.settings.inputMode == .trackpad ? "rectangle.and.hand.point.up.left.filled" : "hand.tap.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.blue)
              Text(model.settings.inputMode.title)
                .font(.caption.weight(.medium))
              Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
          }
          .buttonStyle(.plain)
        }
        .frame(width: 128)
      }

      // Row 2: Sound & Audio Module (远控声音开关 + 打开 Mac 声音设置)
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Label("Mac 声音", systemImage: model.settings.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(model.settings.audioMuted ? .secondary : .primary)
          Spacer()
          Button(model.settings.audioMuted ? "已静音" : "播放中") {
            model.settings.audioMuted.toggle()
            model.audioPlayer.isMuted = model.settings.audioMuted
            session.setAudioEnabled(!model.settings.audioMuted)
          }
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(model.settings.audioMuted ? Color.white.opacity(0.12) : Color.blue, in: Capsule())
          .buttonStyle(.plain)

          Button("声音设置") {
            session.openApp(path: "/System/Applications/System Settings.app")
            onDismiss()
          }
          .font(.caption2.weight(.medium))
          .foregroundStyle(.blue)
          .buttonStyle(.plain)
        }

        HStack(spacing: 10) {
          Image(systemName: "speaker.fill")
            .font(.caption2)
            .foregroundStyle(.secondary)
          Slider(value: Binding(
            get: { model.settings.audioMuted ? 0 : volumePreview },
            set: { newValue in
              volumePreview = newValue
              let shouldMute = newValue < 0.02
              if model.settings.audioMuted != shouldMute {
                model.settings.audioMuted = shouldMute
                model.audioPlayer.isMuted = shouldMute
                session.setAudioEnabled(!shouldMute)
              }
            }
          ), in: 0...1)
          .tint(.white)
          Image(systemName: "speaker.wave.3.fill")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      .padding(12)
      .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

      // Row 3: Performance & Stream Quality
      HStack {
        Label("连接画质", systemImage: "sparkles.tv")
          .font(.caption.weight(.semibold))
        Spacer()
        Picker("连接画质", selection: Binding(
          get: { model.settings.performancePreset },
          set: {
            model.settings.performancePreset = $0
            session.applyPerformanceSettings(isConstrained: model.isConstrainedNetwork)
          }
        )) {
          ForEach(PerformancePreset.allCases, id: \.self) { preset in
            Text(preset.title).tag(preset)
          }
        }
        .pickerStyle(.menu)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

      // Row 4: Mac Quick Actions (系统设置 / 菜单栏 / Spotlight / 切应用 / 关窗 / 小窗)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
        quickActionButton(icon: "magnifyingglass", title: "聚焦搜索") {
          pressCombo(modifier: Keysym.commandLeft, key: 0x20)
          onDismiss()
        }
        quickActionButton(icon: "menubar.rectangle", title: "菜单栏") {
          onDismiss()
          onOpenMenuBar()
        }
        quickActionButton(icon: "gearshape.fill", title: "系统设置") {
          session.openApp(path: "/System/Applications/System Settings.app")
          onDismiss()
        }
        quickActionButton(icon: "keyboard", title: "软键盘") {
          onDismiss()
          onToggleKeyboard()
        }
        quickActionButton(icon: "square.stack.3d.up", title: "切换应用") {
          pressCombo(modifier: Keysym.commandLeft, key: Keysym.tab)
        }
        quickActionButton(icon: "xmark.square", title: "关当前窗") {
          session.closeWindow(id: nil)
          onDismiss()
        }
        quickActionButton(icon: "pip.enter", title: "悬浮小窗") {
          onDismiss()
          model.videoController.startPiP()
        }
        quickActionButton(icon: "slider.horizontal.3", title: "App 设置") {
          onDismiss()
          onOpenSettings()
        }
      }
    }
    .padding(14)
    .frame(width: 316)
    .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 26, style: .continuous)
        .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
    )
    .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
    .preferredColorScheme(.dark)
  }

  private var controllerSummary: String {
    switch session.controller {
    case .you: "当前由本设备控制"
    case .other(let name): "正在观看 · \(name) 控制中"
    case .nobody: "当前空闲 · 可接管"
    }
  }

  private var pathShortTitle: String {
    switch session.pathKind {
    case .lan, .direct: "局域网直连"
    case .punched: "P2P 直连"
    case .peerRelay: "对等中继"
    case .relayed: "中继连接"
    case .unknown: "已连接"
    }
  }

  private func circleBadge(icon: String, color: Color) -> some View {
    Image(systemName: icon)
      .font(.caption.weight(.semibold))
      .foregroundStyle(.white)
      .frame(width: 28, height: 28)
      .background(color, in: Circle())
  }

  private func quickActionButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(spacing: 5) {
        Image(systemName: icon)
          .font(.subheadline.weight(.medium))
          .frame(width: 38, height: 34)
          .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        Text(title)
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 4)
    }
    .buttonStyle(.plain)
  }

  private func pressCombo(modifier: UInt32, key: UInt32) {
    session.sendInput(.key(keysym: modifier, down: true))
    session.sendInput(.key(keysym: key, down: true))
    session.sendInput(.key(keysym: key, down: false))
    session.sendInput(.key(keysym: modifier, down: false))
  }
}
