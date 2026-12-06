import PinnaceCore
import SwiftUI
import UIKit

/// Matches IMG_5561 (iPhone vertical) and IMG_0416 (iPad landscape 3-column),
/// with custom pinned quick-dock apps and "running only" Dock filter.
struct LauncherDrawerView: View {
  @Bindable var model: AppModel
  @Bindable var session: HostSession
  @Binding var detent: PresentationDetent
  var isAssistMode: Bool = false
  var isSideDrawer: Bool = false
  var excludedApp: HostSession.AssistExcludedApp? = nil
  var peerControllerName: String? = nil
  var onSwitchToTakeover: (() -> Void)? = nil
  var onCancelAssist: (() -> Void)? = nil
  var onClose: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss

  @State private var searchText = ""
  @State private var dockRunningOnly = false
  @State private var selectedDockPath: String?
  @State private var showingDockMenuSheet = false
  @State private var isDropTargeted = false
  @State private var conflictAlert: ConflictTarget?

  private struct ConflictTarget {
    let peerDevice: String
    let appName: String
    let action: () -> Void
  }

  private var pinned: [PinnedApp] {
    model.pinnedApps.apps(forHostKey: session.mac.key)
  }

  private var contents: LauncherContents? {
    session.launcherContents
  }

  private var filteredWindows: [LauncherWindow] {
    let all = contents?.windows ?? []
    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return all }
    return all.filter {
      $0.title.lowercased().contains(q) || $0.appName.lowercased().contains(q)
    }
  }

  private var filteredDock: [DockApp] {
    var list = contents?.dock ?? []
    if dockRunningOnly {
      list = list.filter(\.isRunning)
    }
    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return list }
    return list.filter { $0.name.lowercased().contains(q) }
  }

  private var filteredApps: [LauncherApp] {
    let all = contents?.apps ?? []
    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return all }
    return all.filter {
      $0.name.lowercased().contains(q) || $0.fileName.lowercased().contains(q)
    }
  }

  var body: some View {
    GeometryReader { proxy in
      let isHalfPull = detent != .large && (isSideDrawer || proxy.size.height < 540)
      let isWideLandscape = proxy.size.width > 640 || (UIDevice.current.userInterfaceIdiom == .pad && proxy.size.width > 520)
      ZStack {
        Color.black.opacity(0.92).ignoresSafeArea()

        if session.launcherContents == nil {
          VStack(spacing: 12) {
            ProgressView()
              .controlSize(.large)
              .tint(.white)
            Text("正在加载启动台…")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        } else if !isAssistMode && isHalfPull {
          halfPullQuickLayout
        } else if isWideLandscape {
          iPadThreeColumnLayout(availableWidth: proxy.size.width)
        } else {
          iPhoneVerticalLayout
        }
      }
      .preferredColorScheme(.dark)
    }
    .onAppear {
      session.fetchLauncher()
    }
    .sheet(isPresented: $showingDockMenuSheet) {
      dockMenuSheet
    }
    .alert(
      "暂不支持两个设备远控同一软件",
      isPresented: Binding(
        get: { conflictAlert != nil },
        set: { if !$0 { conflictAlert = nil } }
      )
    ) {
      Button("取消", role: .cancel) { conflictAlert = nil }
      Button("仍要打开并接管") {
        conflictAlert?.action()
        conflictAlert = nil
      }
    } message: {
      if let conflictAlert {
        Text("「\(conflictAlert.peerDevice)」当前正在远控「\(conflictAlert.appName)」，为避免双端操作冲突并保持连贯性，建议选择其他软件。")
      }
    }
  }

  // MARK: - Half-Pull Compact Quick Switcher (Matches official bottom half-pull sheet)

  private var halfPullQuickLayout: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("窗口")
          .font(.title3.bold())
          .foregroundStyle(.white)
        Spacer()
        Button {
          withAnimation(.snappy(duration: 0.25)) {
            detent = .large
          }
        } label: {
          Label("全部与快捷程序坞", systemImage: "arrow.up.left.and.arrow.down.right")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)

        if isSideDrawer {
          Button {
            closeDrawer()
          } label: {
            Image(systemName: "xmark")
              .font(.caption.weight(.bold))
              .foregroundStyle(.white)
              .frame(width: 28, height: 28)
              .background(Color.white.opacity(0.12), in: Circle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 18)
      .padding(.top, 16)

      if filteredWindows.isEmpty {
        HStack {
          Text(isSideDrawer
            ? "当前无打开窗口，可向左拉开或点击上方展开「全部应用」"
            : "当前无打开窗口，可上滑打开「全部应用」或点击下方程序坞")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 112)
        .padding(.horizontal, 18)
      } else {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 14) {
            ForEach(filteredWindows) { win in
              halfPullWindowCard(win)
            }
          }
          .padding(.horizontal, 18)
        }
      }

      VStack(alignment: .leading, spacing: 8) {
        Text(pinned.isEmpty ? "程序坞" : "快捷 & 程序坞")
          .font(.subheadline.bold())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 18)

        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 14) {
            ForEach(pinned) { app in
              pinnedDockCompactItem(app)
            }
            if !pinned.isEmpty && !filteredDock.isEmpty {
              Rectangle()
                .fill(Color.white.opacity(0.18))
                .frame(width: 1, height: 34)
            }
            ForEach(filteredDock) { app in
              dockIconButton(app, size: 48)
            }
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 10)
        }
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 14)
      }

      Spacer(minLength: 4)
    }
  }

  private func halfPullWindowCard(_ win: LauncherWindow) -> some View {
    Button {
      requestShowWindow(win)
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          appIconImage(path: win.appPath, size: 18)
          Text(win.appName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
        }

        Group {
          if let data = session.windowThumbnails[win.id], let img = UIImage(data: data) {
            Image(uiImage: img)
              .resizable()
              .scaledToFill()
          } else {
            ZStack {
              Color.white.opacity(0.06)
              ProgressView().controlSize(.small)
            }
          }
        }
        .frame(width: 128, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

        Text(win.title.isEmpty ? win.appName : win.title)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(width: 128, alignment: .leading)
      }
    }
    .buttonStyle(.plain)
  }

  private func pinnedDockCompactItem(_ app: PinnedApp) -> some View {
    Button {
      requestOpenApp(path: app.path, name: app.name)
    } label: {
      VStack(spacing: 4) {
        ZStack(alignment: .topTrailing) {
          appIconImage(path: app.path, size: 48)
          Image(systemName: "pin.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(.blue, .white)
            .offset(x: 4, y: -4)
        }
        Circle()
          .fill(Color.blue)
          .frame(width: 4, height: 4)
      }
    }
    .buttonStyle(.plain)
    .contextMenu {
      Button("打开 \(app.name)") {
        requestOpenApp(path: app.path, name: app.name)
      }
      Button("从快捷程序坞移除", role: .destructive) {
        model.pinnedApps.remove(path: app.path, forHostKey: session.mac.key)
      }
    }
  }

  // MARK: - iPad 3-Column Layout (Matches IMG_0416 + Top Drag-to-Pin Quick Dock)

  private func iPadThreeColumnLayout(availableWidth: CGFloat) -> some View {
    let windowColWidth = min(310, max(210, availableWidth * 0.29))
    return VStack(spacing: 14) {
      if isAssistMode {
        assistModeBanner
      }

      pinnedQuickDockSection

      HStack(alignment: .top, spacing: 16) {
        // Column 1: 窗口 (支持长按拖拽到上方快捷程序坞)
        VStack(alignment: .leading, spacing: 12) {
          Text("窗口")
            .font(.title3.bold())
            .foregroundStyle(.secondary)

          ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 14) {
              ForEach(filteredWindows) { win in
                windowCard(win)
              }
            }
          }
        }
        .frame(width: windowColWidth)

        // Column 2: 程序坞
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text("程序坞")
              .font(.title3.bold())
              .foregroundStyle(.secondary)
            Spacer()
            Button {
              dockRunningOnly.toggle()
            } label: {
              Text(dockRunningOnly ? "仅运行" : "全部")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
          }

          ScrollView {
            LazyVGrid(columns: [GridItem(.fixed(48)), GridItem(.fixed(48))], spacing: 12) {
              ForEach(filteredDock) { app in
                dockIconButton(app, size: 46)
              }
            }
            .padding(10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
          }
        }
        .frame(width: 124)

        // Column 3: 全部应用
        VStack(alignment: .leading, spacing: 12) {
          Text("全部应用")
            .font(.title3.bold())
            .foregroundStyle(.secondary)

          ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 14)], spacing: 18) {
              ForEach(filteredApps) { app in
                appGridItem(app, iconSize: 54)
              }
            }
          }
        }
        .frame(maxWidth: .infinity)

        // Right floating buttons (X, Shrink, More)
        VStack(spacing: 14) {
          Spacer()
          Button {
            if isAssistMode, let onCancelAssist {
              onCancelAssist()
            } else {
              closeDrawer()
            }
          } label: {
            Image(systemName: "xmark")
              .font(.title3.weight(.semibold))
              .frame(width: 48, height: 48)
              .background(.ultraThinMaterial, in: Circle())
          }
          .buttonStyle(.plain)

          if isSideDrawer {
            Button {
              withAnimation(.snappy(duration: 0.25)) {
                detent = .fraction(0.45)
              }
            } label: {
              Image(systemName: "arrow.right.to.line")
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
          }

          Menu {
            Toggle("程序坞仅显示运行中的应用", isOn: $dockRunningOnly)
            Button("刷新窗口与图标") { session.fetchLauncher() }
          } label: {
            Image(systemName: "ellipsis")
              .font(.title3.weight(.semibold))
              .frame(width: 48, height: 48)
              .background(.ultraThinMaterial, in: Circle())
          }
          Spacer()
        }
      }
    }
    .padding(20)
  }

  // MARK: - iPhone Vertical Layout (Matches IMG_5561)

  private var iPhoneVerticalLayout: some View {
    VStack(spacing: 0) {
      Capsule()
        .fill(Color.white.opacity(0.28))
        .frame(width: 38, height: 5)
        .padding(.top, 10)
        .padding(.bottom, 8)

      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if let notice = contents?.notice {
            Text(HostSession.describeFailure(notice))
              .font(.caption)
              .foregroundStyle(.orange)
              .padding(10)
              .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
          }

          // 自定义快捷程序坞（置顶常用软件）
          if isAssistMode {
            assistModeBanner
          }

          pinnedQuickDockSection

          // 窗口（按 App 分组）
          windowsSection

          // 程序坞
          dockSection

          // 全部应用
          allAppsSection
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 88)
      }

      // 底部搜索与更多按钮（IMG_5561）
      HStack(spacing: 10) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.secondary)
          TextField("搜索应用和窗口", text: $searchText)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          if !searchText.isEmpty {
            Button { searchText = "" } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(.ultraThinMaterial, in: Capsule())

        Menu {
          Toggle("程序坞仅显示运行中的应用", isOn: $dockRunningOnly)
          Button("刷新应用列表") { session.fetchLauncher() }
          Button(isAssistMode ? "退出协助选择" : "关闭抽屉") {
            if isAssistMode, let onCancelAssist {
              onCancelAssist()
            } else {
              closeDrawer()
            }
          }
        } label: {
          Image(systemName: "ellipsis")
            .font(.title3.weight(.semibold))
            .frame(width: 46, height: 46)
            .background(.ultraThinMaterial, in: Circle())
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 12)
    }
  }

  @ViewBuilder
  private var pinnedQuickDockSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("快捷程序坞", systemImage: "pin.fill")
          .font(.headline)
          .foregroundStyle(.white)
        Spacer()
        Text(isDropTargeted ? "松手即可固定" : "长按窗口或应用拖到此处固定")
          .font(.caption)
          .foregroundStyle(isDropTargeted ? .blue : .secondary)
      }

      Group {
        if pinned.isEmpty {
          HStack(spacing: 8) {
            Image(systemName: "arrow.up.doc")
              .foregroundStyle(isDropTargeted ? .blue : .secondary)
            Text("暂无置顶：长按下方「窗口 / 程序坞 / 全部应用」卡片并拖移至此，或长按菜单固定。")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            isDropTargeted ? Color.blue.opacity(0.24) : Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
          )
        } else {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
              ForEach(pinned) { app in
                pinnedIconButton(app, size: 50)
              }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
          }
          .background(
            isDropTargeted ? Color.blue.opacity(0.32) : Color.blue.opacity(0.16),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
          )
        }
      }
      .overlay(
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .stroke(
            isDropTargeted ? Color.blue : Color.clear,
            style: StrokeStyle(lineWidth: 2, dash: [6, 4])
          )
      )
      .dropDestination(for: String.self) { items, _ in
        var handled = false
        for raw in items {
          let parts = raw.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
          if parts.count == 3, parts[0] == "pin", !parts[1].isEmpty {
            model.pinnedApps.add(path: parts[1], name: parts[2], forHostKey: session.mac.key)
            handled = true
          }
        }
        return handled
      } isTargeted: { targeted in
        withAnimation(.snappy(duration: 0.16)) {
          isDropTargeted = targeted
        }
      }
    }
  }

  @ViewBuilder
  private var windowsSection: some View {
    let groups = groupedWindows
    if !groups.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Text("窗口")
          .font(.headline)
          .foregroundStyle(.secondary)

        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
          ForEach(groups, id: \.appName) { group in
            VStack(alignment: .leading, spacing: 8) {
              HStack(spacing: 6) {
                appIconImage(path: group.appPath, size: 18)
                Text(group.appName)
                  .font(.caption.weight(.semibold))
                  .lineLimit(1)
                if group.windows.count > 1 {
                  Text("\(group.windows.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
              }

              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                  ForEach(group.windows) { win in
                    windowCard(win)
                      .frame(width: group.windows.count > 1 ? 132 : nil)
                  }
                }
              }
            }
            .padding(10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          }
        }
      }
    }
  }

  private var groupedWindows: [(appName: String, appPath: String?, windows: [LauncherWindow])] {
    var order: [String] = []
    var dict: [String: [LauncherWindow]] = [:]
    for win in filteredWindows {
      if dict[win.appName] == nil { order.append(win.appName) }
      dict[win.appName, default: []].append(win)
    }
    return order.map { name in
      let wins = dict[name] ?? []
      return (appName: name, appPath: wins.first?.appPath, windows: wins)
    }
  }

  private var dockSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("程序坞")
          .font(.headline)
          .foregroundStyle(.secondary)
        Spacer()
        Button {
          withAnimation(.snappy(duration: 0.2)) { dockRunningOnly.toggle() }
        } label: {
          Text(dockRunningOnly ? "仅显示运行中" : "显示全部")
            .font(.caption.weight(.medium))
            .foregroundStyle(.blue)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
      }

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 14) {
          ForEach(filteredDock) { app in
            dockIconButton(app, size: 50)
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
      }
      .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
  }

  private var allAppsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("全部应用")
        .font(.headline)
        .foregroundStyle(.secondary)

      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 16) {
        ForEach(filteredApps) { app in
          appGridItem(app, iconSize: 56)
        }
      }
    }
  }

  // MARK: - Components

  @ViewBuilder
  private var assistModeBanner: some View {
    HStack(spacing: 12) {
      Image(systemName: "person.2.badge.key.fill")
        .font(.title3.weight(.semibold))
        .foregroundStyle(.blue)

      VStack(alignment: .leading, spacing: 2) {
        Text("协助模式 · 请选择要协助打开的软件")
          .font(.subheadline.weight(.bold))
          .foregroundStyle(.white)
        let peerName = peerControllerName ?? "另一台设备"
        if let excludedApp {
          Text("「\(peerName)」正在远控「\(excludedApp.appName)」，该软件已锁定不可选")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          Text("「\(peerName)」正在远控中，请选择另一个应用进行协助")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      Spacer(minLength: 8)

      if let onSwitchToTakeover {
        Button("改为接管") {
          onSwitchToTakeover()
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.blue, in: Capsule())
        .foregroundStyle(.white)
      }

      if let onCancelAssist {
        Button("退出") {
          onCancelAssist()
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.14), in: Capsule())
        .foregroundStyle(.white)
      }
    }
    .padding(12)
    .background(Color.blue.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .stroke(Color.blue.opacity(0.45), lineWidth: 1)
    )
  }

  private func isLockedInAssist(appName: String, appPath: String?, fileName: String? = nil) -> Bool {
    guard isAssistMode, let excludedApp else { return false }
    return excludedApp.matches(appName: appName, appPath: appPath, fileName: fileName)
  }

  private func closeDrawer() {
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }

  private func performLaunch(appName: String, appPath: String?, command: @escaping @MainActor () -> Void) {
    if isAssistMode {
      session.cancelAssistSelection()
    }
    model.claimSync.updateOwnClaim(hostKey: session.mac.key, appName: appName, appPath: appPath)
    closeDrawer()
    Task {
      await session.takeControlAndWait()
      command()
    }
  }

  private func requestOpenApp(path: String, name: String, fileName: String? = nil) {
    guard !isLockedInAssist(appName: name, appPath: path, fileName: fileName) else { return }
    let otherController: String? = if case .other(let controllerName) = session.controller { controllerName } else { nil }
    let remoteFrontApp = session.menuBar?.appName ?? session.launcherContents?.windows.first?.appName
    if !isAssistMode, let peer = model.claimSync.conflictingPeer(
      forHostKey: session.mac.key,
      appName: name,
      appPath: path,
      activeControllerName: otherController,
      remoteFrontAppName: remoteFrontApp
    ) {
      conflictAlert = ConflictTarget(peerDevice: peer, appName: name) {
        performLaunch(appName: name, appPath: path) {
          session.openApp(path: path)
        }
      }
      return
    }
    performLaunch(appName: name, appPath: path) {
      session.openApp(path: path)
    }
  }

  private func requestShowWindow(_ win: LauncherWindow) {
    guard !isLockedInAssist(appName: win.appName, appPath: win.appPath) else { return }
    let otherController: String? = if case .other(let controllerName) = session.controller { controllerName } else { nil }
    let remoteFrontApp = session.menuBar?.appName ?? session.launcherContents?.windows.first?.appName
    if !isAssistMode, let peer = model.claimSync.conflictingPeer(
      forHostKey: session.mac.key,
      appName: win.appName,
      appPath: win.appPath,
      activeControllerName: otherController,
      remoteFrontAppName: remoteFrontApp
    ) {
      conflictAlert = ConflictTarget(peerDevice: peer, appName: win.appName) {
        performLaunch(appName: win.appName, appPath: win.appPath) {
          session.showWindow(id: win.id, pid: win.pid)
        }
      }
      return
    }
    performLaunch(appName: win.appName, appPath: win.appPath) {
      session.showWindow(id: win.id, pid: win.pid)
    }
  }

  private func windowCard(_ win: LauncherWindow) -> some View {
    let locked = isLockedInAssist(appName: win.appName, appPath: win.appPath)
    let card = Button {
      requestShowWindow(win)
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        ZStack(alignment: .topTrailing) {
          Group {
            if let data = session.windowThumbnails[win.id], let img = UIImage(data: data) {
              Image(uiImage: img)
                .resizable()
                .scaledToFill()
            } else {
              ZStack {
                Color.white.opacity(0.06)
                ProgressView().controlSize(.small)
              }
            }
          }
          .frame(height: 82)
          .frame(maxWidth: .infinity)
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

          if locked {
            Label("对方远控中", systemImage: "lock.fill")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 6)
              .padding(.vertical, 3)
              .background(Color.black.opacity(0.75), in: Capsule())
              .padding(5)
          }
        }

        Text(win.title.isEmpty ? win.appName : win.title)
          .font(.caption)
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
    }
    .buttonStyle(.plain)
    .disabled(locked)
    .opacity(locked ? 0.36 : 1.0)
    .contextMenu {
      if !locked {
        Button("切换到此窗口") {
          requestShowWindow(win)
        }
        if let path = win.appPath, !path.isEmpty {
          let isPinned = model.pinnedApps.isPinned(path: path, forHostKey: session.mac.key)
          Button {
            model.pinnedApps.toggle(path: path, name: win.appName, forHostKey: session.mac.key)
          } label: {
            Label(isPinned ? "从快捷程序坞移除" : "加入快捷程序坞", systemImage: isPinned ? "pin.slash" : "pin")
          }
        }
        Button("关闭窗口", role: .destructive) {
          session.closeWindow(id: win.id, pid: win.pid)
        }
      }
    }

    return Group {
      if !locked, let path = win.appPath, !path.isEmpty {
        card.draggable("pin|\(path)|\(win.appName)")
      } else {
        card
      }
    }
  }

  private func pinnedIconButton(_ app: PinnedApp, size: CGFloat) -> some View {
    let locked = isLockedInAssist(appName: app.name, appPath: app.path)
    return Button {
      requestOpenApp(path: app.path, name: app.name)
    } label: {
      VStack(spacing: 5) {
        ZStack(alignment: .topTrailing) {
          appIconImage(path: app.path, size: size)
          if locked {
            Image(systemName: "lock.circle.fill")
              .font(.system(size: 15))
              .foregroundStyle(.white, .orange)
              .offset(x: 4, y: -4)
          }
        }
        Text(app.name)
          .font(.caption2)
          .foregroundStyle(.primary)
          .lineLimit(1)
          .frame(width: size + 8)
      }
    }
    .buttonStyle(.plain)
    .disabled(locked)
    .opacity(locked ? 0.36 : 1.0)
    .contextMenu {
      if !locked {
        Button("打开 \(app.name)") {
          requestOpenApp(path: app.path, name: app.name)
        }
        Button("从快捷程序坞移除", role: .destructive) {
          model.pinnedApps.remove(path: app.path, forHostKey: session.mac.key)
        }
      }
    }
  }

  private func dockIconButton(_ app: DockApp, size: CGFloat) -> some View {
    let isPinned = model.pinnedApps.isPinned(path: app.path, forHostKey: session.mac.key)
    let locked = isLockedInAssist(appName: app.name, appPath: app.path)
    return Button {
      requestOpenApp(path: app.path, name: app.name)
    } label: {
      VStack(spacing: 4) {
        ZStack(alignment: .topTrailing) {
          appIconImage(path: app.path, size: size)
          if locked {
            Image(systemName: "lock.circle.fill")
              .font(.system(size: 15))
              .foregroundStyle(.white, .orange)
              .offset(x: 4, y: -4)
          } else if let badge = app.badge, !badge.isEmpty {
            Text(badge)
              .font(.system(size: 10, weight: .bold))
              .foregroundStyle(.white)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(Color.red, in: Capsule())
              .offset(x: 4, y: -4)
          }
        }
        Circle()
          .fill(app.isRunning ? Color.white.opacity(0.9) : Color.clear)
          .frame(width: 4, height: 4)
      }
    }
    .buttonStyle(.plain)
    .disabled(locked)
    .opacity(locked ? 0.36 : 1.0)
    .draggable("pin|\(app.path)|\(app.name)")
    .contextMenu {
      if !locked {
        Button("打开 \(app.name)") {
          requestOpenApp(path: app.path, name: app.name)
        }
        Button("查看程序坞菜单") {
          selectedDockPath = app.path
          session.fetchDockMenu(path: app.path)
          showingDockMenuSheet = true
        }
        Button {
          model.pinnedApps.toggle(path: app.path, name: app.name, forHostKey: session.mac.key)
        } label: {
          Label(isPinned ? "取消固定到快捷程序坞" : "固定到快捷程序坞", systemImage: isPinned ? "pin.slash" : "pin")
        }
      }
    }
  }

  private func appGridItem(_ app: LauncherApp, iconSize: CGFloat) -> some View {
    let isPinned = model.pinnedApps.isPinned(path: app.path, forHostKey: session.mac.key)
    let locked = isLockedInAssist(appName: app.name, appPath: app.path, fileName: app.fileName)
    return Button {
      requestOpenApp(path: app.path, name: app.name, fileName: app.fileName)
    } label: {
      VStack(spacing: 6) {
        ZStack(alignment: .topTrailing) {
          appIconImage(path: app.path, size: iconSize)
          if locked {
            Image(systemName: "lock.circle.fill")
              .font(.system(size: 16))
              .foregroundStyle(.white, .orange)
              .offset(x: 4, y: -4)
          }
        }
        Text(app.name)
          .font(.caption2)
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
    }
    .buttonStyle(.plain)
    .disabled(locked)
    .opacity(locked ? 0.36 : 1.0)
    .draggable("pin|\(app.path)|\(app.name)")
    .contextMenu {
      if !locked {
        Button("打开 \(app.name)") {
          requestOpenApp(path: app.path, name: app.name, fileName: app.fileName)
        }
        Button {
          model.pinnedApps.toggle(path: app.path, name: app.name, forHostKey: session.mac.key)
        } label: {
          Label(isPinned ? "取消固定到快捷程序坞" : "固定到快捷程序坞", systemImage: isPinned ? "pin.slash" : "pin")
        }
      }
    }
  }

  @ViewBuilder
  private func appIconImage(path: String?, size: CGFloat) -> some View {
    if let path, let data = session.appIcons[path], let ui = UIImage(data: data) {
      Image(uiImage: ui)
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    } else {
      RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        .fill(Color.white.opacity(0.12))
        .frame(width: size, height: size)
        .overlay {
          Image(systemName: "app.fill")
            .font(.system(size: size * 0.45))
            .foregroundStyle(.secondary)
        }
    }
  }

  private var dockMenuSheet: some View {
    NavigationStack {
      List {
        if let menu = session.dockMenu, menu.path == selectedDockPath {
          ForEach(Array(menu.items.enumerated()), id: \.offset) { idx, item in
            if !item.title.isEmpty {
              Button {
                session.pressDockMenuItem(path: menu.path, itemPath: [idx])
                showingDockMenuSheet = false
                closeDrawer()
              } label: {
                Text(item.title)
              }
              .disabled(!item.isEnabled)
            }
          }
        } else {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
        }
      }
      .navigationTitle("程序坞菜单")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("关闭") { showingDockMenuSheet = false }
        }
      }
    }
    .presentationDetents([.medium])
  }
}
