import PinnaceCore
import SwiftUI

struct DeviceListView: View {
  @Bindable var model: AppModel

  @State private var searchText = ""
  @State private var showingSettings = false
  @State private var showingAddMac = false
  @State private var renamingMac: SavedMac?
  @State private var renameDraft = ""
  @State private var viewportSize: CGSize = .zero

  private var filteredHosts: [SavedMac] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !query.isEmpty else { return model.savedMacs.hosts }
    return model.savedMacs.hosts.filter { mac in
      mac.displayName.lowercased().contains(query)
        || mac.computerName.lowercased().contains(query)
        || mac.addresses.contains { $0.lowercased().contains(query) }
        || (mac.tailscaleIP?.lowercased().contains(query) ?? false)
    }
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .bottom) {
        Color(.systemGroupedBackground)
          .ignoresSafeArea()

        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            topBar
            titleRow
            remoteBannerIfDisconnected
            hostsContent(in: proxy.size)
          }
          .padding(.horizontal, 18)
          .padding(.top, 8)
          .padding(.bottom, 96)
        }
        .refreshable {
          await model.refreshReachability()
        }

        bottomFloatingBar
      }
      .onAppear { viewportSize = proxy.size }
      .onChange(of: proxy.size) { _, newSize in viewportSize = newSize }
    }
    .sheet(isPresented: $showingSettings) {
      SettingsSheet(model: model)
    }
    .sheet(isPresented: $showingAddMac) {
      AddMacSheet(model: model, viewport: currentViewport)
    }
    .alert("重命名设备", isPresented: Binding(
      get: { renamingMac != nil },
      set: { if !$0 { renamingMac = nil } }
    )) {
      TextField("自定义名称", text: $renameDraft)
      Button("取消", role: .cancel) { renamingMac = nil }
      Button("保存") {
        if let mac = renamingMac {
          model.savedMacs.rename(hostKey: mac.key, customName: renameDraft.isEmpty ? nil : renameDraft)
        }
        renamingMac = nil
      }
    }
  }

  private var currentViewport: DisplaySize {
    let baseWidth = viewportSize.width > 0 ? viewportSize.width : 393
    let baseHeight = viewportSize.height > 0 ? viewportSize.height : 759
    let isLandscapeRail = baseWidth > 740 || baseWidth > baseHeight
    let railWidth: CGFloat = isLandscapeRail ? 74 : 0
    let bottomReserve: CGFloat = isLandscapeRail ? 0 : 72
    let w = max(320, Int((baseWidth - railWidth).rounded()))
    let h = max(320, Int((baseHeight - bottomReserve).rounded()))
    return DisplaySize(width: w, height: h)
  }

  // MARK: - Top Chrome

  private var topBar: some View {
    HStack {
      Button {
        showingSettings = true
      } label: {
        Image(systemName: "gearshape")
          .font(.system(size: 20, weight: .medium))
          .foregroundStyle(.primary)
          .frame(width: 44, height: 44)
          .background(.ultraThinMaterial, in: Circle())
          .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
      }
      .buttonStyle(.plain)

      Spacer()

      Button {
        showingAddMac = true
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 21, weight: .medium))
          .foregroundStyle(.primary)
          .frame(width: 44, height: 44)
          .background(.ultraThinMaterial, in: Circle())
          .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
      }
      .buttonStyle(.plain)
    }
  }

  private var titleRow: some View {
    HStack(alignment: .firstTextBaseline) {
      Text("RealRemote")
        .font(.system(size: 36, weight: .bold))
      Spacer()
      if model.isRefreshingReachability {
        ProgressView()
          .controlSize(.small)
      }
    }
  }

  @ViewBuilder
  private var remoteBannerIfDisconnected: some View {
    if !model.tailscale.isConnected && !model.signaling.hasAnyRemoteMailbox {
      Button {
        showingSettings = true
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "globe.badge.chevron.backward")
            .font(.title3)
            .foregroundStyle(.blue)
          VStack(alignment: .leading, spacing: 2) {
            Text("开启异地连接")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
            Text("在设置中登录 Tailscale 或 Cloudflare，离开局域网也能随时直连 Mac")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      }
      .buttonStyle(.plain)
    }
  }

  // MARK: - Device List / Grid

  @ViewBuilder
  private func hostsContent(in size: CGSize) -> some View {
    if filteredHosts.isEmpty {
      emptyState
    } else {
      switch model.settings.deviceListLayout {
      case .largeList:
        LazyVStack(spacing: 14) {
          ForEach(filteredHosts) { mac in
            largeCard(mac)
          }
        }
      case .smallList:
        LazyVStack(spacing: 10) {
          ForEach(filteredHosts) { mac in
            smallRow(mac)
          }
        }
      case .grid:
        let cols = size.width > 700 ? 3 : 2
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: cols), spacing: 14) {
          ForEach(filteredHosts) { mac in
            gridCard(mac)
          }
        }
      }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 14) {
      Image(systemName: "macmini.gen2")
        .font(.system(size: 46))
        .foregroundStyle(.secondary)
      Text(model.savedMacs.hosts.isEmpty ? "尚未添加 Mac" : "没有匹配的设备")
        .font(.headline)
      Text(model.savedMacs.hosts.isEmpty
        ? "点击右上角「+」通过局域网发现或手动输入地址添加 Mac；也可在设置中登录 Tailscale / Cloudflare 自动同步设备。"
        : "试试更换关键词或地址搜索")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
      if model.savedMacs.hosts.isEmpty {
        Button("添加 Mac") { showingAddMac = true }
          .buttonStyle(.borderedProminent)
          .controlSize(.regular)
          .padding(.top, 4)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 64)
  }

  private func largeCard(_ mac: SavedMac) -> some View {
    let status = model.reachability[mac.key] ?? .unknown
    let isConnecting = model.isConnectingHostKey == mac.key

    return HStack(spacing: 14) {
      previewThumbnail(mac, width: 138, height: 88)

      VStack(alignment: .leading, spacing: 5) {
        Text(mac.displayName)
          .font(.headline)
          .lineLimit(1)

        HStack(spacing: 6) {
          Circle()
            .fill(statusColor(status))
            .frame(width: 8, height: 8)
          Text(isConnecting ? "正在连接…" : status.label)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }

        Text(displayAddress(for: mac, status: status))
          .font(.caption.monospaced())
          .foregroundStyle(.tertiary)
          .lineLimit(1)
      }

      Spacer(minLength: 4)

      hostActionMenu(mac, isConnecting: isConnecting)
    }
    .padding(14)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    .shadow(color: .black.opacity(0.03), radius: 8, y: 2)
    .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    .onTapGesture {
      model.connect(to: mac, viewport: currentViewport, mode: .desktop)
    }
  }

  private func smallRow(_ mac: SavedMac) -> some View {
    let status = model.reachability[mac.key] ?? .unknown
    let isConnecting = model.isConnectingHostKey == mac.key

    return HStack(spacing: 12) {
      Image(systemName: mac.kind == .pc ? "pc" : "macstudio")
        .font(.title2)
        .foregroundStyle(.blue)
        .frame(width: 42, height: 42)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

      VStack(alignment: .leading, spacing: 3) {
        Text(mac.displayName)
          .font(.body.weight(.semibold))
          .lineLimit(1)
        HStack(spacing: 6) {
          Circle().fill(statusColor(status)).frame(width: 7, height: 7)
          Text(isConnecting ? "正在连接…" : status.label)
            .font(.caption)
            .foregroundStyle(.secondary)
          Text("·")
            .foregroundStyle(.quaternary)
          Text(displayAddress(for: mac, status: status))
            .font(.caption.monospaced())
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
      }

      Spacer()
      hostActionMenu(mac, isConnecting: isConnecting)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .onTapGesture {
      model.connect(to: mac, viewport: currentViewport, mode: .desktop)
    }
  }

  private func gridCard(_ mac: SavedMac) -> some View {
    let status = model.reachability[mac.key] ?? .unknown
    let isConnecting = model.isConnectingHostKey == mac.key

    return VStack(alignment: .leading, spacing: 10) {
      previewThumbnail(mac, width: nil, height: 106)

      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 3) {
          Text(mac.displayName)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
          HStack(spacing: 5) {
            Circle().fill(statusColor(status)).frame(width: 7, height: 7)
            Text(isConnecting ? "正在连接…" : status.label)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Text(displayAddress(for: mac, status: status))
            .font(.caption2.monospaced())
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
        Spacer(minLength: 2)
        hostActionMenu(mac, isConnecting: isConnecting)
      }
    }
    .padding(12)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    .onTapGesture {
      model.connect(to: mac, viewport: currentViewport, mode: .desktop)
    }
  }

  private func previewThumbnail(_ mac: SavedMac, width: CGFloat?, height: CGFloat) -> some View {
    Group {
      if let jpeg = mac.previewJPEG, let image = UIImage(data: jpeg) {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
      } else {
        ZStack {
          Color.black
          VStack(spacing: 4) {
            Image(systemName: "iphone.and.arrow.forward")
              .font(.system(size: 16))
              .foregroundStyle(.white.opacity(0.65))
            Text("点击连接桌面")
              .font(.system(size: 10, weight: .medium))
              .foregroundStyle(.white.opacity(0.55))
          }
        }
      }
    }
    .frame(maxWidth: width ?? .infinity)
    .frame(width: width, height: height)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  private func hostActionMenu(_ mac: SavedMac, isConnecting: Bool) -> some View {
    Menu {
      Button {
        model.connect(to: mac, viewport: currentViewport, mode: .desktop)
      } label: {
        Label("连接远程桌面", systemImage: "display")
      }

      Divider()

      Button {
        Task { await model.refreshReachability() }
      } label: {
        Label("刷新在线状态", systemImage: "arrow.clockwise")
      }

      Button {
        renameDraft = mac.customName ?? mac.computerName
        renamingMac = mac
      } label: {
        Label("重命名", systemImage: "pencil")
      }

      Button(role: .destructive) {
        model.savedMacs.remove(hostKey: mac.key)
      } label: {
        Label("删除设备", systemImage: "trash")
      }
    } label: {
      Group {
        if isConnecting {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "ellipsis")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.blue)
        }
      }
      .frame(width: 34, height: 34)
      .contentShape(Rectangle())
    }
  }

  // MARK: - Bottom Bar (Layout Menu + Search)

  private var bottomFloatingBar: some View {
    HStack(spacing: 12) {
      Menu {
        ForEach(DeviceListLayout.allCases, id: \.self) { layout in
          Button {
            model.settings.deviceListLayout = layout
          } label: {
            if model.settings.deviceListLayout == layout {
              Label(layout.title, systemImage: "checkmark")
            } else {
              Label(layout.title, systemImage: layout.symbol)
            }
          }
        }
      } label: {
        Image(systemName: model.settings.deviceListLayout.symbol)
          .font(.system(size: 18, weight: .medium))
          .foregroundStyle(.primary)
          .frame(width: 48, height: 48)
          .background(.ultraThinMaterial, in: Circle())
          .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
      }

      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField("搜索名称或地址", text: $searchText)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.tertiary)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 14)
      .frame(height: 48)
      .background(.ultraThinMaterial, in: Capsule())
      .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }
    .padding(.horizontal, 18)
    .padding(.bottom, 14)
  }

  private func statusColor(_ status: HostReachability) -> Color {
    switch status {
    case .onlineLAN: .green
    case .onlineTailscale: .mint
    case .remoteCloudflare: .orange
    case .remoteICloud: .blue
    case .checking, .unknown: .gray.opacity(0.5)
    case .offline: .secondary.opacity(0.4)
    }
  }

  private func displayAddress(for mac: SavedMac, status: HostReachability) -> String {
    switch status {
    case .onlineLAN(let address): address
    case .onlineTailscale(let ip): ip
    default: mac.primaryAddressText
    }
  }
}
