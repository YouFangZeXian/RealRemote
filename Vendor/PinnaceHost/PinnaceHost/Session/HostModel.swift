import AppKit
import ApplicationServices
import Foundation
import IOKit.pwr_mgt
import Observation
import OSLog
import PinnaceHostKit
import PinnaceProtocol

private let log = Logger.host("AppLauncher")
/// Session ends and how long giving the Mac back takes, at notice level so they're kept on disk:
/// `log show --last 1h --predicate 'category == "Session" OR category == "AppLauncher"'`.
private let sessionLog = Logger.host("Session")

enum StageDisplayMode: String {
  case secondaryScreen = "secondary_screen"
  case privacyBlackout = "privacy_blackout"
}

/// Per-client remote stage: owns an isolated `VirtualDisplay`, its own `StageWindows`, `FrontAppFeed`, and pointer state.
@MainActor
private final class ClientStage {
  let id: UUID
  let key: String
  let name: String
  var role: SessionRole
  var hasControl: Bool
  var displayMode: StageDisplayMode
  var stage: VirtualDisplay
  let pointer = StagePointer()
  var windows: StageWindows!
  var frontApp: FrontAppFeed!
  var currentAppPID: pid_t?
  var pendingResize: DisplaySize?
  var isResizingStage = false

  init(
    id: UUID,
    key: String,
    name: String,
    role: SessionRole,
    hasControl: Bool,
    displayMode: StageDisplayMode,
    stage: VirtualDisplay
  ) {
    self.id = id
    self.key = key
    self.name = name
    self.role = role
    self.hasControl = hasControl
    self.displayMode = displayMode
    self.stage = stage
  }
}

/// Runs the relay and independent per-client virtual display stages so multiple devices (e.g. iPad + iPhone) can
/// view and control separate Mac apps simultaneously at their own resolutions, while optionally keeping the Mac's
/// physical screen unblacked.
@Observable
final class HostModel {
  /// Which phones may connect; nil when this Mac's key can't be read or made.
  let trust: DeviceTrust?
  private(set) var relayPort: UInt16?
  private(set) var relayFailure: RelayFailure?
  private(set) var activeSessionCount = 0
  /// Displays ColorSync keeps that aren't connected, once there are enough to make apps hang coming forward; else 0.
  private(set) var disconnectedDisplays = 0
  /// Whether to cover physical Mac screens with black privacy windows during active sessions (defaults to `false` so
  /// the Mac desktop stays visible).
  var privacyBlackoutEnabled: Bool = UserDefaults.standard.bool(forKey: "privacyBlackoutEnabled") {
    didSet {
      UserDefaults.standard.set(privacyBlackoutEnabled, forKey: "privacyBlackoutEnabled")
      applyPrivacyScreen()
    }
  }

  private let launcher = AppLauncher()
  private let surfaces = SurfaceHub()
  private let privacyScreen = PrivacyScreen()
  private var keys = KeyInjector()
  /// Independent active desktop stages keyed by session UUID.
  private var stages: [UUID: ClientStage] = [:]
  /// Preferred display mode sent by a client in `admitted` phase before `beginSession`.
  private var pendingDisplayModes: [UUID: StageDisplayMode] = [:]
  /// Sessions currently creating their virtual display, which leave the set if cancelled mid-creation.
  private var startingSessions: Set<UUID> = []
  /// Serializes `VirtualDisplay` creation so two simultaneous connections never race on `CGVirtualDisplay` serials.
  private var displayCreationTask: Task<Void, Never>?
  /// Most recently interacted stage (used to route unfocused workspace notifications cleanly).
  private var activeInputStageID: UUID?
  /// Last stage that drove the shared Mac pointer buttons.
  private var activePointerStageID: UUID?
  /// Last stage that injected keyboard events into macOS.
  private var activeKeyboardStageID: UUID?
  /// An unused virtual display kept briefly for fast reconnect when only 0 stages remain.
  private var spareDisplay: VirtualDisplay?
  private var spareRelease: Task<Void, Never>?
  /// Where the Mac's pointer was when the first session began, for it to go back to when the last one ends.
  private var pointerHome: CGPoint?
  /// Whether the screen was locked when the first session began, so it is locked again when the last one ends.
  private var relocks = false
  /// Keeps the Mac's displays awake while any client is connected.
  private var displayAwake: IOPMAssertionID = 0
  /// Keeps the Mac off its input methods while any phone is connected.
  @ObservationIgnored private var keyboardLayout: KeyboardLayoutHold?
  @ObservationIgnored private var dock: DockHold?
  @ObservationIgnored private var focusWatcher: FocusWatcher?
  private var relayServer: RelayServer?
  @ObservationIgnored private var afarResponder: AfarResponder?
  @ObservationIgnored private(set) var cloudKitChannel: CloudKitSignalChannel?
  @ObservationIgnored private(set) var tailscale: TailscaleAccess?
  @ObservationIgnored private(set) var remote: RemoteAccess?
  @ObservationIgnored let camera = CameraExtension()

  init() {
    trust = DeviceIdentity.load(tag: (Bundle.main.bundleIdentifier ?? "RealRemoteHost") + ".identity")
      .map(DeviceTrust.init(identity:))
    Task.detached(priority: .utility) { TouchBarSymbols.prepare() }
    relayFailure = trust == nil ? .keyUnavailable : nil
    if let trust {
      startRelay(trust: trust)
      tailscale = TailscaleAccess { [weak self] node in
        self?.relayServer?.setTailnet(node)
      }
      let responder = AfarResponder { [weak self] agent, ufrag, pwd in
        try await self?.relayServer?.answer(agent, remoteUfrag: ufrag, remotePwd: pwd)
      }
      afarResponder = responder
      if let container = trust.containerIdentifier {
        cloudKitChannel = CloudKitSignalChannel(
          containerIdentifier: container,
          deviceKey: trust.identity.key,
          hasSessions: { [weak self] in (self?.activeSessionCount ?? 0) > 0 },
          responder: responder
        )
      }
      remote = RemoteAccess(
        deviceKey: trust.identity.key,
        hasSessions: { [weak self] in (self?.activeSessionCount ?? 0) > 0 },
        responder: responder
      )
    }
    Task {
      let count = await Task.detached(priority: .utility) { VirtualDisplay.disconnectedColorSyncDisplays() }.value
      guard count > 16 else { return log.notice("ColorSync keeps \(count) disconnected displays") }
      log.error("ColorSync keeps \(count) disconnected displays; apps coming forward will hang for seconds")
      disconnectedDisplays = count
    }
    Task {
      for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification) {
        applyPrivacyScreen()
      }
    }
    Task {
      for await _ in DistributedNotificationCenter.default().notifications(named: ScreenLock.didLock) {
        relayServer?.broadcast(.screenLocked(user: await LocalMac.user()))
      }
    }
    Task {
      for await _ in DistributedNotificationCenter.default().notifications(named: ScreenLock.didUnlock) {
        relayServer?.broadcast(.screenUnlocked)
      }
    }
    [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification].forEach { name in
      Task {
        for await _ in NSWorkspace.shared.notificationCenter.notifications(named: name) {
          guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { continue }
          for stage in targetStages(forAppPID: app.processIdentifier) {
            await stage.frontApp.sync(app: app)
            for other in stages.values where other.id != stage.id && other.role == .observe && other.currentAppPID == nil && other.displayMode == .privacyBlackout {
              await other.frontApp.sync(app: app)
            }
          }
        }
      }
    }
    focusWatcher = FocusWatcher { [weak self] event in
      guard let self else { return }
      let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
      let targets = targetStages(forAppPID: frontPID)
      switch event {
      case .window:
        for stage in targets {
          if stage.displayMode == .privacyBlackout || stage.windows.owns(pid: frontPID) {
            Task { await stage.windows.focusChanged() }
          }
          stage.frontApp.scheduleTouchBarSync(delay: .milliseconds(120), capturePreview: true)
        }
      case .title:
        for stage in targets {
          stage.frontApp.scheduleTouchBarSync(delay: .milliseconds(300), capturePreview: true)
        }
      case .focus:
        for stage in targets {
          stage.frontApp.followFocus()
          stage.frontApp.scheduleTouchBarSync(delay: .milliseconds(90))
        }
      case .uiChanged:
        for stage in targets {
          stage.windows.scheduleControlsSync()
          stage.frontApp.scheduleTouchBarSync(delay: .milliseconds(90))
        }
      case .text(let element):
        for stage in targets {
          stage.frontApp.textChanged(in: element)
        }
      }
    }
    HostAppDelegate.beforeQuit = { [weak self] in
      guard let self else { return }
      for id in Array(stages.keys) { await endSession(id: id) }
    }
  }

  /// Returns the stages that own `pid`, or falls back to `activeInputStageID` ONLY for privacy-blackout stages.
  /// Secondary-screen stages never react to unrelated apps activated on the Mac's physical display.
  private func targetStages(forAppPID pid: pid_t) -> [ClientStage] {
    if pid != 0 {
      let matching = stages.values.filter { $0.windows.owns(pid: pid) }
      if !matching.isEmpty { return matching }
    }
    if let activeID = activeInputStageID, let stage = stages[activeID], stage.displayMode == .privacyBlackout {
      return [stage]
    }
    return stages.values.first(where: { $0.displayMode == .privacyBlackout }).map { [$0] } ?? []
  }

  /// Ensures `focusChanged()` on `stageID` never pulls a window or app already owned by another active client stage.
  private func canStage(_ stageID: UUID, followApp pid: pid_t, windowID: CGWindowID) -> Bool {
    if windowID != 0, stages.values.contains(where: { $0.id != stageID && $0.windows.owns(windowID: windowID) }) {
      return false
    }
    if stages.values.contains(where: { $0.id != stageID && $0.windows.owns(pid: pid) }) {
      return false
    }
    return true
  }

  /// Creates an independent `VirtualDisplay` stage for session `id` so multiple clients never overwrite each other's
  /// apps, window sizes, or aspect ratios.
  func beginSession(id: UUID, options: SessionOptions, role: SessionRole, key: String) async throws -> RelayServer.SessionStart {
    guard CGPreflightScreenCaptureAccess() else { throw HostFailure.screenRecording }
    spareRelease?.cancel()
    var activity: IOPMAssertionID = 0
    IOPMAssertionDeclareUserActivity("RealRemote" as CFString, kIOPMUserActiveLocal, &activity)
    if displayAwake == 0 {
      IOPMAssertionCreateWithName(
        kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
        "RealRemote" as CFString, &displayAwake
      )
    }
    startingSessions.insert(id)
    defer { startingSessions.remove(id) }

    // Serialize display creation so concurrent sessions pick distinct `CGVirtualDisplay` serials cleanly.
    while let running = displayCreationTask {
      await running.value
    }
    let display: VirtualDisplay?
    let task = Task<VirtualDisplay?, Never> { [weak self] in
      guard let self else { return nil }
      if stages.isEmpty, let spare = spareDisplay, spare.highDynamicRange == options.hdr {
        self.spareDisplay = nil
        await spare.resize(to: options.display)
        return spare
      }
      spareDisplay = nil
      if let made = await VirtualDisplay(options.display, highDynamicRange: options.hdr) {
        return made
      }
      // If all 4 serials were saturated by a lingering display, clear any spare and retry once.
      spareDisplay = nil
      return await VirtualDisplay(options.display, highDynamicRange: options.hdr)
    }
    let waitTask = Task { _ = await task.value }
    displayCreationTask = waitTask
    display = await task.value
    displayCreationTask = nil

    guard let virtualDisplay = display else { throw HostFailure.virtualDisplay }
    guard startingSessions.contains(id) else {
      if stages.isEmpty && startingSessions.isEmpty {
        keepSpare(virtualDisplay)
        applyPrivacyScreen()
      }
      throw CancellationError()
    }

    if stages.isEmpty {
      pointerHome = CGEvent(source: nil)?.location
      relocks = ScreenLock.isLocked
    }

    // Snapshot any existing stage window to hand off if this client explicitly chose "Takeover" (`role == .control`).
    let takeoverSource: (stage: ClientStage, placement: WindowPlacement)? =
      if role == .control,
         let existing = activeInputStageID.flatMap({ stages[$0] }) ?? stages.values.first(where: { $0.windows.activePlacement != nil }),
         let placement = existing.windows.activePlacement
      {
        (existing, placement)
      } else {
        nil
      }

    let unnamed = String(localized: .Session.anotherDevice)
    let clientName = trust?.displayName(for: key, fallback: unnamed) ?? unnamed
    let initialMode = pendingDisplayModes.removeValue(forKey: id)
      ?? (privacyBlackoutEnabled ? .privacyBlackout : .secondaryScreen)
    // Both `.control` (taking over) and `.observe` (assist on its own independent screen) own control of their own stage!
    let cs = ClientStage(
      id: id,
      key: key,
      name: clientName,
      role: role,
      hasControl: true,
      displayMode: initialMode,
      stage: virtualDisplay
    )
    cs.windows = StageWindows(
      stage: { [weak cs] in cs?.stage },
      tellController: { [weak self, weak cs] response in
        guard let self, let cs, cs.hasControl else { return }
        relayServer?.send(response, to: cs.id)
      },
      onDisplayChanged: { [weak self, weak cs] in
        guard let self, let cs else { return }
        relayServer?.areaChanged(to: cs.stage.areaSize, for: cs.id)
        if cs.displayMode == .privacyBlackout || cs.windows.activePlacement != nil {
          cs.frontApp.followFocus()
        }
      },
      onPlaced: { [weak self, weak cs] placed in
        guard let self, let cs else { return }
        cs.currentAppPID = placed.processIdentifier
        for other in stages.values where other.id != cs.id && placed.windowID != 0 {
          other.windows.detachWindow(placed.windowID, notifyClosed: true)
        }
        cs.frontApp.followFocus()
        if let app = NSRunningApplication(processIdentifier: placed.processIdentifier) {
          Task { await cs.frontApp.sync(app: app) }
          for other in stages.values where other.id != cs.id && other.role == .observe && other.currentAppPID == nil && other.displayMode == .privacyBlackout {
            Task { await other.frontApp.sync(app: app) }
          }
        }
      },
      canFollowApp: { [weak self] pid, windowID in
        self?.canStage(id, followApp: pid, windowID: windowID) ?? false
      }
    )
    cs.windows.isolatePinnedApp = (initialMode == .secondaryScreen)
    cs.windows.stageWillBeMade()
    cs.frontApp = FrontAppFeed(
      stageArea: { [weak cs] in cs?.stage.area },
      hasSessions: { [weak self] in self?.stages[id] != nil },
      preferredPID: { [weak self, weak cs] in
        guard let cs else { return nil }
        if let pid = cs.currentAppPID { return pid }
        if cs.role == .observe {
          return self?.stages.values.first(where: { $0.id != cs.id && $0.currentAppPID != nil })?.currentAppPID
        }
        return nil
      },
      broadcast: Reply(
        control: { [weak self] response in MainActor.assumeIsolated { self?.relayServer?.send(response, to: id) } },
        blob: { [weak self] blob in MainActor.assumeIsolated { self?.relayServer?.send(blob, to: id) } }
      ),
      tellController: { [weak self, weak cs] response in
        guard let self, let cs, cs.hasControl else { return }
        relayServer?.send(response, to: cs.id)
      }
    )

    stages[id] = cs
    activeSessionCount = stages.count
    activeInputStageID = id
    applyPrivacyScreen()

    if let takeoverSource {
      let handoff = takeoverSource.placement
      takeoverSource.stage.windows.detachWindow(handoff.windowID, notifyClosed: true)
      Task { @MainActor [weak self, weak cs] in
        try? await Task.sleep(for: .milliseconds(80))
        guard let self, let cs, stages[cs.id] != nil else { return }
        await cs.windows.show(window: handoff.windowID, of: handoff.processIdentifier) { response in
          self.relayServer?.send(response, to: cs.id)
        }
      }
    }

    return RelayServer.SessionStart(
      displayID: cs.stage.id, menuBarHeight: cs.stage.menuBarHeight, display: cs.stage.viewport,
      areaSize: cs.stage.areaSize, highDynamicRange: cs.stage.highDynamicRange,
      controller: .you, showsWindow: cs.windows.showsWindow,
      closeButton: cs.windows.closeButton
    )
  }

  private func takeControl(for id: UUID) {
    guard let cs = stages[id] else { return }
    cs.hasControl = true
    activeInputStageID = id
    relayServer?.send(.controller(controller: .you, showsWindow: cs.windows.showsWindow), to: id)
    if let closeButton = cs.windows.closeButton {
      relayServer?.send(.closeButton(rect: closeButton), to: id)
    }
    cs.frontApp.followFocus()
  }

  func resize(session id: UUID, to geometry: DisplaySize) async {
    guard let cs = stages[id] else { return }
    cs.pendingResize = geometry
    guard !cs.isResizingStage else { return }
    cs.isResizingStage = true
    defer { cs.isResizingStage = false }
    while let target = cs.pendingResize, stages[id] != nil {
      cs.pendingResize = nil
      cs.windows.stageWillResize()
      await cs.stage.resize(to: target)
      guard cs.pendingResize == nil else { continue }
      await cs.windows.stageResized()
      relayServer?.displayResized(to: cs.stage.viewport, areaSize: cs.stage.areaSize, for: id)
      cs.frontApp.followFocus()
    }
  }

  /// Ends session `id`, restores only that client's windows back to physical Mac displays, and tears down its
  /// virtual display without disturbing other connected clients.
  func endSession(id: UUID) async {
    await surfaces.endSession(id)
    pendingDisplayModes.removeValue(forKey: id)
    guard let cs = stages.removeValue(forKey: id) else {
      startingSessions.remove(id)
      return
    }
    activeSessionCount = stages.count
    cs.pointer.releaseButtons()
    if activeKeyboardStageID == id {
      keys.releaseModifiers()
      activeKeyboardStageID = nil
    }
    if activePointerStageID == id { activePointerStageID = nil }
    if activeInputStageID == id { activeInputStageID = stages.keys.first }

    let start = ContinuousClock.now
    let bounds = CGDisplayBounds(cs.stage.id)
    let isLast = stages.isEmpty
    if isLast && relocks && !ScreenLock.isLocked { ScreenLock.lock() }
    cs.windows.stageClosed()
    if isLast {
      keepSpare(cs.stage)
    } else {
      // Tear down the secondary virtual display when other stages stay active to free serial slots immediately.
      if let ptrHome = pointerHome, let loc = CGEvent(source: nil)?.location, bounds.contains(loc) {
        cs.pointer.move(to: ptrHome)
      }
    }
    applyPrivacyScreen()
    if isLast {
      if let pointerHome, let location = CGEvent(source: nil)?.location, bounds.contains(location) {
        cs.pointer.move(to: pointerHome)
      }
      pointerHome = nil
    }
    sessionLog.notice("Session \(id.uuidString, privacy: .public) ended; remaining stages=\(self.stages.count) in \(ContinuousClock.now - start, privacy: .public)")
    let restored = await cs.windows.restoreAll(offStage: bounds)
    if restored > 0 {
      sessionLog.notice("Session \(id.uuidString, privacy: .public) restored \(restored) windows in \(ContinuousClock.now - start, privacy: .public)")
    }
  }

  private func keepSpare(_ display: VirtualDisplay) {
    spareDisplay = display
    spareRelease?.cancel()
    spareRelease = Task {
      try? await Task.sleep(for: Self.spareTime)
      guard !Task.isCancelled else { return }
      spareDisplay = nil
      guard stages.isEmpty else { return }
      IOPMAssertionRelease(displayAwake)
      displayAwake = 0
    }
  }

  private static let spareTime = Duration.seconds(5)

  /// Covers physical Mac displays ONLY when privacy blackout is active (no active stage opted into secondary-screen mode,
  /// or privacy blackout explicitly requested). In secondary-screen mode, physical Mac screen, Dock, and IME remain free.
  private func applyPrivacyScreen() {
    guard !stages.isEmpty else {
      privacyScreen.uncover()
      keyboardLayout?.release()
      keyboardLayout = nil
      dock?.release()
      dock = nil
      return
    }
    let hasSecondaryScreen = stages.values.contains { $0.displayMode == .secondaryScreen }
    let hasPrivacyRequest = stages.values.contains { $0.displayMode == .privacyBlackout }
    let shouldBlackout = !hasSecondaryScreen && (privacyBlackoutEnabled || hasPrivacyRequest)

    if shouldBlackout {
      var keeping = Set(stages.values.map(\.stage.id))
      if let spareID = spareDisplay?.id { keeping.insert(spareID) }
      privacyScreen.cover(keeping: keeping)
      if keyboardLayout == nil { keyboardLayout = KeyboardLayoutHold() }
      if dock == nil { dock = DockHold() }
    } else {
      privacyScreen.uncover()
      keyboardLayout?.release()
      keyboardLayout = nil
      dock?.release()
      dock = nil
    }
  }

  private func applyClientDisplayMode(_ mode: StageDisplayMode, for id: UUID) {
    pendingDisplayModes[id] = mode
    if let cs = stages[id] {
      cs.displayMode = mode
      cs.windows.isolatePinnedApp = (mode == .secondaryScreen)
      if mode == .privacyBlackout {
        activeInputStageID = id
      }
    }
    let desiredBlackout = (mode == .privacyBlackout)
    if privacyBlackoutEnabled != desiredBlackout {
      privacyBlackoutEnabled = desiredBlackout
    } else {
      applyPrivacyScreen()
    }
  }

  /// Answers the phone's requests once its session is ready.
  func handleControl(_ request: ControlRequest, from id: UUID, reply: Reply) async {
    let cs = stages[id]
    switch request {
    case .leaveTextInput, .openApp, .showWindow, .closeWindow, .pressMenuItem, .pressTouchBarItem, .setTouchBarValue,
      .fetchDockMenu, .pressDockMenuItem:
      guard let cs, cs.hasControl else { return }
    case .unlock:
      guard stages[id]?.hasControl == true else { return }
    case .performSurfaceAction:
      if case .performSurfaceAction(let provider, _, _) = request, provider == "__realremote.displayMode" {
        break
      }
      if cs != nil { guard cs?.hasControl == true else { return } }
    case .takeControl:
      return takeControl(for: id)
    default:
      break
    }
    switch request {
    case .fetchLauncher(let cachedIcons):
      let start = ContinuousClock.now
      let contents = await launcher.contents()
      reply(.launcher(contents: contents))
      log.notice("Launcher listed \(contents.windows.count) windows, \(contents.apps.count) apps in \(ContinuousClock.now - start, privacy: .public)")
      var seen = Set(cachedIcons)
      let paths = contents.windows.compactMap(\.appPath) + contents.dock.map(\.path) + contents.apps.map(\.path)
      let missing = paths.filter { seen.insert($0).inserted }
      await launcher.icons(missing) { reply.blob(.appIcon(path: $0, png: $1)) }
      log.notice("Launcher sent \(missing.count) icons by \(ContinuousClock.now - start, privacy: .public)")
      await launcher.thumbnails(contents.windows.map(\.id)) { reply.blob(.windowThumbnail(id: $0, jpeg: $1)) }
      log.notice("Launcher sent window previews by \(ContinuousClock.now - start, privacy: .public)")
    case .leaveTextInput:
      await cs?.frontApp.leaveTextInput()
    case .openApp(let path):
      activeInputStageID = id
      await cs?.windows.open(appAt: path, reply: reply.control)
    case .showWindow(let windowID):
      activeInputStageID = id
      await cs?.windows.show(window: windowID, reply: reply.control)
    case .closeWindow(let windowID):
      do throws(LaunchError) {
        guard let windowID else {
          return try await cs?.windows.closeActiveWindow() ?? ()
        }
        guard try await launcher.close(window: windowID) else {
          return reply(.closeFailed(failure: .stillOpen))
        }
        reply(.launcher(contents: await launcher.contents()))
      } catch {
        reply(.closeFailed(failure: Failure(error)))
      }
    case .unlock(let password):
      guard let key = cs?.key, let isRight = await trust?.unlockPassword(password, isRightFrom: key) else {
        return reply(.unlockFailed(reason: .tooManyAttempts))
      }
      guard isRight else { return reply(.unlockFailed(reason: .wrongPassword)) }
      guard await ScreenLock.unlock(typing: password) else { return }
      reply(.screenUnlocked)
    case .fetchDockMenu(let path):
      do throws(MenuBarError) {
        reply(.dockMenu(path: path, items: try await DockMenuReader().items(ofAppAt: path)))
      } catch {
        reply(.menuFailed(failure: Failure(error)))
      }
    case .pressDockMenuItem(let path, let item):
      activeInputStageID = id
      await cs?.windows.pressDockMenuItem(item, ofAppAt: path, reply: reply.control)
    case .fetchTouchBar:
      await cs?.frontApp.fetchTouchBar(reply: reply)
    case .pressTouchBarItem(let processIdentifier, let path):
      await cs?.frontApp.pressTouchBarItem(at: path, in: processIdentifier, reply: reply)
    case .setTouchBarValue(let processIdentifier, let path, let value):
      await cs?.frontApp.setTouchBarValue(value, at: path, in: processIdentifier, reply: reply)
    case .fetchSurfaceThreads(let provider):
      let threads = await surfaces.threads(provider: provider)
      reply(.surfaceThreads(threads: threads))
      let iconPaths = Array(Set(threads.compactMap(\.appPath)))
      if !iconPaths.isEmpty {
        await launcher.icons(iconPaths) { reply.blob(.appIcon(path: $0, png: $1)) }
      }
    case .watchSurfaceThread(let provider, let threadID, let cursor):
      await surfaces.watch(
        sessionID: id, provider: provider, id: threadID, cursor: cursor,
        send: reply.control,
        broadcastThreads: { [weak self] threads in
          Task { @MainActor [weak self] in self?.relayServer?.broadcastAdmitted(.surfaceThreads(threads: threads)) }
        }
      )
    case .unwatchSurfaceThread(let provider, let threadID):
      await surfaces.unwatch(sessionID: id, provider: provider, id: threadID)
    case .performSurfaceAction(let provider, let threadID, let action):
      if provider == "__realremote.displayMode" {
        if case .send(let modeRaw) = action, let mode = StageDisplayMode(rawValue: modeRaw) {
          applyClientDisplayMode(mode, for: id)
        }
        return
      }
      guard !ScreenLock.isLocked else {
        return reply(.surfaceActionFailed(failure: .screenLocked))
      }
      do {
        try await surfaces.perform(action, provider: provider, id: threadID)
        reply(.surfaceThreads(threads: await surfaces.threads()))
      } catch {
        reply(.surfaceActionFailed(failure: Failure(error)))
      }
    default:
      guard let response = await cs?.frontApp.menuResponse(to: request) else { return }
      reply(response)
    }
  }

  /// Ensures macOS keyboard focus is on `cs`'s active window before injecting keystrokes from that client.
  private func prepareKeyboardTarget(for cs: ClientStage) {
    if activeKeyboardStageID != cs.id {
      keys.releaseModifiers()
      activeKeyboardStageID = cs.id
    }
    guard let placement = cs.windows.activePlacement else { return }
    AppLauncher.focusWindow(placement.windowID, of: placement.processIdentifier)
  }

  /// Applies the client's input directly to its own virtual stage coordinates, keeping multiple clients isolated.
  func handleInput(_ input: RelayInput, from id: UUID) {
    guard let cs = stages[id], cs.hasControl else { return }
    switch input {
    case .event(.pointer(let x, let y, let buttons)):
      if buttons != 0 {
        activeInputStageID = id
        if let prev = activePointerStageID, prev != id {
          stages[prev]?.pointer.releaseButtons()
        }
        activePointerStageID = id
      }
      cs.pointer.move(x: x, y: y, buttons: buttons, in: cs.stage.area, avoiding: cs.windows.titleBarButtons)
    case .event(.scroll(let x, let y, let dx, let dy, let phase)):
      if phase == .began { activeInputStageID = id }
      cs.pointer.scroll(x: x, y: y, dx: dx, dy: dy, phase: phase, on: cs.stage)
    case .event(.magnify(let x, let y, let amount, let phase)):
      if phase == .began { activeInputStageID = id }
      cs.pointer.magnify(x: x, y: y, amount: amount, phase: phase, in: cs.stage.area)
    case .event(.key(let keysym, let down)):
      activeInputStageID = id
      prepareKeyboardTarget(for: cs)
      keys.key(keysym, down: down)
    case .text(let text):
      activeInputStageID = id
      prepareKeyboardTarget(for: cs)
      keys.type(text)
    }
  }

  private func startRelay(trust: DeviceTrust) {
    // A relay that can't start says why through onStateChange.
    let server = RelayServer(
      trust: trust,
      capabilities: { [weak self] key in
        let operating = self?.stages.values.first(where: { $0.key != key && $0.hasControl })
        let installed = await self?.surfaces.installedProviders() ?? []
        return HostInfo(
          computerName: LocalMac.name, platform: .macos,
          features: [.launcher, .menuBar, .touchBar, .textInput, .unlock, .audio, .camera, .surfaces],
          controller: operating?.name,
          locked: ScreenLock.isLocked ? await LocalMac.user() : nil,
          surfaceProviders: installed.isEmpty ? nil : installed
        )
      },
      onBeginSession: { [weak self] id, options, role, key in
        guard let self else { throw CancellationError() }
        return try await self.beginSession(id: id, options: options, role: role, key: key)
      },
      onResize: { [weak self] id, geometry in await self?.resize(session: id, to: geometry) },
      onEndSession: { [weak self] id in await self?.endSession(id: id) },
      onInput: { [weak self] id, input in self?.handleInput(input, from: id) },
      onControl: { [weak self] id, request, reply in await self?.handleControl(request, from: id, reply: reply) },
      onStateChange: { [weak self] port, failure in
        self?.relayPort = port
        self?.relayFailure = failure
      }
    )
    relayServer = server
    server.start()
  }
}

/// Why a session couldn't begin, sent to the phone as a `Failure` case.
nonisolated enum HostFailure: Error, CustomStringConvertible {
  case screenRecording
  case virtualDisplay

  var failure: Failure {
    switch self {
    case .screenRecording: .screenRecording
    case .virtualDisplay: .virtualDisplay
    }
  }

  var message: LocalizedStringResource { failure.message }

  var description: String {
    switch self {
    case .screenRecording: "Pinnace Host lacks the Screen & System Audio Recording permission"
    case .virtualDisplay: "Couldn't make the session's virtual display"
    }
  }
}
