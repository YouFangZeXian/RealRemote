import PinnaceCore
import PinnaceProtocol
import SwiftUI
import UIKit

/// Top-level container for an active connection: routes between Auth/Pairing, Non-blackout Codex Companion, and Remote Desktop.
struct SessionContainerView: View {
  @Bindable var model: AppModel
  @Bindable var session: HostSession

  private var requiresInteractiveAuth: Bool {
    switch session.state {
    case .pairingRequired, .awaitingCodeEntry, .verifyingCode,
         .passwordRequired, .authenticating, .awaitingHandoffChoice:
      return true
    default:
      return false
    }
  }

  private var shouldKeepSessionViewMounted: Bool {
    if requiresInteractiveAuth { return false }
    if case .running = session.state { return true }
    if session.hasEnteredRunning { return true }
    if model.reconnectState != .idle { return true }
    return false
  }

  var body: some View {
    Group {
      if shouldKeepSessionViewMounted {
        ZStack {
          if model.activeDisplayMode == .codexCompanion {
            CodexCompanionView(
              model: model,
              session: session,
              onSwitchToDesktop: {
                model.activeDisplayMode = .desktop
                if case .admitted = session.state {
                  let size = UIScreen.main.bounds.size
                  session.startDesktopSession(
                    viewport: DisplaySize(width: Int(size.width), height: Int(size.height)),
                    role: .control
                  )
                }
              },
              onDisconnect: { model.disconnectSession() }
            )
          } else {
            RemoteDesktopSessionView(model: model, session: session)
          }

          if let banner = reconnectOverlayState {
            reconnectBannerView(banner)
              .zIndex(50)
          }
        }
      } else {
        switch session.state {
        case .admitted:
          if model.activeDisplayMode == .codexCompanion {
            CodexCompanionView(
              model: model,
              session: session,
              onSwitchToDesktop: {
                let size = UIScreen.main.bounds.size
                model.activeDisplayMode = .desktop
                session.startDesktopSession(
                  viewport: DisplaySize(width: Int(size.width), height: Int(size.height)),
                  role: .control
                )
              },
              onDisconnect: { model.disconnectSession() }
            )
          } else {
            PairingAuthOverlay(
              session: session,
              claimSync: model.claimSync,
              onReconnect: { model.triggerReconnectNow() },
              onDisconnect: { model.disconnectSession() }
            )
          }

        default:
          PairingAuthOverlay(
            session: session,
            claimSync: model.claimSync,
            onReconnect: { model.triggerReconnectNow() },
            onDisconnect: { model.disconnectSession() }
          )
        }
      }
    }
  }

  private enum ReconnectBanner {
    case busy(String)
    case waiting(String)
    case failed(String)
  }

  private var reconnectOverlayState: ReconnectBanner? {
    switch model.reconnectState {
    case .reconnecting(let attempt, let maxAttempts):
      return .busy("连接已断开，正在自动重连 (\(attempt)/\(maxAttempts))…")
    case .restoringSession:
      return .busy("正在恢复远程桌面画面…")
    case .waitingForForeground:
      return .waiting("切回前台后将自动重连…")
    case .failed(let reason):
      return .failed(reason)
    case .idle:
      switch session.state {
      case .closed:
        return .failed("与「\(session.mac.displayName)」的连接已断开")
      case .failed(let msg):
        return .failed(msg)
      default:
        return nil
      }
    }
  }

  @ViewBuilder
  private func reconnectBannerView(_ banner: ReconnectBanner) -> some View {
    switch banner {
    case .busy(let title), .waiting(let title):
      VStack {
        HStack(spacing: 10) {
          ProgressView()
            .tint(.white)
            .controlSize(.small)
          Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
          Button("重连") {
            model.triggerReconnectNow()
          }
          .font(.caption.weight(.semibold))
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(Color.white.opacity(0.2), in: Capsule())
          .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(.top, 16)
        Spacer()
      }
      .allowsHitTesting(true)

    case .failed(let reason):
      ZStack {
        Color.black.opacity(0.55).ignoresSafeArea()
        VStack(spacing: 16) {
          Image(systemName: "wifi.exclamationmark")
            .font(.system(size: 38))
            .foregroundStyle(.orange)
          Text("连接已中断")
            .font(.headline)
            .foregroundStyle(.white)
          Text(reason)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.8))
            .multilineTextAlignment(.center)
            .lineLimit(3)
          HStack(spacing: 12) {
            Button("返回列表") {
              model.disconnectSession()
            }
            .buttonStyle(.bordered)
            .tint(.white)

            Button("立即重连") {
              model.triggerReconnectNow()
            }
            .buttonStyle(.borderedProminent)
          }
        }
        .padding(24)
        .frame(maxWidth: 320)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .preferredColorScheme(.dark)
      }
    }
  }
}

/// Matches IMG_5552 & IMG_5553: Fullscreen remote Mac canvas + floating status/control bar + control popover + quick dock.
private struct RemoteDesktopSessionView: View {
  @Bindable var model: AppModel
  @Bindable var session: HostSession
  @Environment(\.scenePhase) private var scenePhase

  @State private var cursorNormalized = CGPoint(x: 0.5, y: 0.5)
  @State private var keyboardActive = false
  @State private var showingControlPopover = false
  @State private var showingLauncher = false
  @State private var showingAssistLauncher = false
  @State private var launcherDetent: PresentationDetent = .fraction(0.45)
  @State private var sideDrawerDragTranslation: CGFloat = 0
  @State private var composingKeyboardText = ""
  @State private var recentCommittedText = ""
  @State private var keyboardPreviewClearTask: Task<Void, Never>?
  @State private var showingConnectionInfo = false
  @State private var showingMenuBar = false
  @State private var showingSettings = false
  @State private var showingTouchBar = false
  @State private var showingControlCenter = false
  @State private var unlockPassword = ""
  @State private var pinnedConflict: (peer: String, app: PinnedApp)?
  @State private var lastContainerSize: CGSize = .zero
  @State private var keyboardHeight: CGFloat = 0

  private static let portraitBottomDockHeight: CGFloat = 72
  private static let iPadRightRailTotalWidth: CGFloat = 74

  @State private var heldControl = false
  @State private var heldOption = false
  @State private var heldCommand = false
  @State private var voice = VoiceDictationService()
  @State private var isHoldingVoice = false

  var body: some View {
    GeometryReader { proxy in
      let isLandscapeRail = proxy.size.width > 740 || proxy.size.width > proxy.size.height
      let stageWidth = max(1, proxy.size.width - (isLandscapeRail ? Self.iPadRightRailTotalWidth : 0))
      let bottomReserve: CGFloat = (!isLandscapeRail && keyboardHeight == 0) ? Self.portraitBottomDockHeight : 0
      let stageHeight = max(1, proxy.size.height - bottomReserve)
      let panOffset = keyboardPanOffset(in: proxy.size, isLandscapeRail: isLandscapeRail)

      ZStack {
        Color.black.ignoresSafeArea()

        VStack(spacing: 0) {
          HStack(spacing: 0) {
            ZStack {
              VideoLayerView(
                controller: model.videoController,
                fillScreen: model.settings.zoomToFit
              )

              if !session.isScreenLocked {
                InputOverlayView(
                  inputMode: model.settings.inputMode,
                  videoSize: model.videoController.videoSize,
                  zoomToFit: model.settings.zoomToFit,
                  cursorNormalized: cursorNormalized,
                  isKeyboardBridgeActive: keyboardActive,
                  onCursorMoved: { cursorNormalized = $0 },
                  onInputEvent: { event in
                    if case .pointer(_, _, let buttons) = event, buttons != 0 {
                      voice.handleInputPositionChanged()
                    } else if case .key(let keysym, let down) = event, down,
                              [Keysym.returnKey, Keysym.tab, Keysym.left, Keysym.right, Keysym.up, Keysym.down].contains(keysym)
                    {
                      voice.handleInputPositionChanged()
                    }
                    session.sendInput(event)
                  }
                )
              }
            }
            .frame(width: stageWidth, height: stageHeight)
            .offset(y: -panOffset)
            .animation(.snappy(duration: 0.25), value: panOffset)
            .clipped()

            if isLandscapeRail {
              ipadRightVerticalRail
                .padding(.leading, 4)
                .padding(.trailing, 4)
                .padding(.vertical, 12)
            }
          }

          if !isLandscapeRail && keyboardHeight == 0 {
            bottomFloatingBar
              .frame(height: Self.portraitBottomDockHeight)
          }
        }

        // Hidden keyboard/IME bridge
        KeyboardBridgeRepresentable(
          isFirstResponder: $keyboardActive,
          onText: { text in
            appendKeyboardPreview(text)
            session.sendText(text)
          },
          onComposingTextChanged: { composing in
            composingKeyboardText = composing
          },
          onKey: { keysym, down in
            if down {
              if keysym == Keysym.backSpace, !recentCommittedText.isEmpty {
                recentCommittedText.removeLast()
              } else if keysym == Keysym.returnKey {
                recentCommittedText = ""
              }
            }
            session.sendInput(.key(keysym: keysym, down: down))
          },
          onResign: {
            composingKeyboardText = ""
            recentCommittedText = ""
            keyboardPreviewClearTask?.cancel()
            releaseAllModifiers()
          }
        )
        .frame(width: 1, height: 1)
        .opacity(0.01)

        VStack(spacing: 8) {
          if showingTouchBar {
            TouchBarStripView(session: session)
              .transition(.move(edge: .top).combined(with: .opacity))
          }

          Spacer()

          if keyboardActive && (!composingKeyboardText.isEmpty || !recentCommittedText.isEmpty) {
            keyboardPreviewBanner
          }

          if keyboardActive {
            modifierKeyBar
          }

          if voice.isListening || voice.errorMessage != nil {
            voiceStatusBanner
          }

          if keyboardHeight == 0 && isLandscapeRail, case .other(let name) = session.controller {
            HStack(spacing: 10) {
              Image(systemName: "eye")
                .foregroundStyle(.white)
              Text("正在观看 · \(name) 在操作")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
              Button("接管") {
                session.takeControl()
              }
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 14)
              .padding(.vertical, 6)
              .background(Color.blue, in: Capsule())
              .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(.ultraThinMaterial, in: Capsule())
          }
        }
        .padding(.bottom, keyboardHeight > 0 ? max(8, keyboardHeight - proxy.safeAreaInsets.bottom + 8) : 8)
        .padding(.trailing, isLandscapeRail ? Self.iPadRightRailTotalWidth : 0)

        if showingControlCenter {
          Color.black.opacity(0.25)
            .ignoresSafeArea()
            .onTapGesture {
              withAnimation(.snappy(duration: 0.2)) { showingControlCenter = false }
            }

          VStack {
            if isLandscapeRail {
              HStack {
                Spacer()
                MacControlCenterView(
                  model: model,
                  session: session,
                  onOpenMenuBar: { showingMenuBar = true },
                  onOpenSettings: { showingSettings = true },
                  onOpenConnectionInfo: { showingConnectionInfo = true },
                  onToggleKeyboard: { keyboardActive.toggle() },
                  onDismiss: {
                    withAnimation(.snappy(duration: 0.2)) { showingControlCenter = false }
                  }
                )
                .padding(.top, 16)
                .padding(.trailing, 80)
              }
              Spacer()
            } else {
              Spacer()
              HStack {
                Spacer()
                MacControlCenterView(
                  model: model,
                  session: session,
                  onOpenMenuBar: { showingMenuBar = true },
                  onOpenSettings: { showingSettings = true },
                  onOpenConnectionInfo: { showingConnectionInfo = true },
                  onToggleKeyboard: { keyboardActive.toggle() },
                  onDismiss: {
                    withAnimation(.snappy(duration: 0.2)) { showingControlCenter = false }
                  }
                )
                .padding(.bottom, Self.portraitBottomDockHeight + 8)
                .padding(.trailing, 14)
              }
            }
          }
          .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topTrailing)))
          .zIndex(30)
        }

        if isLandscapeRail && showingLauncher {
          landscapeRightLauncherOverlay(in: proxy.size)
            .transition(.move(edge: .trailing).combined(with: .opacity))
            .zIndex(25)
        }

        if session.isScreenLocked {
          lockScreenOverlay
        }
      }
      .onAppear {
        lastContainerSize = proxy.size
        updateDisplayViewport(for: proxy.size)
        if session.appIcons.isEmpty { session.fetchLauncher() }
        voice.setLocale(model.settings.voiceInputLocale.locale)
        voice.onWillStart = { [weak model] in
          model?.prepareAudioSessionForDictation()
        }
        voice.onDidStop = { [weak model] in
          model?.restoreAudioSessionAfterDictation()
        }
        if session.isAssistAppSelectionPending {
          session.hasCompletedInitialLauncher = true
          showingAssistLauncher = true
        } else if !session.hasCompletedInitialLauncher {
          session.hasCompletedInitialLauncher = true
          launcherDetent = .large
          showingLauncher = true
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notif in
        guard let endFrame = notif.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let sceneHeight = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? proxy.size.height
        let overlap = max(0, sceneHeight - endFrame.minY)
        withAnimation(.snappy(duration: 0.2)) {
          keyboardHeight = overlap > 60 ? overlap : 0
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
        withAnimation(.snappy(duration: 0.2)) {
          keyboardHeight = 0
        }
      }
      .onChange(of: proxy.size) { _, newSize in
        guard scenePhase == .active, !model.isAppInBackground else { return }
        lastContainerSize = newSize
        updateDisplayViewport(for: newSize)
      }
      .onChange(of: scenePhase) { _, phase in
        guard phase == .active else { return }
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(80))
          guard scenePhase == .active, !model.isAppInBackground else { return }
          let targetSize = proxy.size.width >= 320 && proxy.size.height >= 320 ? proxy.size : lastContainerSize
          guard targetSize.width >= 320, targetSize.height >= 320 else { return }
          lastContainerSize = targetSize
          updateDisplayViewport(for: targetSize, force: true)
        }
      }
      .onChange(of: model.videoController.isPiPActive) { _, active in
        guard !active, scenePhase == .active, !model.isAppInBackground else { return }
        model.videoController.recoverAfterForeground()
        let targetSize = proxy.size.width >= 320 && proxy.size.height >= 320 ? proxy.size : lastContainerSize
        if targetSize.width >= 320, targetSize.height >= 320 {
          lastContainerSize = targetSize
          updateDisplayViewport(for: targetSize, force: true)
        }
      }
      .onChange(of: session.state) { _, newState in
        if case .running = newState, scenePhase == .active, !model.isAppInBackground {
          let targetSize = proxy.size.width >= 320 && proxy.size.height >= 320 ? proxy.size : lastContainerSize
          if targetSize.width >= 320, targetSize.height >= 320 {
            lastContainerSize = targetSize
            updateDisplayViewport(for: targetSize, force: true)
          }
        }
      }
      .onChange(of: session.isAssistAppSelectionPending) { _, pending in
        if pending {
          session.hasCompletedInitialLauncher = true
          showingAssistLauncher = true
        }
      }
      .onChange(of: model.settings.voiceInputLocale) { _, locale in
        voice.setLocale(locale.locale)
      }
      .onChange(of: model.settings.voiceInputMode) { _, mode in
        if mode == .macLocalOnly && voice.isListening {
          voice.stop(commitPending: true)
        }
      }
      .onChange(of: session.textInputState) { oldState, newState in
        if voice.isListening && oldState?.frame != newState?.frame {
          voice.handleInputPositionChanged()
        }
        if model.settings.autoKeyboard {
          keyboardActive = (newState != nil)
        }
      }
      .onChange(of: session.menuBar?.appName) { _, appName in
        if case .you = session.controller,
           !session.isAssistAppSelectionPending
        {
          let path = session.launcherContents?.windows.first(where: { $0.appName == appName })?.appPath
            ?? session.launcherContents?.apps.first(where: { $0.name == appName })?.path
            ?? session.launcherContents?.dock.first(where: { $0.name == appName })?.path
          model.claimSync.updateOwnClaim(hostKey: session.mac.key, appName: appName, appPath: path)
        }
      }
      .onChange(of: session.controller) { _, controller in
        if case .you = controller,
           !session.isAssistAppSelectionPending,
           session.awaitingWindowApp == nil,
           model.claimSync.ownClaim == nil,
           let appName = session.menuBar?.appName
        {
          let path = session.launcherContents?.windows.first(where: { $0.appName == appName })?.appPath
            ?? session.launcherContents?.apps.first(where: { $0.name == appName })?.path
          model.claimSync.updateOwnClaim(hostKey: session.mac.key, appName: appName, appPath: path)
        }
      }
      .onDisappear {
        voice.stop(commitPending: false)
        model.claimSync.clearOwnClaim()
      }
    }
    .ignoresSafeArea(.keyboard)
    .preferredColorScheme(.dark)
    .fullScreenCover(isPresented: $showingAssistLauncher) {
      LauncherDrawerView(
        model: model,
        session: session,
        detent: .constant(.large),
        isAssistMode: true,
        excludedApp: resolvedAssistExcludedApp,
        peerControllerName: session.assistPeerControllerName,
        onSwitchToTakeover: {
          let excluded = resolvedAssistExcludedApp
          showingAssistLauncher = false
          session.cancelAssistSelection()
          let targetName = excluded?.appName ?? session.menuBar?.appName
          let targetPath = excluded?.appPath
          Task {
            await session.takeControlAndWait()
            model.claimSync.updateOwnClaim(hostKey: session.mac.key, appName: targetName, appPath: targetPath)
          }
        },
        onCancelAssist: {
          showingAssistLauncher = false
          session.cancelAssistSelection()
        }
      )
    }
    .sheet(isPresented: Binding(
      get: {
        showingLauncher && !(lastContainerSize.width > 740 || lastContainerSize.width > lastContainerSize.height)
      },
      set: { showingLauncher = $0 }
    )) {
      LauncherDrawerView(model: model, session: session, detent: $launcherDetent)
        .presentationDetents([.fraction(0.45), .large], selection: $launcherDetent)
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.45)))
        .presentationSizing(.page)
    }
    .sheet(isPresented: $showingConnectionInfo) {
      ConnectionInfoSheet(model: model, session: session)
    }
    .sheet(isPresented: $showingMenuBar) {
      MenuBarSheet(session: session)
    }
    .sheet(isPresented: $showingSettings) {
      SettingsSheet(model: model)
    }
    .alert(
      "暂不支持两个设备远控同一软件",
      isPresented: Binding(
        get: { pinnedConflict != nil },
        set: { if !$0 { pinnedConflict = nil } }
      )
    ) {
      Button("取消", role: .cancel) { pinnedConflict = nil }
      Button("仍要打开并接管") {
        if let app = pinnedConflict?.app {
          if case .other = session.controller { session.takeControl() }
          model.claimSync.updateOwnClaim(hostKey: session.mac.key, appName: app.name, appPath: app.path)
          session.openApp(path: app.path)
        }
        pinnedConflict = nil
      }
    } message: {
      if let pinnedConflict {
        Text("「\(pinnedConflict.peer)」当前正在远控「\(pinnedConflict.app.name)」，为避免双端操作冲突并保持连贯性，建议选择其他软件。")
      }
    }
  }

  private var resolvedAssistExcludedApp: HostSession.AssistExcludedApp? {
    if let claim = model.claimSync.activePeerClaim(
      forHostKey: session.mac.key,
      controllerName: session.assistPeerControllerName
    ) {
      return HostSession.AssistExcludedApp(appName: claim.appName, appPath: claim.appPath)
    }
    return session.assistExcludedApp
  }

  private func updateDisplayViewport(for size: CGSize, force: Bool = false) {
    guard size.width >= 320, size.height >= 320 else { return }
    let isLandscapeRail = size.width > 740 || size.width > size.height
    let railWidth: CGFloat = isLandscapeRail ? Self.iPadRightRailTotalWidth : 0
    let bottomReserve: CGFloat = isLandscapeRail ? 0 : Self.portraitBottomDockHeight
    let w = max(320, Int((size.width - railWidth).rounded()))
    let h = max(320, Int((size.height - bottomReserve).rounded()))
    let display = DisplaySize(width: w, height: h)
    model.activeViewport = display
    session.resizeDisplay(display, force: force)
  }

  private func keyboardPanOffset(in containerSize: CGSize, isLandscapeRail: Bool) -> CGFloat {
    guard keyboardHeight > 0 else { return 0 }
    let railWidth: CGFloat = isLandscapeRail ? Self.iPadRightRailTotalWidth : 0
    let areaW = max(1, containerSize.width - railWidth)
    let areaH = max(1, containerSize.height)
    let videoSize = model.videoController.videoSize
    let contentH: CGFloat
    let contentMinY: CGFloat
    if videoSize.width > 0, videoSize.height > 0 {
      let scale = model.settings.zoomToFit
        ? max(areaW / videoSize.width, areaH / videoSize.height)
        : min(areaW / videoSize.width, areaH / videoSize.height)
      contentH = videoSize.height * scale
      contentMinY = (areaH - contentH) / 2
    } else {
      contentH = areaH
      contentMinY = 0
    }
    let normBottom: CGFloat = if let tis = session.textInputState {
      min(1.0, max(0.0, (tis.caret ?? tis.frame).maxY))
    } else {
      min(1.0, max(cursorNormalized.y, 0.55) + 0.14)
    }
    let focusBottomY = contentMinY + normBottom * contentH + 14
    let visibleBottom = containerSize.height - keyboardHeight - (keyboardActive ? 46 : 12)
    return min(keyboardHeight, max(0, focusBottomY - visibleBottom))
  }

  // MARK: - Landscape Right Vertical Rail

  private var ipadRightVerticalRail: some View {
    HStack(spacing: 4) {
      VStack(spacing: 12) {
        controlCenterCircleButton(size: 48)

        Spacer()

        appMenuCircleButton(size: 48)

        railCircleButton(icon: "square.grid.2x2", active: showingLauncher) {
          withAnimation(.snappy(duration: 0.25)) {
            launcherDetent = .fraction(0.45)
            showingLauncher = true
          }
        }

        voiceControlButton(size: 48)

        railCircleButton(icon: keyboardActive ? "keyboard.chevron.compact.down" : "keyboard", active: keyboardActive) {
          keyboardActive.toggle()
        }

        Button {
          showingControlPopover = true
        } label: {
          Image(systemName: "ellipsis")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 48, height: 48)
            .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingControlPopover, arrowEdge: .trailing) {
          controlPopoverMenu
            .presentationCompactAdaptation(.popover)
        }

        Spacer()
      }
      .frame(width: 52)

      rightLauncherGrabberPill
    }
    .frame(width: 66)
    .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: 16)
        .onEnded { value in
          if value.translation.width < -18 && abs(value.translation.width) > abs(value.translation.height) {
            withAnimation(.snappy(duration: 0.25)) {
              launcherDetent = .fraction(0.45)
              showingLauncher = true
            }
          }
        }
    )
  }

  private var rightLauncherGrabberPill: some View {
    Capsule()
      .fill(Color.white.opacity(0.45))
      .frame(width: 5, height: 48)
      .frame(width: 10, height: 84)
      .contentShape(Rectangle())
      .onTapGesture {
        withAnimation(.snappy(duration: 0.25)) {
          launcherDetent = .fraction(0.45)
          showingLauncher = true
        }
      }
  }

  private func landscapeRightLauncherOverlay(in containerSize: CGSize) -> some View {
    let halfWidth = min(max(340, containerSize.width * 0.45), max(340, containerSize.width - 52))
    let fullWidth = max(halfWidth, containerSize.width - 24)
    let baseWidth = launcherDetent == .large ? fullWidth : halfWidth
    let currentWidth = min(fullWidth, max(180, baseWidth - sideDrawerDragTranslation))
    let cornerShape = UnevenRoundedRectangle(
      topLeadingRadius: 24,
      bottomLeadingRadius: 24,
      bottomTrailingRadius: 0,
      topTrailingRadius: 0,
      style: .continuous
    )

    let edgeDragGesture = DragGesture(minimumDistance: 10)
      .onChanged { value in
        sideDrawerDragTranslation = value.translation.width
      }
      .onEnded { value in
        let dx = value.translation.width
        let predictedDx = value.predictedEndTranslation.width
        withAnimation(.snappy(duration: 0.26)) {
          sideDrawerDragTranslation = 0
          if launcherDetent != .large {
            if dx < -55 || predictedDx < -110 {
              launcherDetent = .large
            } else if dx > 65 || predictedDx > 120 {
              showingLauncher = false
            }
          } else {
            if dx > containerSize.width * 0.42 {
              showingLauncher = false
            } else if dx > 65 || predictedDx > 120 {
              launcherDetent = .fraction(0.45)
            }
          }
        }
      }

    return ZStack(alignment: .trailing) {
      Color.black.opacity(0.32)
        .ignoresSafeArea()
        .onTapGesture {
          withAnimation(.snappy(duration: 0.25)) {
            showingLauncher = false
          }
        }

      HStack(spacing: 0) {
        Spacer(minLength: 0)

        ZStack(alignment: .leading) {
          LauncherDrawerView(
            model: model,
            session: session,
            detent: $launcherDetent,
            isSideDrawer: true,
            onClose: {
              withAnimation(.snappy(duration: 0.25)) {
                showingLauncher = false
              }
            }
          )
          .padding(.leading, 12)

          // Left-edge vertical handle: drag left to expand toward middle, drag right to collapse/close
          VStack {
            Spacer()
            Capsule()
              .fill(Color.white.opacity(0.45))
              .frame(width: 5, height: 54)
            Spacer()
          }
          .frame(width: 24)
          .frame(maxHeight: .infinity)
          .contentShape(Rectangle())
          .gesture(edgeDragGesture)
        }
        .frame(width: currentWidth)
        .frame(maxHeight: .infinity)
        .background(Color(white: 0.08).opacity(0.96), in: cornerShape)
        .overlay(cornerShape.stroke(Color.white.opacity(0.14), lineWidth: 1))
        .clipShape(cornerShape)
      }
    }
  }

  private func appMenuCircleButton(size: CGFloat) -> some View {
    Button {
      session.fetchMenuBar()
      showingMenuBar = true
    } label: {
      Group {
        if let appName = session.menuBar?.appName, !appName.isEmpty,
           let iconData = matchedAppIconData(forAppName: appName),
           let ui = UIImage(data: iconData)
        {
          Image(uiImage: ui)
            .resizable()
            .scaledToFill()
            .frame(width: size * 0.62, height: size * 0.62)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
        } else {
          Image(systemName: "apple.logo")
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
        }
      }
      .frame(width: size, height: size)
      .background(showingMenuBar ? Color.blue : Color.clear, in: Circle())
      .background(.ultraThinMaterial, in: Circle())
    }
    .buttonStyle(.plain)
  }

  private func controlCenterCircleButton(size: CGFloat) -> some View {
    Button {
      withAnimation(.snappy(duration: 0.2)) {
        showingControlCenter.toggle()
      }
    } label: {
      Image(systemName: "switch.2")
        .font(.system(size: size * 0.42, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(showingControlCenter ? Color.blue : Color.clear, in: Circle())
        .background(.ultraThinMaterial, in: Circle())
    }
    .buttonStyle(.plain)
  }

  private func railCircleButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.title3.weight(.semibold))
        .foregroundStyle(.white)
        .frame(width: 48, height: 48)
        .background(active ? Color.blue : Color.clear, in: Circle())
        .background(.ultraThinMaterial, in: Circle())
    }
    .buttonStyle(.plain)
  }

  // MARK: - Pinned Quick Dock Strip (User Feature #2)

  @ViewBuilder
  private var pinnedQuickStrip: some View {
    let pinned = model.pinnedApps.apps(forHostKey: session.mac.key)
    if !pinned.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(pinned) { app in
            Button {
              let otherController: String? = if case .other(let name) = session.controller { name } else { nil }
              let remoteFrontApp = session.menuBar?.appName ?? session.launcherContents?.windows.first?.appName
              if let peer = model.claimSync.conflictingPeer(
                forHostKey: session.mac.key,
                appName: app.name,
                appPath: app.path,
                activeControllerName: otherController,
                remoteFrontAppName: remoteFrontApp
              ) {
                pinnedConflict = (peer, app)
              } else {
                if case .other = session.controller { session.takeControl() }
                model.claimSync.updateOwnClaim(hostKey: session.mac.key, appName: app.name, appPath: app.path)
                session.openApp(path: app.path)
              }
            } label: {
              HStack(spacing: 5) {
                if let data = session.appIcons[app.path], let ui = UIImage(data: data) {
                  Image(uiImage: ui)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                  Image(systemName: "app.fill")
                    .font(.caption2)
                }
                Text(app.name)
                  .font(.caption2.weight(.medium))
                  .lineLimit(1)
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 14)
      }
    }
  }

  // MARK: - Keyboard Preview & Modifier Key Strip

  private var keyboardPreviewBanner: some View {
    HStack(spacing: 8) {
      Image(systemName: "keyboard")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.blue)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 0) {
          if !recentCommittedText.isEmpty {
            Text(recentCommittedText)
              .font(.callout)
              .foregroundStyle(.white)
          }
          if !composingKeyboardText.isEmpty {
            Text(composingKeyboardText)
              .font(.callout.weight(.semibold))
              .foregroundStyle(.cyan)
              .underline()
          }
          Rectangle()
            .fill(Color.blue)
            .frame(width: 2, height: 16)
            .padding(.leading, 2)
        }
      }

      Button {
        composingKeyboardText = ""
        recentCommittedText = ""
        keyboardPreviewClearTask?.cancel()
      } label: {
        Image(systemName: "xmark.circle.fill")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: 480)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
    )
    .padding(.horizontal, 14)
  }

  private func appendKeyboardPreview(_ committed: String) {
    recentCommittedText += committed
    if recentCommittedText.count > 64 {
      recentCommittedText = String(recentCommittedText.suffix(64))
    }
    keyboardPreviewClearTask?.cancel()
    keyboardPreviewClearTask = Task {
      try? await Task.sleep(for: .seconds(3.5))
      guard !Task.isCancelled else { return }
      recentCommittedText = ""
    }
  }

  private var modifierKeyBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        modifierToggle("⌃", isOn: $heldControl, keysym: Keysym.controlLeft)
        modifierToggle("⌥", isOn: $heldOption, keysym: Keysym.optionLeft)
        modifierToggle("⌘", isOn: $heldCommand, keysym: Keysym.commandLeft)
        quickKeyButton("⎋", keysym: Keysym.escape)
        quickKeyButton("⇥", keysym: Keysym.tab)
        quickKeyButton("⌘C") { pressCombo(modifier: Keysym.commandLeft, key: 0x63) }
        quickKeyButton("⌘V") { pressCombo(modifier: Keysym.commandLeft, key: 0x76) }
        quickKeyButton("⌃C") { pressCombo(modifier: Keysym.controlLeft, key: 0x63) }
        Button("收起") {
          keyboardActive = false
          session.leaveTextInput()
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.18), in: Capsule())
      }
      .padding(.horizontal, 14)
    }
  }

  private func modifierToggle(_ label: String, isOn: Binding<Bool>, keysym: UInt32) -> some View {
    Button {
      isOn.wrappedValue.toggle()
      session.sendInput(.key(keysym: keysym, down: isOn.wrappedValue))
    } label: {
      Text(label)
        .font(.subheadline.weight(.semibold))
        .frame(minWidth: 34, minHeight: 30)
        .background(isOn.wrappedValue ? Color.blue : Color.white.opacity(0.16), in: Capsule())
        .foregroundStyle(.white)
    }
    .buttonStyle(.plain)
  }

  private func quickKeyButton(_ label: String, keysym: UInt32) -> some View {
    quickKeyButton(label) {
      session.sendInput(.key(keysym: keysym, down: true))
      session.sendInput(.key(keysym: keysym, down: false))
    }
  }

  private func quickKeyButton(_ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(label)
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .frame(minHeight: 30)
        .background(Color.white.opacity(0.16), in: Capsule())
        .foregroundStyle(.white)
    }
    .buttonStyle(.plain)
  }

  private func pressCombo(modifier: UInt32, key: UInt32) {
    session.sendInput(.key(keysym: modifier, down: true))
    session.sendInput(.key(keysym: key, down: true))
    session.sendInput(.key(keysym: key, down: false))
    session.sendInput(.key(keysym: modifier, down: false))
  }

  private func releaseAllModifiers() {
    if heldControl {
      heldControl = false
      session.sendInput(.key(keysym: Keysym.controlLeft, down: false))
    }
    if heldOption {
      heldOption = false
      session.sendInput(.key(keysym: Keysym.optionLeft, down: false))
    }
    if heldCommand {
      heldCommand = false
      session.sendInput(.key(keysym: Keysym.commandLeft, down: false))
    }
  }

  // MARK: - Bottom Floating Controls (Centered Pull Grabber + Symmetrical Centered 4-Circle Row)

  private func launcherGrabberPill(width: CGFloat = 44) -> some View {
    Capsule()
      .fill(Color.white.opacity(0.45))
      .frame(width: width, height: 5)
      .frame(width: max(width + 40, 88), height: 22)
      .contentShape(Rectangle())
      .onTapGesture {
        launcherDetent = .fraction(0.45)
        showingLauncher = true
      }
      .gesture(
        DragGesture(minimumDistance: 12)
          .onEnded { value in
            if value.translation.height < -14 {
              launcherDetent = .fraction(0.45)
              showingLauncher = true
            }
          }
      )
  }

  private var bottomFloatingBar: some View {
    VStack(spacing: 4) {
      // Centered horizontal pull-up grabber bar
      launcherGrabberPill(width: 44)
        .frame(maxWidth: .infinity, alignment: .center)

      // Symmetrical centered buttons radiating outward from center: [AppLogo] [Voice] | [ControlCenter] [More]
      HStack(spacing: 16) {
        Spacer(minLength: 0)

        appMenuCircleButton(size: 44)

        voiceControlButton(size: 44)

        controlCenterCircleButton(size: 44)

        Button {
          showingControlPopover = true
        } label: {
          Image(systemName: "ellipsis")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingControlPopover, arrowEdge: .bottom) {
          controlPopoverMenu
            .presentationCompactAdaptation(.popover)
        }

        if case .other(let name) = session.controller {
          Button("接管(\(name))") {
            session.takeControl()
          }
          .font(.caption.weight(.semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .frame(height: 36)
          .background(Color.blue, in: Capsule())
        } else if case .nobody = session.controller {
          Button("接管") {
            session.takeControl()
          }
          .font(.caption.weight(.semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .frame(height: 36)
          .background(Color.blue, in: Capsule())
        }

        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 2)
  }

  // MARK: - Voice Dictation Button & Live Banner

  private func voiceControlButton(size: CGFloat = 44) -> some View {
    let micEnabledOnDevice = model.settings.voiceInputMode == .thisDeviceDictation
    let active = micEnabledOnDevice && voice.isListening
    let cancelling = micEnabledOnDevice && voice.isCancellingHold
    let holdGesture = LongPressGesture(minimumDuration: 0.35)
      .sequenced(before: DragGesture(minimumDistance: 0))
      .onChanged { value in
        guard micEnabledOnDevice else { return }
        switch value {
        case .second(true, let drag):
          if !isHoldingVoice {
            isHoldingVoice = true
            voice.beginHold { text in
              session.sendText(text)
            }
          }
          let dy = drag?.translation.height ?? 0
          voice.isCancellingHold = (dy < -45)
        default:
          break
        }
      }
      .onEnded { _ in
        if isHoldingVoice {
          isHoldingVoice = false
          voice.endHold()
        }
      }

    return Image(systemName: !micEnabledOnDevice ? "mic.slash.fill" : (cancelling ? "xmark" : (active ? "waveform" : "mic.fill")))
      .font(.system(size: size * 0.39, weight: .semibold))
      .foregroundStyle(!micEnabledOnDevice ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
      .frame(width: size, height: size)
      .background(
        cancelling ? Color.red : (active ? Color.blue : Color.clear),
        in: Circle()
      )
      .background(.ultraThinMaterial, in: Circle())
      .scaleEffect(active ? 1.08 : 1.0)
      .animation(.snappy(duration: 0.18), value: active)
      .contentShape(Circle())
      .onTapGesture {
        guard micEnabledOnDevice else {
          showingControlPopover = true
          return
        }
        guard !isHoldingVoice else { return }
        voice.toggle { text in
          session.sendText(text)
        }
      }
      .gesture(holdGesture)
  }

  private var voiceStatusBanner: some View {
    HStack(spacing: 10) {
      if let err = voice.errorMessage, !voice.isListening {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
        Text(err)
          .font(.caption)
          .foregroundStyle(.white)
          .lineLimit(2)
        Spacer()
        Button("关闭") {
          voice.stop(commitPending: false)
        }
        .font(.caption.weight(.semibold))
      } else {
        Image(systemName: voice.isCancellingHold ? "trash.fill" : "waveform")
          .foregroundStyle(voice.isCancellingHold ? .red : .blue)
          .symbolEffect(.variableColor.iterative, isActive: voice.isListening && !voice.isCancellingHold)

        VStack(alignment: .leading, spacing: 2) {
          if voice.isCancellingHold {
            Text("松开手指取消本次语音输入")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.red)
          } else if !voice.liveTranscript.isEmpty {
            Text(voice.liveTranscript)
              .font(.subheadline)
              .foregroundStyle(.white)
              .lineLimit(2)
          } else if session.textInputState == nil {
            Text("正在听写（请先点击 Mac 输入框；也可直接上屏）")
              .font(.caption)
              .foregroundStyle(.orange)
          } else {
            Text(voice.mode == .holdListening ? "正在听写，松开发送 / 上滑取消" : "正在语音转文字，点击右侧按钮停止")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        Spacer(minLength: 4)

        if voice.mode == .toggleListening {
          Button("取消") {
            voice.stop(commitPending: false)
          }
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .padding(.horizontal, 14)
  }

  // MARK: - Control Popover (Matches IMG_5553)

  private var controlPopoverMenu: some View {
    VStack(spacing: 16) {
      // 3x2 grid of action tiles matching IMG_5553
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 14) {
        popoverTile(
          icon: "keyboard.badge.ellipsis",
          title: "自动键盘",
          active: model.settings.autoKeyboard
        ) {
          model.settings.autoKeyboard.toggle()
        }

        popoverTile(
          icon: "plus.magnifyingglass",
          title: "缩放画面",
          active: model.settings.zoomToFit
        ) {
          model.settings.zoomToFit.toggle()
        }

        popoverTile(
          icon: "pip.enter",
          title: "小窗",
          active: model.videoController.isPiPActive
        ) {
          showingControlPopover = false
          model.startPiP()
        }

        popoverTile(
          icon: model.settings.audioOutputMode == .macLocal
            ? "desktopcomputer"
            : (model.settings.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"),
          title: model.settings.audioOutputMode == .macLocal ? "Mac 出声" : "静音",
          active: model.settings.audioOutputMode == .thisDevice && model.settings.audioMuted
        ) {
          if model.settings.audioOutputMode == .macLocal {
            model.setAudioOutputMode(.thisDevice)
            model.setAudioMuted(false)
          } else {
            model.setAudioMuted(!model.settings.audioMuted)
          }
        }

        popoverTile(
          icon: "info.circle",
          title: "连接信息",
          active: false
        ) {
          showingControlPopover = false
          showingConnectionInfo = true
        }

        popoverTile(
          icon: "keyboard",
          title: "软键盘",
          active: keyboardActive
        ) {
          showingControlPopover = false
          keyboardActive.toggle()
        }

        popoverTile(
          icon: "menubar.rectangle",
          title: "菜单栏",
          active: false
        ) {
          showingControlPopover = false
          session.fetchMenuBar()
          showingMenuBar = true
        }

        popoverTile(
          icon: "rectangle.compress.vertical",
          title: "Touch Bar",
          active: showingTouchBar
        ) {
          showingControlPopover = false
          withAnimation(.snappy(duration: 0.2)) { showingTouchBar.toggle() }
          if showingTouchBar { session.fetchTouchBar() }
        }
      }

      Divider()

      // 显示模式（副屏不黑屏 / 黑屏隐私远控）
      HStack {
        Text("显示模式")
          .font(.subheadline)
          .foregroundStyle(.secondary)
        Spacer()
        Picker("显示模式", selection: Binding(
          get: { model.settings.remoteDisplayMode },
          set: { model.setRemoteDisplayMode($0) }
        )) {
          ForEach(RemoteDisplayMode.allCases, id: \.self) { mode in
            Text(mode.shortTitle).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .frame(width: 156)
      }

      // 声音输出
      HStack {
        Text("声音输出")
          .font(.subheadline)
          .foregroundStyle(.secondary)
        Spacer()
        Picker("声音输出", selection: Binding(
          get: { model.settings.audioOutputMode },
          set: { model.setAudioOutputMode($0) }
        )) {
          ForEach(AudioOutputMode.allCases, id: \.self) { mode in
            Text(mode.shortTitle).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .frame(width: 156)
      }

      // 麦克风 / 语音输入
      HStack {
        Text("语音输入")
          .font(.subheadline)
          .foregroundStyle(.secondary)
        Spacer()
        Picker("语音输入", selection: Binding(
          get: { model.settings.voiceInputMode },
          set: { mode in
            model.settings.voiceInputMode = mode
            if mode == .macLocalOnly && voice.isListening {
              voice.stop(commitPending: true)
            }
          }
        )) {
          ForEach(VoiceInputMode.allCases, id: \.self) { mode in
            Text(mode.shortTitle).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .frame(width: 156)
      }

      if model.settings.voiceInputMode == .thisDeviceDictation {
        HStack {
          Text("听写语言")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Spacer()
          Picker("听写语言", selection: Binding(
            get: { model.settings.voiceInputLocale },
            set: { model.settings.voiceInputLocale = $0 }
          )) {
            ForEach(VoiceInputLocale.allCases, id: \.self) { locale in
              Text(locale.title).tag(locale)
            }
          }
          .pickerStyle(.menu)
        }
      }

      // 输入方式
      HStack {
        Text("输入方式")
          .font(.subheadline)
          .foregroundStyle(.secondary)
        Spacer()
        Picker("输入方式", selection: Binding(
          get: { model.settings.inputMode },
          set: { model.settings.inputMode = $0 }
        )) {
          ForEach(InputMode.allCases, id: \.self) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .frame(width: 156)
      }

      // 连接性能
      HStack {
        Text("连接性能")
          .font(.subheadline)
          .foregroundStyle(.secondary)
        Spacer()
        Picker("连接性能", selection: Binding(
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

      // Bottom action pills: 设置, 返回列表, 断开
      HStack(spacing: 8) {
        Button {
          showingControlPopover = false
          showingSettings = true
        } label: {
          Label("设置", systemImage: "gearshape")
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)

        Button {
          showingControlPopover = false
          model.disconnectSession()
        } label: {
          Label("返回列表", systemImage: "list.bullet")
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)

        Button {
          showingControlPopover = false
          model.disconnectSession()
        } label: {
          Label("断开", systemImage: "xmark.circle")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(18)
    .frame(width: 318)
    .preferredColorScheme(.dark)
  }

  private func matchedAppIconData(forAppName name: String) -> Data? {
    if let app = session.launcherContents?.apps.first(where: { $0.name == name }),
       let data = session.appIcons[app.path]
    {
      return data
    }
    if let app = session.launcherContents?.dock.first(where: { $0.name == name }),
       let data = session.appIcons[app.path]
    {
      return data
    }
    if let win = session.launcherContents?.windows.first(where: { $0.appName == name }),
       let path = win.appPath,
       let data = session.appIcons[path]
    {
      return data
    }
    return nil
  }

  private func popoverTile(icon: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(spacing: 6) {
        Image(systemName: icon)
          .font(.title3)
          .frame(width: 54, height: 54)
          .background(active ? Color.white : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .foregroundStyle(active ? Color.black : Color.white)
        Text(title)
          .font(.caption2)
          .foregroundStyle(.primary)
      }
    }
    .buttonStyle(.plain)
  }

  // MARK: - Lock Screen Overlay

  private var lockScreenOverlay: some View {
    ZStack {
      Color.black.opacity(0.75).ignoresSafeArea()
      VStack(spacing: 16) {
        Image(systemName: "lock.fill")
          .font(.system(size: 40))
          .foregroundStyle(.white)
        Text("「\(session.lockedUser?.computerName ?? session.mac.displayName)」已锁屏")
          .font(.headline)
        SecureField("输入 Mac 登录密码解锁", text: $unlockPassword)
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 260)
        if let err = session.unlockError {
          Text(err).font(.caption).foregroundStyle(.orange)
        }
        Button("解锁") {
          session.unlockScreen(password: unlockPassword)
          unlockPassword = ""
        }
        .buttonStyle(.borderedProminent)
        .disabled(unlockPassword.isEmpty)
      }
      .padding(24)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
  }
}
