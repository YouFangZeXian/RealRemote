import PinnaceCore
import PinnaceProtocol
import SwiftUI

struct AddMacSheet: View {
  @Bindable var model: AppModel
  let viewport: DisplaySize

  @Environment(\.dismiss) private var dismiss
  @State private var showingInstallGuide = false
  @State private var showingManualEntry = false
  @State private var radarPulse = false
  @State private var connectingAddress: String?
  @State private var discoverError: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 24) {
          radarHeader

          if !model.bonjour.hosts.isEmpty {
            discoveredLanSection
          }

          if !tailscaleMacPeers.isEmpty {
            tailscalePeersSection
          }

          actionRows

          if let discoverError {
            Text(discoverError)
              .font(.caption)
              .foregroundStyle(.orange)
              .multilineTextAlignment(.center)
              .padding(.horizontal)
          }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
      }
      .background(Color(.systemGroupedBackground))
      .navigationTitle("添加 Mac")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("取消") { dismiss() }
        }
      }
      .navigationDestination(isPresented: $showingManualEntry) {
        ManualMacEntryView(model: model, viewport: viewport) {
          dismiss()
        }
      }
      .sheet(isPresented: $showingInstallGuide) {
        InstallHostGuideView()
      }
    }
    .onAppear {
      model.bonjour.start()
      model.tailscale.refreshPeers()
      radarPulse = true
    }
    .onDisappear {
      model.bonjour.stop()
    }
  }

  private var tailscaleMacPeers: [TailnetPeer] {
    model.tailscale.peers.filter { !$0.ip.isEmpty && $0.os.lowercased().contains("mac") }
  }

  private var radarHeader: some View {
    VStack(spacing: 14) {
      ZStack {
        Circle()
          .stroke(Color.blue.opacity(0.14), lineWidth: 1.5)
          .frame(width: 176, height: 176)
          .scaleEffect(radarPulse ? 1.06 : 0.94)
          .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true), value: radarPulse)

        Circle()
          .fill(Color.blue.opacity(0.08))
          .overlay(
            Circle().stroke(Color.blue.opacity(0.18), lineWidth: 1)
          )
          .frame(width: 128, height: 128)

        Circle()
          .fill(Color.blue.gradient)
          .frame(width: 68, height: 68)
          .shadow(color: .blue.opacity(0.35), radius: 14, y: 4)
          .overlay {
            Image(systemName: "iphone")
              .font(.system(size: 28, weight: .semibold))
              .foregroundStyle(.white)
          }
      }
      .padding(.top, 10)

      VStack(spacing: 6) {
        Text("正在寻找设备")
          .font(.title2.bold())
        Text("在 Mac 上打开 Pinnace，点击「添加新设备」")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var discoveredLanSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("局域网发现")
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 4)

      VStack(spacing: 0) {
        ForEach(Array(model.bonjour.hosts.enumerated()), id: \.element.id) { idx, host in
          if idx > 0 { Divider().padding(.leading, 50) }
          Button {
            connectLanHost(host)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "macstudio.fill")
                .font(.title3)
                .foregroundStyle(.blue)
                .frame(width: 28)
              VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                  .font(.body.weight(.medium))
                  .foregroundStyle(.primary)
                Text(host.host ?? "局域网服务")
                  .font(.caption.monospaced())
                  .foregroundStyle(.secondary)
              }
              Spacer()
              if connectingAddress == host.id {
                ProgressView().controlSize(.small)
              } else {
                Text("配对")
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(.blue)
              }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
          }
          .buttonStyle(.plain)
        }
      }
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
  }

  private var tailscalePeersSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Tailscale 在线 Mac 节点（可异地直连）")
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 4)

      VStack(spacing: 0) {
        ForEach(Array(tailscaleMacPeers.enumerated()), id: \.element.ip) { idx, peer in
          if idx > 0 { Divider().padding(.leading, 50) }
          Button {
            connectTailscalePeer(peer)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "network")
                .font(.title3)
                .foregroundStyle(.mint)
                .frame(width: 28)
              VStack(alignment: .leading, spacing: 2) {
                Text(peer.name)
                  .font(.body.weight(.medium))
                  .foregroundStyle(.primary)
                Text("\(peer.ip) · \(peer.sameUser ? "同账号" : "共享节点")")
                  .font(.caption.monospaced())
                  .foregroundStyle(.secondary)
              }
              Spacer()
              if connectingAddress == peer.ip {
                ProgressView().controlSize(.small)
              } else {
                Text("连接")
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(.blue)
              }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
          }
          .buttonStyle(.plain)
        }
      }
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
  }

  private var actionRows: some View {
    VStack(spacing: 0) {
      Button {
        showingInstallGuide = true
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "arrow.down.circle")
            .font(.title3)
            .foregroundStyle(.blue)
            .frame(width: 28)
          Text("Mac 上还没安装 Pinnace?")
            .font(.body)
            .foregroundStyle(.primary)
          Spacer()
          Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
      }
      .buttonStyle(.plain)

      Divider().padding(.leading, 56)

      Button {
        showingManualEntry = true
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "globe")
            .font(.title3)
            .foregroundStyle(.blue)
            .frame(width: 28)
          Text("手动输入详细信息")
            .font(.body)
            .foregroundStyle(.primary)
          Spacer()
          Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
      }
      .buttonStyle(.plain)
    }
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private func connectLanHost(_ host: DiscoveredLanHost) {
    let target = host.host ?? "\(host.name).local"
    connectingAddress = host.id
    discoverError = nil
    Task {
      do {
        try await model.connectDirect(
          address: target,
          customName: host.name,
          hostKey: host.key,
          viewport: viewport
        )
        dismiss()
      } catch {
        discoverError = "连接 \(host.name) 失败：\(error.localizedDescription)"
      }
      connectingAddress = nil
    }
  }

  private func connectTailscalePeer(_ peer: TailnetPeer) {
    connectingAddress = peer.ip
    discoverError = nil
    let mac = SavedMac(
      key: "",
      computerName: peer.name,
      addresses: [],
      tailscaleIP: peer.ip,
      kind: .mac,
      source: .tailscale
    )
    Task {
      do {
        guard let coreId = model.coreIdentity,
              let conn = try await model.tailscale.dial(identity: coreId, hostKey: nil, ip: peer.ip, allowDerp: true)
        else {
          discoverError = "无法通过 Tailscale 连接到 \(peer.name)"
          connectingAddress = nil
          return
        }
        var saved = mac
        saved.key = conn.peerKey()
        model.savedMacs.upsert(saved)
        conn.close()
        model.connect(to: saved, viewport: viewport, mode: .desktop)
        dismiss()
      } catch {
        discoverError = "Tailscale 连接失败：\(error.localizedDescription)"
      }
      connectingAddress = nil
    }
  }
}

/// Matches IMG_5559: "手动输入详细信息"
struct ManualMacEntryView: View {
  @Bindable var model: AppModel
  let viewport: DisplaySize
  let onConnected: () -> Void

  @State private var name = ""
  @State private var addresses: [String] = [""]
  @State private var testStatus: TestStatus = .idle
  @State private var isConnecting = false

  enum TestStatus: Equatable {
    case idle
    case testing
    case success(String)
    case failed(String)
  }

  private var validAddresses: [String] {
    addresses.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        // 名称
        HStack {
          Text("名称")
            .font(.body)
          TextField("可选", text: $name)
            .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        // 地址
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("地址")
              .font(.subheadline.weight(.medium))
              .foregroundStyle(.secondary)
            Spacer()
            Button {
              addresses.append("")
            } label: {
              Label("添加", systemImage: "plus")
                .font(.subheadline.weight(.medium))
            }
          }
          .padding(.horizontal, 4)

          VStack(spacing: 0) {
            ForEach(addresses.indices, id: \.self) { idx in
              if idx > 0 { Divider().padding(.leading, 16) }
              HStack(spacing: 8) {
                TextField("mac.local 或 192.168.1.20", text: $addresses[idx])
                  .textInputAutocapitalization(.never)
                  .autocorrectionDisabled()
                  .keyboardType(.URL)
                Text(": 5988")
                  .font(.body.monospaced())
                  .foregroundStyle(.secondary)
                if addresses.count > 1 {
                  Button {
                    addresses.remove(at: idx)
                  } label: {
                    Image(systemName: "minus.circle.fill")
                      .foregroundStyle(.secondary)
                  }
                  .buttonStyle(.plain)
                }
              }
              .padding(.horizontal, 16)
              .padding(.vertical, 14)
            }

            Divider().padding(.leading, 16)

            Button {
              runConnectionTest()
            } label: {
              HStack(spacing: 10) {
                if case .testing = testStatus {
                  ProgressView().controlSize(.small)
                } else {
                  Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(.blue)
                }
                Text("测试连接")
                  .foregroundStyle(.primary)
                Spacer()
                if case .success(let addr) = testStatus {
                  Text("可达 · \(addr)")
                    .font(.caption)
                    .foregroundStyle(.green)
                } else if case .failed(let msg) = testStatus {
                  Text(msg)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                }
              }
              .padding(.horizontal, 16)
              .padding(.vertical, 14)
            }
            .buttonStyle(.plain)
            .disabled(validAddresses.isEmpty)
          }
          .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

          Text("连接时会同时尝试连接以选择最优的链路。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
        }

        Button {
          connectAndSave()
        } label: {
          HStack {
            Spacer()
            if isConnecting {
              ProgressView().tint(.white)
            } else {
              Text("添加并连接")
                .font(.body.weight(.semibold))
            }
            Spacer()
          }
          .padding(.vertical, 15)
          .background(
            validAddresses.isEmpty ? Color(.tertiarySystemFill) : Color.blue,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
          )
          .foregroundStyle(validAddresses.isEmpty ? Color.secondary : Color.white)
        }
        .buttonStyle(.plain)
        .disabled(validAddresses.isEmpty || isConnecting)
        .padding(.top, 6)
      }
      .padding(18)
    }
    .background(Color(.systemGroupedBackground))
    .navigationTitle("手动输入详细信息")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func runConnectionTest() {
    let targets = validAddresses
    guard !targets.isEmpty else { return }
    testStatus = .testing
    Task {
      for target in targets {
        if await BonjourBrowser.quickTCPProbe(address: target, timeout: .seconds(2)) {
          testStatus = .success(target)
          return
        }
      }
      testStatus = .failed("端口 5988 不可达")
    }
  }

  private func connectAndSave() {
    let targets = validAddresses
    guard let primary = targets.first else { return }
    isConnecting = true
    Task {
      do {
        try await model.connectDirect(
          address: primary,
          customName: name.trimmingCharacters(in: .whitespacesAndNewlines),
          hostKey: nil,
          viewport: viewport
        )
        onConnected()
      } catch {
        testStatus = .failed(error.localizedDescription)
      }
      isConnecting = false
    }
  }
}

private struct InstallHostGuideView: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          Label("需要 Apple Silicon 芯片的 Mac（macOS 26 及以上）", systemImage: "cpu")
          Label("从 GitHub Releases 下载 PinnaceHost-<版本>.dmg 并拖入「应用程序」", systemImage: "arrow.down.doc")
          Label("首次打开按引导授予「辅助功能」「屏幕录制」「录制音频」权限", systemImage: "checkmark.shield")
          Label("局域网点击菜单栏「添加新设备」，或开启 Tailscale / Cloudflare 实现异地连接", systemImage: "globe")
        } header: {
          Text("安装步骤")
        }

        Section {
          Link("打开 PinnaceHost GitHub Releases", destination: URL(string: "https://github.com/hiouttime/PinnaceHost/releases")!)
        }
      }
      .navigationTitle("安装 Pinnace Host")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }
        }
      }
    }
  }
}
