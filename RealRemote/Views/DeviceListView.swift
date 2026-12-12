import PinnaceCore
import SwiftUI

struct DeviceListView: View {
  @Bindable var model: AppModel

  @State private var searchText = ""
  @State private var showingSettings = false
  @State private var showingAddMac = false
  @State private var renamingMac: SavedMac?
  @State private var renameDraft = ""
  @State private var managingShortcutsMac: SavedMac?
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
    .sheet(item: $managingShortcutsMac) { mac in
      QuickAppsManageSheet(model: model, mac: mac)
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
    let isLandscape = size.width > size.height || size.width > 700
    if filteredHosts.isEmpty {
      emptyState
    } else {
      switch model.settings.deviceListLayout {
      case .largeList:
        LazyVStack(spacing: 14) {
          ForEach(filteredHosts) { mac in
            largeCard(mac, isLandscape: isLandscape)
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

  private func largeCard(_ mac: SavedMac, isLandscape: Bool) -> some View {
    let status = model.reachability[mac.key] ?? .unknown
    let isConnecting = model.isConnectingHostKey == mac.key
    let quick = model.pinnedApps.quickBarApps(forHostKey: mac.key)
    let hasKnownApps = !model.pinnedApps.knownApps(forHostKey: mac.key).isEmpty

    return VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 14) {
        previewThumbnail(mac, width: 138, height: 88)

        VStack(alignment: .leading, spacing: 5) {
          Text(mac.displayName)
            .font(.headline)
            .lineLimit(1)

          HStack(spacing: 6) {
            Circle()
              .fill(statusColor(status))
              .frame(width: 8, height: 8)
            Text(connectionStatusText(isConnecting: isConnecting, status: status))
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
      .contentShape(Rectangle())
      .onTapGesture {
        model.connect(to: mac, viewport: currentViewport, mode: .desktop)
      }

      Divider()
        .opacity(0.45)

      if isLandscape {
        HStack(alignment: .center, spacing: 14) {
          quickShortcutsArea(
            for: mac,
            apps: quick.apps,
            isFallbackDock: quick.isUsingFallbackDock,
            hasKnownApps: hasKnownApps
          )
          .frame(maxWidth: .infinity, alignment: .leading)

          Divider()
            .frame(height: 56)
            .opacity(0.45)

          preEntryModeButtons(isLandscape: true)
        }
      } else {
        VStack(alignment: .leading, spacing: 12) {
          quickShortcutsArea(
            for: mac,
            apps: quick.apps,
            isFallbackDock: quick.isUsingFallbackDock,
            hasKnownApps: hasKnownApps
          )

          preEntryModeButtons(isLandscape: false)
        }
      }
    }
    .padding(14)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    .shadow(color: .black.opacity(0.03), radius: 8, y: 2)
  }

  @ViewBuilder
  private func quickShortcutsArea(
    for mac: SavedMac,
    apps: [PinnedApp],
    isFallbackDock: Bool,
    hasKnownApps: Bool
  ) -> some View {
    if !apps.isEmpty || hasKnownApps {
      quickShortcutsBar(
        for: mac,
        apps: apps,
        isFallbackDock: isFallbackDock,
        hasKnownApps: hasKnownApps
      )
    } else {
      Button {
        model.connect(to: mac, viewport: currentViewport, mode: .desktop)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "pin")
            .font(.caption2)
          Text("连接一次即可同步「快捷程序坞」到此处直达应用")
            .font(.caption)
            .lineLimit(1)
        }
        .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
    }
  }

  private func preEntryModeButtons(isLandscape: Bool) -> some View {
    let selectedMode = model.settings.remoteDisplayMode
    return HStack(spacing: 8) {
      modeTogglePill(
        mode: .secondaryScreen,
        title: "副屏模式",
        subtitle: isLandscape ? "不黑屏" : "不黑屏独立用",
        icon: "rectangle.on.rectangle",
        isSelected: selectedMode == .secondaryScreen,
        fillWidth: !isLandscape
      )

      modeTogglePill(
        mode: .privacyBlackout,
        title: "黑屏隐私",
        subtitle: isLandscape ? "遮黑Mac" : "遮黑电脑屏幕",
        icon: "moon.fill",
        isSelected: selectedMode == .privacyBlackout,
        fillWidth: !isLandscape
      )
    }
    .fixedSize(horizontal: isLandscape, vertical: false)
  }

  private func modeTogglePill(
    mode: RemoteDisplayMode,
    title: String,
    subtitle: String,
    icon: String,
    isSelected: Bool,
    fillWidth: Bool
  ) -> some View {
    Button {
      withAnimation(.snappy(duration: 0.2)) {
        model.setRemoteDisplayMode(mode)
      }
    } label: {
      HStack(spacing: 7) {
        Image(systemName: icon)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(isSelected ? .white : .secondary)

        VStack(alignment: .leading, spacing: 1) {
          Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(isSelected ? .white : .primary)
            .lineLimit(1)
          Text(subtitle)
            .font(.system(size: 10))
            .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
            .lineLimit(1)
        }

        if fillWidth {
          Spacer(minLength: 0)
        }

        if isSelected {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 8)
      .frame(maxWidth: fillWidth ? .infinity : nil, alignment: .leading)
      .background(
        isSelected ? Color.blue : Color.primary.opacity(0.07),
        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(isSelected ? Color.blue.opacity(0.6) : Color.primary.opacity(0.06), lineWidth: 1)
      )
    }
    .buttonStyle(.plain)
  }

  private func smallRow(_ mac: SavedMac) -> some View {
    let status = model.reachability[mac.key] ?? .unknown
    let isConnecting = model.isConnectingHostKey == mac.key
    let quick = model.pinnedApps.quickBarApps(forHostKey: mac.key, fallbackLimit: 6)

    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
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
            Text(connectionStatusText(isConnecting: isConnecting, status: status))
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
      .contentShape(Rectangle())
      .onTapGesture {
        model.connect(to: mac, viewport: currentViewport, mode: .desktop)
      }

      if !quick.apps.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(quick.apps) { app in
              Button {
                model.connect(to: mac, viewport: currentViewport, mode: .desktop, launchApp: app)
              } label: {
                HStack(spacing: 5) {
                  appShortcutIcon(path: app.path, hostKey: mac.key, size: 16)
                  Text(app.name)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private func gridCard(_ mac: SavedMac) -> some View {
    let status = model.reachability[mac.key] ?? .unknown
    let isConnecting = model.isConnectingHostKey == mac.key
    let quick = model.pinnedApps.quickBarApps(forHostKey: mac.key, fallbackLimit: 5)

    return VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 10) {
        previewThumbnail(mac, width: nil, height: 106)

        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 3) {
            Text(mac.displayName)
              .font(.subheadline.weight(.semibold))
              .lineLimit(1)
            HStack(spacing: 5) {
              Circle().fill(statusColor(status)).frame(width: 7, height: 7)
              Text(connectionStatusText(isConnecting: isConnecting, status: status))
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
      .contentShape(Rectangle())
      .onTapGesture {
        model.connect(to: mac, viewport: currentViewport, mode: .desktop)
      }

      if !quick.apps.isEmpty {
        Divider()
          .opacity(0.4)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(quick.apps) { app in
              Button {
                model.connect(to: mac, viewport: currentViewport, mode: .desktop, launchApp: app)
              } label: {
                appShortcutIcon(path: app.path, hostKey: mac.key, size: 28)
              }
              .buttonStyle(.plain)
              .help("直达打开 \(app.name)")
            }
          }
        }
      }
    }
    .padding(12)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }

  private func quickShortcutsBar(
    for mac: SavedMac,
    apps: [PinnedApp],
    isFallbackDock: Bool,
    hasKnownApps: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: isFallbackDock ? "dock.rectangle" : "pin.fill")
          .font(.caption2)
          .foregroundStyle(.secondary)
        Text(isFallbackDock ? "程序坞直达" : "快捷程序")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
        Spacer()
        if hasKnownApps {
          Button {
            managingShortcutsMac = mac
          } label: {
            Text("管理")
              .font(.caption.weight(.medium))
              .foregroundStyle(.blue)
          }
          .buttonStyle(.plain)
        }
      }

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 12) {
          ForEach(apps) { app in
            let isPinned = model.pinnedApps.isPinned(path: app.path, forHostKey: mac.key)
            Button {
              model.connect(to: mac, viewport: currentViewport, mode: .desktop, launchApp: app)
            } label: {
              VStack(spacing: 5) {
                appShortcutIcon(path: app.path, hostKey: mac.key, size: 40)
                Text(app.name)
                  .font(.caption2)
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                  .frame(width: 52)
              }
            }
            .buttonStyle(.plain)
            .disabled(model.isConnectingHostKey != nil)
            .contextMenu {
              Button {
                model.connect(to: mac, viewport: currentViewport, mode: .desktop, launchApp: app)
              } label: {
                Label("直达打开 \(app.name)", systemImage: "arrow.up.forward.app")
              }

              if isPinned {
                Button(role: .destructive) {
                  model.pinnedApps.remove(path: app.path, forHostKey: mac.key)
                } label: {
                  Label("从快捷入口移除", systemImage: "pin.slash")
                }
              } else {
                Button {
                  model.pinnedApps.add(path: app.path, name: app.name, forHostKey: mac.key)
                } label: {
                  Label("固定到快捷程序栏", systemImage: "pin")
                }
              }
            }
          }

          if hasKnownApps {
            Button {
              managingShortcutsMac = mac
            } label: {
              VStack(spacing: 5) {
                Image(systemName: "plus")
                  .font(.system(size: 16, weight: .semibold))
                  .foregroundStyle(.secondary)
                  .frame(width: 40, height: 40)
                  .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("添加")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .frame(width: 52)
              }
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.vertical, 2)
      }
    }
  }

  @ViewBuilder
  private func appShortcutIcon(path: String, hostKey: String, size: CGFloat) -> some View {
    if let data = model.pinnedApps.iconData(path: path, forHostKey: hostKey),
       let uiImage = UIImage(data: data)
    {
      Image(uiImage: uiImage)
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    } else {
      RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        .fill(Color.primary.opacity(0.09))
        .frame(width: size, height: size)
        .overlay {
          Image(systemName: "app.fill")
            .font(.system(size: size * 0.45))
            .foregroundStyle(.secondary)
        }
    }
  }

  private func connectionStatusText(isConnecting: Bool, status: HostReachability) -> String {
    guard isConnecting else { return status.label }
    if let appName = model.connectingLaunchAppName {
      return "正在打开「\(appName)」…"
    }
    return "正在连接…"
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

      Button {
        managingShortcutsMac = mac
      } label: {
        Label("管理快捷软件", systemImage: "pin")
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

private struct QuickAppsManageSheet: View {
  @Bindable var model: AppModel
  let mac: SavedMac
  @Environment(\.dismiss) private var dismiss

  @State private var searchText = ""

  private var pinnedApps: [PinnedApp] {
    model.pinnedApps.apps(forHostKey: mac.key)
  }

  private var knownApps: [PinnedApp] {
    let all = model.pinnedApps.knownApps(forHostKey: mac.key)
    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return all }
    return all.filter {
      $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q)
    }
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          if pinnedApps.isEmpty {
            Text("尚未固定软件；可从下方列表点选添加到快捷程序栏，列表与远控内「快捷程序坞」保持同步。")
              .font(.footnote)
              .foregroundStyle(.secondary)
          } else {
            ForEach(pinnedApps) { app in
              HStack(spacing: 12) {
                iconView(for: app.path)
                Text(app.name)
                  .font(.body)
                Spacer()
                Button(role: .destructive) {
                  model.pinnedApps.remove(path: app.path, forHostKey: mac.key)
                } label: {
                  Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
              }
            }
            .onMove { source, destination in
              model.pinnedApps.move(from: source, to: destination, forHostKey: mac.key)
            }
          }
        } header: {
          Text("已锚定快捷软件（与远控快捷程序坞同步）")
        }

        Section {
          if knownApps.isEmpty {
            Text("暂未同步到 Mac 应用列表，请先连接一次「\(mac.displayName)」打开启动台后自动缓存。")
              .font(.footnote)
              .foregroundStyle(.secondary)
          } else {
            ForEach(knownApps) { app in
              let isPinned = model.pinnedApps.isPinned(path: app.path, forHostKey: mac.key)
              Button {
                model.pinnedApps.toggle(path: app.path, name: app.name, forHostKey: mac.key)
              } label: {
                HStack(spacing: 12) {
                  iconView(for: app.path)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                      .font(.body)
                      .foregroundStyle(.primary)
                    Text(app.path)
                      .font(.caption2)
                      .foregroundStyle(.tertiary)
                      .lineLimit(1)
                  }
                  Spacer()
                  Image(systemName: isPinned ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title3)
                    .foregroundStyle(isPinned ? .blue : .secondary)
                }
              }
              .buttonStyle(.plain)
            }
          }
        } header: {
          Text("Mac 已同步软件")
        }
      }
      .searchable(text: $searchText, prompt: "搜索应用名称")
      .navigationTitle("\(mac.displayName) · 快捷软件")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !pinnedApps.isEmpty {
          ToolbarItem(placement: .topBarLeading) {
            EditButton()
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }
        }
      }
    }
  }

  @ViewBuilder
  private func iconView(for path: String) -> some View {
    if let data = model.pinnedApps.iconData(path: path, forHostKey: mac.key),
       let uiImage = UIImage(data: data)
    {
      Image(uiImage: uiImage)
        .resizable()
        .scaledToFit()
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    } else {
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .fill(Color.primary.opacity(0.08))
        .frame(width: 30, height: 30)
        .overlay {
          Image(systemName: "app.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
  }
}
