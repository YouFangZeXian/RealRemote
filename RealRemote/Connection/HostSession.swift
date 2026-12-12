import CoreGraphics
import Foundation
import Observation
import os
import PinnaceCore
import PinnaceProtocol
import UIKit

private nonisolated let sessionLog = Logger(subsystem: "com.realremote.app", category: "HostSession")

/// Manages a single live encrypted connection to a Mac host:
/// admission/pairing, remote desktop streaming (`beginSession`), AND non-blackout `Surfaces` (Codex) monitoring.
@MainActor
@Observable
final class HostSession {
  enum State: Equatable {
    case connecting
    case pairingRequired
    case awaitingCodeEntry
    case verifyingCode
    case passwordRequired(MacUser)
    case authenticating
    case admitted(HostInfo)
    case awaitingHandoffChoice(HostInfo, controllerName: String)
    case startingSession
    case running(HostInfo)
    case failed(String)
    case closed
  }

  struct AssistExcludedApp: Equatable, Sendable {
    let appName: String
    let appPath: String?

    func matches(appName candidateName: String, appPath candidatePath: String? = nil, fileName: String? = nil) -> Bool {
      if let appPath, !appPath.isEmpty, let candidatePath, !candidatePath.isEmpty,
         appPath.caseInsensitiveCompare(candidatePath) == .orderedSame
      {
        return true
      }
      let target = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !target.isEmpty else { return false }
      if candidateName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target {
        return true
      }
      if let fileName, !fileName.isEmpty,
         fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
      {
        return true
      }
      if let candidatePath, !candidatePath.isEmpty {
        let bundleBase = URL(fileURLWithPath: candidatePath).deletingPathExtension().lastPathComponent.lowercased()
        if bundleBase == target { return true }
      }
      return false
    }
  }

  enum DesiredLaunchMode: Equatable {
    case desktop(role: SessionRole)
    case codexSurfacesOnly
    case previewOnly
  }

  let mac: SavedMac
  let ownKey: String
  private let connection: Connection
  private let settings: AppSettings
  private let traffic: TrafficTracker
  private let savedMacs: SavedMacStore

  private(set) var state: State = .connecting
  private(set) var hostInfo: HostInfo?
  private(set) var controller: Controller = .nobody
  private(set) var showsWindow = true
  private(set) var displaySize: DisplaySize?
  private(set) var streamQuality: StreamQuality?
  private(set) var videoCodec: VideoCodec?
  private(set) var audioCodec: AudioCodec?
  private(set) var isScreenLocked = false
  private(set) var lockedUser: MacUser?
  private(set) var unlockError: String?
  private(set) var pairingError: String?
  private(set) var passwordError: String?
  private(set) var textInputState: TextInputState?
  private(set) var closeButtonRect: CGRect?

  // Multi-device handoff & assist app selection
  var isAssistAppSelectionPending = false
  var hasCompletedInitialLauncher = false
  private(set) var pendingLaunchApp: PinnedApp?
  private(set) var hasBeenAdmitted = false
  private(set) var hasEnteredRunning = false
  private(set) var assistExcludedApp: AssistExcludedApp?
  private(set) var assistPeerControllerName: String?

  // Launcher, Dock, MenuBar, TouchBar
  private(set) var launcherContents: LauncherContents?
  private(set) var windowThumbnails: [UInt32: Data] = [:]
  private(set) var appIcons: [String: Data] = [:]
  private(set) var dockMenu: (path: String, items: [MenuItem])?
  private(set) var menuBar: MenuBar?
  private(set) var openMenus: [Int: [MenuItem]] = [:]
  private(set) var menuError: String?
  private(set) var touchBarPID: Int32?
  private(set) var touchBarItems: [TouchBarItem] = []
  private(set) var touchBarPreviews: [String: Data] = [:]
  private(set) var awaitingWindowApp: String?

  // Surfaces (Codex / Agent structured threads — works in `admitted` phase WITHOUT triggering Mac privacy screen!)
  private(set) var surfaceThreads: [SurfaceThread] = []
  private(set) var surfaceBlocksByThread: [String: [SurfaceBlock]] = [:]
  private(set) var surfaceStatusByThread: [String: SurfaceStatus] = [:]
  private(set) var surfaceCursorByThread: [String: UInt64] = [:]
  private(set) var surfaceError: String?

  // Live transport diagnostics
  private(set) var carrier: Carrier
  private(set) var pathKind: PathKind
  private(set) var rttMs: UInt32 = 0
  private(set) var bottleText: String?
  private(set) var recentTxLog: [String] = []

  var onAdmitted: (() -> Void)?
  var onSessionReady: ((DisplaySize, VideoCodec, AudioCodec) -> Void)?
  var onVideoPacket: ((VideoPacket) -> Void)?
  var onAudioPacket: ((Data) -> Void)?
  var onPreviewReceived: ((Data) -> Void)?
  var onLauncherSynced: ((_ hostKey: String, _ contents: LauncherContents) -> Void)?
  var onAppIconCached: ((_ hostKey: String, _ path: String, _ png: Data) -> Void)?
  var onUnexpectedDisconnect: ((_ reason: String?, _ wasSessionEstablished: Bool) -> Void)?

  @ObservationIgnored private var desiredMode: DesiredLaunchMode
  @ObservationIgnored private var desiredRemoteDisplayMode: RemoteDisplayMode
  @ObservationIgnored private var currentViewport: DisplaySize
  @ObservationIgnored private var pendingViewportResize: DisplaySize?
  @ObservationIgnored private var isConstrainedNetwork: Bool
  @ObservationIgnored private let isReconnect: Bool
  @ObservationIgnored private var closedIntentionally = false
  @ObservationIgnored private var receiveTask: Task<Void, Never>?
  @ObservationIgnored private var telemetryTask: Task<Void, Never>?
  @ObservationIgnored private var sendTask: Task<Void, Never>?
  @ObservationIgnored private var outboundContinuation: AsyncStream<Frame>.Continuation?
  @ObservationIgnored private var rxVideoCount = 0
  @ObservationIgnored private var passkeyAttemptCode: String?
  @ObservationIgnored private var passkeyRound = 0
  @ObservationIgnored private var passkeyNonces: [Int: Data] = [:]
  @ObservationIgnored private var passkeyHostCommits: [Int: Data] = [:]
  @ObservationIgnored private var controlWaiters: [CheckedContinuation<Void, Never>] = []

  // Thread-safe arrival telemetry so UI animations never stall queue-delay measurements
  private nonisolated final class ArrivalMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var windowStart = ContinuousClock.now
    private var bytes: Int64 = 0
    private var minOneWayOffsetUs: Int64?
    private var maxQueueDelayMs: Int64 = 0
    private var maxLinkCapacityBps: Int64?

    func recordVideoArrival(byteCount: Int, sentAtUs: UInt64, tookUs: UInt32) {
      let nowUs = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)
      lock.lock()
      defer { lock.unlock() }
      bytes += Int64(byteCount)
      let rawOffset = nowUs - Int64(truncatingIfNeeded: sentAtUs)
      if let best = minOneWayOffsetUs {
        if rawOffset < best {
          minOneWayOffsetUs = rawOffset
        } else {
          let queueMs = (rawOffset - best) / 1000
          if queueMs > maxQueueDelayMs { maxQueueDelayMs = queueMs }
        }
      } else {
        minOneWayOffsetUs = rawOffset
      }
      if tookUs > 0 && byteCount >= 16_384 {
        let bps = Int64(byteCount) * 8_000_000 / Int64(tookUs)
        if let prev = maxLinkCapacityBps {
          maxLinkCapacityBps = max(prev, bps)
        } else {
          maxLinkCapacityBps = bps
        }
      }
    }

    func flushReport() -> ReceiverReport {
      lock.lock()
      defer { lock.unlock() }
      let elapsedMs = max(1, Int64((ContinuousClock.now - windowStart) / .milliseconds(1)))
      let report = ReceiverReport(
        bytes: Int(bytes),
        milliseconds: Int(elapsedMs),
        queueDelay: Int(maxQueueDelayMs),
        capacity: maxLinkCapacityBps.map { Int($0) }
      )
      windowStart = .now
      bytes = 0
      maxQueueDelayMs = 0
      maxLinkCapacityBps = nil
      return report
    }
  }

  @ObservationIgnored private let arrivalMetrics = ArrivalMetrics()

  init(
    mac: SavedMac,
    ownKey: String,
    connection: Connection,
    viewport: DisplaySize,
    isConstrainedNetwork: Bool,
    desiredMode: DesiredLaunchMode,
    settings: AppSettings,
    traffic: TrafficTracker,
    savedMacs: SavedMacStore,
    isReconnect: Bool = false,
    initialLaunchApp: PinnedApp? = nil
  ) {
    self.mac = mac
    self.ownKey = ownKey
    self.connection = connection
    self.currentViewport = viewport
    self.isConstrainedNetwork = isConstrainedNetwork
    self.desiredMode = desiredMode
    self.desiredRemoteDisplayMode = settings.remoteDisplayMode
    self.settings = settings
    self.traffic = traffic
    self.savedMacs = savedMacs
    self.isReconnect = isReconnect
    self.pendingLaunchApp = initialLaunchApp
    if initialLaunchApp != nil {
      self.hasCompletedInitialLauncher = true
    }
    self.carrier = connection.carrier()
    self.pathKind = connection.pathKind()
    self.rttMs = connection.rttMs()
  }

  func prepopulateCachedIcons(_ icons: [String: Data]) {
    guard !icons.isEmpty else { return }
    for (path, png) in icons where appIcons[path] == nil {
      appIcons[path] = png
    }
  }

  func adoptPreservedState(from previous: HostSession) {
    hasCompletedInitialLauncher = previous.hasCompletedInitialLauncher
    if pendingLaunchApp == nil {
      pendingLaunchApp = previous.pendingLaunchApp
    }
    if !previous.appIcons.isEmpty {
      appIcons = previous.appIcons
    }
    if launcherContents == nil {
      launcherContents = previous.launcherContents
    }
  }

  func start() {
    guard receiveTask == nil else { return }
    let (stream, continuation) = AsyncStream<Frame>.makeStream()
    outboundContinuation = continuation
    let conn = connection
    sendTask = Task.detached(priority: .userInitiated) {
      for await frame in stream {
        if Task.isCancelled { break }
        do {
          try await conn.send(frame: frame)
        } catch {
          sessionLog.error("TX error on ch=\(String(describing: frame.channel), privacy: .public) len=\(frame.payload.count): \(error.localizedDescription, privacy: .public)")
        }
      }
    }
    receiveTask = Task { [weak self] in
      await self?.runReceiveLoop()
    }
    telemetryTask = Task { [weak self] in
      await self?.runTelemetryLoop()
    }
  }

  func close() {
    closedIntentionally = true
    onUnexpectedDisconnect = nil
    resumeControlWaiters()
    outboundContinuation?.finish()
    outboundContinuation = nil
    sendTask?.cancel()
    sendTask = nil
    receiveTask?.cancel()
    receiveTask = nil
    telemetryTask?.cancel()
    telemetryTask = nil
    connection.close()
    if state != .closed {
      state = .closed
    }
  }

  // MARK: - Pairing & Authentication

  func beginPairing() {
    pairingError = nil
    sendControl(.requestCode(client: Self.clientInfo()))
  }

  func submitPairingCode(_ rawCode: String) {
    let digits = rawCode.filter(\.isNumber)
    guard digits.count == 6 else {
      pairingError = "请输入 6 位数字配对码"
      return
    }
    pairingError = nil
    passkeyAttemptCode = digits
    passkeyRound = 0
    passkeyNonces.removeAll()
    passkeyHostCommits.removeAll()
    state = .verifyingCode
    commitPasskeyRound(0)
  }

  func submitPassword(_ password: String, saveToKeychain: Bool = true) {
    passwordError = nil
    state = .authenticating
    if saveToKeychain {
      PasswordVault.save(password, forHostKey: connection.peerKey())
    }
    sendControl(.authenticate(password: password, client: Self.clientInfo()))
  }

  func requestPairingAnyway() {
    pairingError = nil
    sendControl(.requestPairing)
  }

  // MARK: - Session Lifecycle

  func startDesktopSession(viewport: DisplaySize? = nil, role: SessionRole = .control) {
    if let viewport { currentViewport = viewport }
    desiredMode = .desktop(role: role)
    guard case .admitted = state else { return }
    sendBeginSession(role: role)
  }

  func switchToCodexSurfaces() {
    desiredMode = .codexSurfacesOnly
    if let info = hostInfo, info.features.contains(.surfaces) {
      sendControl(.fetchSurfaceThreads(provider: nil))
    }
  }

  func takeControl() {
    sendControl(.takeControl)
  }

  func chooseTakeover() {
    isAssistAppSelectionPending = false
    assistExcludedApp = nil
    assistPeerControllerName = nil
    sendBeginSession(role: .control)
  }

  func chooseAssist(excludedApp: AssistExcludedApp?) {
    isAssistAppSelectionPending = true
    assistExcludedApp = excludedApp
    if case .awaitingHandoffChoice(_, let name) = state {
      assistPeerControllerName = name
    }
    sendBeginSession(role: .observe)
  }

  func cancelAssistSelection() {
    isAssistAppSelectionPending = false
  }

  /// Requests control (`takeControl`) and waits briefly for `.controller(.you, ...)` so subsequent `openApp`/`showWindow`
  /// requests are never dropped by `PinnaceHost` before control transfers.
  func takeControlAndWait(timeoutMs: Int = 500) async {
    if case .you = controller { return }
    takeControl()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      if case .you = controller {
        continuation.resume()
        return
      }
      controlWaiters.append(continuation)
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(timeoutMs))
        self?.resumeControlWaiters()
      }
    }
  }

  private func resumeControlWaiters() {
    guard !controlWaiters.isEmpty else { return }
    let waiters = controlWaiters
    controlWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  private var isLegacyProtocolHost: Bool {
    guard let info = hostInfo else { return false }
    return !info.features.contains(.surfaces)
  }

  private func wireDisplaySize(for viewport: DisplaySize) -> DisplaySize {
    guard isLegacyProtocolHost else { return viewport }
    return DisplaySize(width: viewport.width * 2, height: viewport.height * 2)
  }

  func resizeDisplay(_ size: DisplaySize, force: Bool = false) {
    guard size.width >= 320, size.height >= 320 else { return }
    guard case .running = state else {
      pendingViewportResize = size
      return
    }
    let dw = abs(size.width - currentViewport.width)
    let dh = abs(size.height - currentViewport.height)
    guard force || dw >= 2 || dh >= 2 else { return }
    currentViewport = size
    pendingViewportResize = nil
    sendControl(.resizeDisplay(wireDisplaySize(for: size)))
  }

  func applyPerformanceSettings(isConstrained: Bool) {
    isConstrainedNetwork = isConstrained
    guard case .running = state else { return }
    let preset = settings.performancePreset
    let saver = settings.adaptiveBandwidthSaver
    sendControl(.setMaxBitrate(bitrate: preset.maxBitrate(isConstrainedNetwork: isConstrained, adaptiveSaver: saver)))
    sendControl(.setFitsContent(fits: preset.fitsContent(isConstrainedNetwork: isConstrained, adaptiveSaver: saver)))
  }

  func setAudioEnabled(_ on: Bool) {
    sendControl(.setAudio(on: on))
  }

  func setRemoteDisplayMode(_ mode: RemoteDisplayMode) {
    desiredRemoteDisplayMode = mode
    switch state {
    case .admitted, .startingSession, .running, .awaitingHandoffChoice:
      sendRemoteDisplayMode(mode)
    default:
      break
    }
  }

  private func sendRemoteDisplayMode(_ mode: RemoteDisplayMode) {
    sendControl(.performSurfaceAction(
      provider: "__realremote.displayMode",
      id: nil,
      action: .send(text: mode.rawValue)
    ))
  }

  func requestKeyframe() {
    sendControl(.requestKeyframe)
  }

  func unlockScreen(password: String) {
    unlockError = nil
    PasswordVault.save(password, forHostKey: connection.peerKey())
    sendControl(.unlock(password: password))
  }

  // MARK: - Input & Text

  func sendInput(_ event: InputEvent) {
    guard case .running = state else { return }
    let payload = event.encode()
    traffic.recordTx(payload.count)
    if payload.count == 7 {
      let hex = payload.map { String(format: "%02x", $0) }.joined(separator: " ")
      recordTxEntry("input (\(payload.count)B) [\(hex)]")
      sessionLog.error("Unexpected 7-byte input payload: \(hex, privacy: .public)")
    }
    outboundContinuation?.yield(Frame(channel: .input, payload: payload))
  }

  func sendText(_ text: String) {
    guard !text.isEmpty else { return }
    sendControl(.text(text))
  }

  func leaveTextInput() {
    sendControl(.leaveTextInput)
  }

  // MARK: - Launcher, Dock, Menu Bar, Touch Bar

  func fetchLauncher() {
    sendControl(.fetchLauncher(cachedIcons: Array(appIcons.keys)))
  }

  func openApp(path: String) {
    sendControl(.openApp(path: path))
  }

  func showWindow(id: UInt32, pid: Int32? = nil) {
    if isLegacyProtocolHost,
       let resolvedPID = pid ?? launcherContents?.windows.first(where: { $0.id == id })?.pid
    {
      let payload = Self.encodeLegacyWindowCommand(caseIndex: 21, id: id, pid: resolvedPID)
      sendRawControl(payload: payload, description: "legacyShowWindow(id: \(id), pid: \(resolvedPID))")
      return
    }
    sendControl(.showWindow(id: id))
  }

  func closeWindow(id: UInt32? = nil, pid: Int32? = nil) {
    if isLegacyProtocolHost, let id,
       let resolvedPID = pid ?? launcherContents?.windows.first(where: { $0.id == id })?.pid
    {
      let payload = Self.encodeLegacyWindowCommand(caseIndex: 22, id: id, pid: resolvedPID)
      sendRawControl(payload: payload, description: "legacyCloseWindow(id: \(id), pid: \(resolvedPID))")
      return
    }
    sendControl(.closeWindow(id: id))
  }

  func fetchDockMenu(path: String) {
    sendControl(.fetchDockMenu(path: path))
  }

  func pressDockMenuItem(path: String, itemPath: [Int]) {
    sendControl(.pressDockMenuItem(path: path, item: itemPath))
  }

  func fetchMenuBar() {
    menuError = nil
    sendControl(.fetchMenuBar)
  }

  func fetchMenu(pid: Int32, index: Int) {
    sendControl(.fetchMenu(pid: pid, index: index))
  }

  func pressMenuItem(pid: Int32, path: [Int]) {
    sendControl(.pressMenuItem(pid: pid, path: path))
  }

  func fetchTouchBar() {
    sendControl(.fetchTouchBar)
  }

  func pressTouchBarItem(pid: Int32, path: [Int]) {
    sendControl(.pressTouchBarItem(pid: pid, path: path))
  }

  func setTouchBarValue(pid: Int32, path: [Int], value: Double) {
    sendControl(.setTouchBarValue(pid: pid, path: path, value: value))
  }

  // MARK: - Surfaces (Codex Non-Blackout Companion)

  func fetchSurfaceThreads(provider: String? = nil) {
    surfaceError = nil
    sendControl(.fetchSurfaceThreads(provider: provider))
  }

  func watchSurfaceThread(provider: String, id: String) {
    let cursor = surfaceCursorByThread[id] ?? 0
    sendControl(.watchSurfaceThread(provider: provider, id: id, cursor: cursor))
  }

  func unwatchSurfaceThread(provider: String, id: String) {
    sendControl(.unwatchSurfaceThread(provider: provider, id: id))
  }

  func sendSurfacePrompt(provider: String, threadID: String?, text: String, cwd: String? = nil) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let action: SurfaceAction = threadID == nil ? .create(cwd: cwd, text: trimmed) : .send(text: trimmed)
    sendControl(.performSurfaceAction(provider: provider, id: threadID, action: action))
  }

  func approveSurfaceAction(provider: String, threadID: String, approvalID: String, allow: Bool) {
    sendControl(.performSurfaceAction(
      provider: provider,
      id: threadID,
      action: .approve(approvalId: approvalID, allow: allow)
    ))
  }

  func interruptSurfaceThread(provider: String, threadID: String) {
    sendControl(.performSurfaceAction(provider: provider, id: threadID, action: .interrupt))
  }

  // MARK: - Private Transport Loops

  private func sendBeginSession(role: SessionRole) {
    state = .startingSession
    let preset = settings.performancePreset
    let saver = settings.adaptiveBandwidthSaver
    let opts = SessionOptions(
      display: wireDisplaySize(for: currentViewport),
      maxBitrate: preset.maxBitrate(isConstrainedNetwork: isConstrainedNetwork, adaptiveSaver: saver),
      fullChroma: preset.fullChroma(isConstrainedNetwork: isConstrainedNetwork, adaptiveSaver: saver),
      hdr: Self.deviceSupportsHDR,
      maxFps: preset.maxFps(isConstrainedNetwork: isConstrainedNetwork, adaptiveSaver: saver),
      fitsContent: preset.fitsContent(isConstrainedNetwork: isConstrainedNetwork, adaptiveSaver: saver),
      videoCodecs: [.hevc, .h264],
      audioCodecs: [.aacEld],
      audio: settings.shouldReceiveMacAudio
    )
    sendControl(.beginSession(options: opts, role: role))
  }

  private static var deviceSupportsHDR: Bool {
    let windowScene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first(where: { $0.activationState == .foregroundActive })
      ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    return (windowScene?.screen.potentialEDRHeadroom ?? 1.0) > 1.0
  }

  private func recordTxEntry(_ entry: String) {
    recentTxLog.append(entry)
    if recentTxLog.count > 20 {
      recentTxLog.removeFirst(recentTxLog.count - 20)
    }
  }

  private func sendControl(_ request: ControlRequest) {
    sendRawControl(payload: request.encoded(), description: String(describing: request))
  }

  private func sendRawControl(payload: Data, description: String) {
    let hex = payload.prefix(32).map { String(format: "%02x", $0) }.joined(separator: " ")
    recordTxEntry("ctrl \(payload.count)B \(description) [\(hex)]")
    sessionLog.info("TX control (\(payload.count, privacy: .public) B) \(description, privacy: .public): \(hex, privacy: .public)")
    traffic.recordTx(payload.count)
    outboundContinuation?.yield(Frame(channel: .control, payload: payload))
  }

  private func runReceiveLoop() async {
    let conn = connection
    let metrics = arrivalMetrics
    // Read and timestamp frames off MainActor so UI layout/keyboard animations never inflate queue delay.
    let recvTask = Task.detached(priority: .userInteractive) { [weak self] in
      while !Task.isCancelled {
        do {
          let frame = try await conn.recv()
          if frame.channel == .video, let packet = try? VideoPacket(frame.payload) {
            metrics.recordVideoArrival(byteCount: frame.payload.count, sentAtUs: packet.sentAt, tookUs: frame.tookUs)
            await MainActor.run { [weak self] in
              guard let self else { return }
              self.traffic.recordRx(frame.payload.count)
              self.rxVideoCount += 1
              if self.rxVideoCount <= 3 {
                sessionLog.info("RX video #\(self.rxVideoCount) seq=\(packet.sequence) key=\(packet.keyframe) bytes=\(frame.payload.count)")
              }
              self.onVideoPacket?(packet)
            }
          } else {
            await MainActor.run { [weak self] in
              guard let self else { return }
              self.traffic.recordRx(frame.payload.count)
              self.handleFrame(frame)
            }
          }
        } catch PinnaceError.Closed {
          sessionLog.info("RX closed")
          await MainActor.run { [weak self] in
            guard let self else { return }
            let established = self.hasEnteredRunning || self.hasBeenAdmitted || self.isReconnect
            if case .failed = self.state {
              // Keep existing protocol/session failure reason
            } else {
              self.state = .closed
              if !self.closedIntentionally {
                self.onUnexpectedDisconnect?(nil, established)
              }
            }
          }
          break
        } catch {
          sessionLog.error("RX error: \(error.localizedDescription, privacy: .public)")
          let described = await MainActor.run { [weak self] in self?.describe(error) ?? error.localizedDescription }
          await MainActor.run { [weak self] in
            guard let self else { return }
            let established = self.hasEnteredRunning || self.hasBeenAdmitted || self.isReconnect
            if case .failed = self.state {
              // Keep existing protocol/session failure reason
            } else {
              self.state = .failed(described)
              if !self.closedIntentionally {
                self.onUnexpectedDisconnect?(described, established)
              }
            }
          }
          break
        }
      }
    }
    await recvTask.value
  }

  private func runTelemetryLoop() async {
    while !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { break }
      carrier = connection.carrier()
      pathKind = connection.pathKind()
      rttMs = connection.rttMs()

      guard case .running = state else { continue }
      let report = arrivalMetrics.flushReport()
      let payload = report.encode()
      traffic.recordTx(payload.count)
      outboundContinuation?.yield(Frame(channel: .report, payload: payload))
    }
  }

  private func handleFrame(_ frame: Frame) {
    switch frame.channel {
    case .control:
      if let response = try? ControlResponse.decode(frame.payload) {
        handleControl(response)
      } else if let response = decodeLegacyQualityResponse(frame.payload) {
        handleControl(response)
      } else {
        sessionLog.warning("Unreadable control response (\(frame.payload.count, privacy: .public) B)")
      }
    case .video:
      guard let packet = try? VideoPacket(frame.payload) else {
        sessionLog.error("Failed to decode VideoPacket (\(frame.payload.count) bytes)")
        return
      }
      rxVideoCount += 1
      if rxVideoCount <= 3 {
        sessionLog.info("RX video #\(self.rxVideoCount) seq=\(packet.sequence) key=\(packet.keyframe) bytes=\(frame.payload.count)")
      }
      arrivalMetrics.recordVideoArrival(byteCount: frame.payload.count, sentAtUs: packet.sentAt, tookUs: frame.tookUs)
      onVideoPacket?(packet)
    case .audio:
      onAudioPacket?(frame.payload)
    case .blob:
      guard let blob = try? Blob(frame.payload) else { return }
      handleBlob(blob)
    case .bottle:
      bottleText = String(decoding: frame.payload, as: UTF8.self)
    default:
      break
    }
  }

  private func handleBlob(_ blob: Blob) {
    switch blob {
    case .appIcon(let path, let png):
      appIcons[path] = png
      let resolvedKey = connection.peerKey().isEmpty ? mac.key : connection.peerKey()
      onAppIconCached?(resolvedKey, path, png)
    case .windowThumbnail(let id, let jpeg):
      windowThumbnails[id] = jpeg
    case .preview(let jpeg):
      if !jpeg.isEmpty {
        savedMacs.updatePreview(jpeg, forHostKey: connection.peerKey())
        onPreviewReceived?(jpeg)
      }
    case .touchBarPreview(let title, let jpeg):
      touchBarPreviews[title] = jpeg
    }
  }

  private func handleControl(_ response: ControlResponse) {
    switch response {
    case .hello(let info):
      hasBeenAdmitted = true
      hostInfo = info
      isScreenLocked = info.locked != nil
      lockedUser = info.locked
      // Persist discovered host key + computerName
      var updated = mac
      updated.key = connection.peerKey()
      updated.computerName = info.computerName
      updated.kind = info.platform.deviceKind
      updated.lastConnectedAt = .now
      savedMacs.upsert(updated)

      state = .admitted(info)
      onAdmitted?()
      switch desiredMode {
      case .desktop(let role):
        sendRemoteDisplayMode(desiredRemoteDisplayMode)
        if role == .control,
           let controllerName = info.controller,
           !controllerName.isEmpty,
           !isReconnect,
           controllerName != Self.clientInfo().name
        {
          assistPeerControllerName = controllerName
          state = .awaitingHandoffChoice(info, controllerName: controllerName)
        } else {
          sendBeginSession(role: role)
        }
      case .codexSurfacesOnly:
        if info.features.contains(.surfaces) {
          sendControl(.fetchSurfaceThreads(provider: nil))
        }
      case .previewOnly:
        sendControl(.fetchPreview)
      }

    case .pairingRequired:
      state = .pairingRequired

    case .enterCode:
      state = .awaitingCodeEntry

    case .passkeyCommit(let round, let commitment):
      guard round == passkeyRound, let code = passkeyAttemptCode,
            let nonce = passkeyNonces[round],
            let bit = Passkey.bit(round, of: code)
      else {
        pairingError = "配对状态异常，请重试"
        state = .awaitingCodeEntry
        return
      }
      passkeyHostCommits[round] = commitment
      sendControl(.passkeyReveal(round: round, nonce: nonce))
      // Wait for host reveal (handled below)
      _ = bit

    case .passkeyReveal(let round, let nonce):
      guard round == passkeyRound,
            let code = passkeyAttemptCode,
            let bit = Passkey.bit(round, of: code),
            let hostCommit = passkeyHostCommits[round],
            Passkey.opens(
              hostCommit,
              by: .host,
              ownKey: ownKey,
              peerKey: connection.peerKey(),
              round: round,
              nonce: nonce,
              bit: bit
            )
      else {
        pairingError = "主机配对校验未通过"
        passkeyAttemptCode = nil
        state = .awaitingCodeEntry
        return
      }
      let nextRound = round + 1
      if nextRound < Passkey.rounds {
        passkeyRound = nextRound
        commitPasskeyRound(nextRound)
      }

    case .codeRejected(let reason):
      passkeyAttemptCode = nil
      pairingError = switch reason {
      case .wrong: "配对码不正确或已刷新，请重新输入 Mac 上显示的新配对码"
      case .tooSoon: "操作过快，请稍候 1 秒后再试"
      }
      state = .awaitingCodeEntry

    case .passwordRequired(let user):
      if let saved = PasswordVault.load(forHostKey: connection.peerKey()), !saved.isEmpty {
        state = .authenticating
        sendControl(.authenticate(password: saved, client: Self.clientInfo()))
      } else {
        state = .passwordRequired(user)
      }

    case .passwordRejected:
      PasswordVault.delete(forHostKey: connection.peerKey())
      passwordError = "Mac 登录密码错误，请重新输入"
      if let user = lockedUser ?? (state.associatedUser) {
        state = .passwordRequired(user)
      } else {
        state = .passwordRequired(MacUser(name: mac.displayName, picture: nil, computerName: mac.computerName))
      }

    case .authenticationFailed(let reason):
      let msg = switch reason {
      case .wrongPassword: "密码错误次数过多，认证失败"
      case .denied: "配对请求已被拒绝"
      case .tooManyAttempts: "尝试次数过多，请稍后再试"
      case .pairingClosed: "Mac 端未打开「添加新设备」配对窗口，请在 Mac 上打开后重试"
      }
      state = .failed(msg)

    case .sessionReady(let display, let vCodec, let aCodec):
      hasEnteredRunning = true
      connection.enterSession()
      displaySize = display
      videoCodec = vCodec
      audioCodec = aCodec
      sessionLog.info("SessionReady \(display.width)x\(display.height) video=\(String(describing: vCodec), privacy: .public) audio=\(String(describing: aCodec), privacy: .public)")
      onSessionReady?(display, vCodec, aCodec)
      if let info = hostInfo {
        state = .running(info)
        if case .desktop = desiredMode {
          sendRemoteDisplayMode(desiredRemoteDisplayMode)
        }
        if info.features.contains(.surfaces) {
          sendControl(.fetchSurfaceThreads(provider: nil))
        }
        if info.features.contains(.menuBar) {
          sendControl(.fetchMenuBar)
        }
        if info.features.contains(.touchBar) {
          sendControl(.fetchTouchBar)
        }
        if launcherContents == nil || isAssistAppSelectionPending {
          sendControl(.fetchLauncher(cachedIcons: Array(appIcons.keys)))
        }
        if let pending = pendingViewportResize {
          resizeDisplay(pending, force: true)
        }
        launchPendingAppIfReady()
      }

    case .controller(let controller, let showsWindow):
      self.controller = controller
      self.showsWindow = showsWindow
      if case .you = controller {
        resumeControlWaiters()
      }

    case .sessionFailed(let failure):
      state = .failed(Self.describeFailure(failure))

    case .display(let display):
      displaySize = display

    case .quality(let quality):
      streamQuality = quality

    case .menuBar(let bar):
      menuBar = bar
      menuError = nil
      openMenus.removeAll()
      refreshAssistExcludedAppFromHostState()

    case .menu(let pid, let index, let items):
      if menuBar?.pid == pid {
        openMenus[index] = items
      }

    case .launcher(let contents):
      launcherContents = contents
      let resolvedKey = connection.peerKey().isEmpty ? mac.key : connection.peerKey()
      onLauncherSynced?(resolvedKey, contents)
      let validWindowIDs = Set(contents.windows.map(\.id))
      windowThumbnails = windowThumbnails.filter { validWindowIDs.contains($0.key) }
      refreshAssistExcludedAppFromHostState()

    case .launched:
      awaitingWindowApp = nil

    case .awaitingWindow(let appName):
      awaitingWindowApp = appName

    case .noWindowOpened, .windowClosed:
      awaitingWindowApp = nil

    case .touchBar(let pid, let items):
      touchBarPID = pid
      touchBarItems = items

    case .textInputFocus(let inputState):
      textInputState = inputState

    case .textInputMoved(let inputState):
      textInputState = inputState

    case .screenLocked(let user):
      isScreenLocked = true
      lockedUser = user

    case .screenUnlocked:
      isScreenLocked = false
      unlockError = nil
      launchPendingAppIfReady()

    case .unlockFailed(let reason):
      PasswordVault.delete(forHostKey: connection.peerKey())
      unlockError = switch reason {
      case .wrongPassword: "解锁密码不正确"
      case .tooManyAttempts: "密码错误过多，请稍后再试"
      }

    case .dockMenu(let path, let items):
      dockMenu = (path: path, items: items)

    case .closeButton(let rect):
      closeButtonRect = rect.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }

    case .surfaceThreads(let threads):
      surfaceThreads = threads.sorted { $0.updatedAt > $1.updatedAt }
      for thread in threads {
        surfaceStatusByThread[thread.id] = thread.status
      }

    case .surfaceUpdate(let provider, let id, let cursor, let reset, let blocks, let status):
      _ = provider
      surfaceCursorByThread[id] = cursor
      surfaceStatusByThread[id] = status
      if reset {
        surfaceBlocksByThread[id] = blocks
      } else {
        var existing = surfaceBlocksByThread[id] ?? []
        for block in blocks {
          if let idx = existing.firstIndex(where: { $0.id == block.id }) {
            existing[idx] = block
          } else {
            existing.append(block)
          }
        }
        surfaceBlocksByThread[id] = existing
      }

    case .surfaceActionFailed(let failure):
      if case .unknownProvider(let provider) = failure, provider == "__realremote.displayMode" {
        return
      }
      surfaceError = Self.describeFailure(failure)

    case .menuFailed(let failure):
      menuError = Self.describeFailure(failure)

    case .launchFailed, .closeFailed, .touchBarFailed, .captureWanted, .requestCameraKeyframe:
      break
    }
  }

  private func launchPendingAppIfReady() {
    guard !isScreenLocked,
          case .running = state,
          let app = pendingLaunchApp
    else { return }
    pendingLaunchApp = nil
    openApp(path: app.path)
  }

  private func commitPasskeyRound(_ round: Int) {
    guard let code = passkeyAttemptCode,
          let bit = Passkey.bit(round, of: code)
    else { return }
    let nonce = Pairing.random(count: Passkey.nonceLength)
    passkeyNonces[round] = nonce
    let commitment = Passkey.commitment(
      role: .phone,
      ownKey: ownKey,
      peerKey: connection.peerKey(),
      round: round,
      nonce: nonce,
      bit: bit
    )
    sendControl(.passkeyCommit(round: round, commitment: commitment))
  }

  private static func encodeLegacyWindowCommand(caseIndex: UInt8, id: UInt32, pid: Int32) -> Data {
    var data = Data([0xA1, caseIndex, 0xA2, 0x00])
    appendCBORUInt(UInt64(id), to: &data)
    data.append(0x01)
    appendCBORInt(Int64(pid), to: &data)
    return data
  }

  private func decodeLegacyQualityResponse(_ payload: Data) -> ControlResponse? {
    // Legacy PinnaceHost (Dec 4 0.1.4 build 5) encodes StreamQuality with 5 fields (omitting field 5 `size`).
    let bytes = [UInt8](payload)
    guard bytes.count >= 6,
          bytes[0] == 0xA1, bytes[1] == 0x0D,
          bytes[2] == 0xA1, bytes[3] == 0x00,
          bytes[4] == 0xA5
    else { return nil }
    let fallbackSize = displaySize ?? currentViewport
    let pixelW = UInt64(max(2, fallbackSize.width))
    let pixelH = UInt64(max(2, fallbackSize.height))
    var patched = Data(bytes)
    patched[4] = 0xA6
    patched.append(contentsOf: [0x05, 0xA2, 0x00])
    Self.appendCBORUInt(pixelW, to: &patched)
    patched.append(0x01)
    Self.appendCBORUInt(pixelH, to: &patched)
    return try? ControlResponse.decode(patched)
  }

  private static func appendCBORUInt(_ value: UInt64, to data: inout Data, majorType: UInt8 = 0x00) {
    switch value {
    case 0...23:
      data.append(majorType | UInt8(value))
    case 24...0xFF:
      data.append(majorType | 24)
      data.append(UInt8(value))
    case 0x100...0xFFFF:
      data.append(majorType | 25)
      data.append(UInt8((value >> 8) & 0xFF))
      data.append(UInt8(value & 0xFF))
    case 0x1_0000...0xFFFF_FFFF:
      data.append(majorType | 26)
      data.append(UInt8((value >> 24) & 0xFF))
      data.append(UInt8((value >> 16) & 0xFF))
      data.append(UInt8((value >> 8) & 0xFF))
      data.append(UInt8(value & 0xFF))
    default:
      data.append(majorType | 27)
      for shift in stride(from: 56, through: 0, by: -8) {
        data.append(UInt8((value >> shift) & 0xFF))
      }
    }
  }

  private static func appendCBORInt(_ value: Int64, to data: inout Data) {
    if value >= 0 {
      appendCBORUInt(UInt64(value), to: &data, majorType: 0x00)
    } else {
      appendCBORUInt(UInt64(-1 - value), to: &data, majorType: 0x20)
    }
  }

  private func refreshAssistExcludedAppFromHostState() {
    guard isAssistAppSelectionPending else { return }
    if let bar = menuBar, let name = bar.appName, !name.isEmpty {
      let path = launcherContents?.windows.first(where: { $0.pid == bar.pid || $0.appName == name })?.appPath
        ?? launcherContents?.apps.first(where: { $0.name == name })?.path
        ?? launcherContents?.dock.first(where: { $0.name == name })?.path
      assistExcludedApp = AssistExcludedApp(appName: name, appPath: path)
    } else if assistExcludedApp == nil, let topWin = launcherContents?.windows.first {
      assistExcludedApp = AssistExcludedApp(appName: topWin.appName, appPath: topWin.appPath)
    }
  }

  private static func clientInfo() -> ClientInfo {
    let kind: DeviceKind = UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
    return ClientInfo(name: Pairing.deviceName(UIDevice.current.name), kind: kind)
  }

  private func describe(_ error: Error) -> String {
    if let p = error as? PinnaceError {
      switch p {
      case .Unreachable: return "无法连接到 Mac（请检查局域网、Tailscale 或 Cloudflare）"
      case .Protocol(let detail): return "协议错误：\(detail)"
      case .Dead(let detail): return "连接已中断：\(detail)"
      case .Network(let detail): return "网络异常：\(detail)"
      case .Identity(let detail): return "设备身份校验失败：\(detail)"
      case .Tailnet(let problem): return "Tailnet 异常：\(problem)"
      case .Closed: return "连接已关闭"
      }
    }
    return error.localizedDescription
  }

  static func describeFailure(_ failure: Failure) -> String {
    switch failure {
    case .accessibility: "Mac 端缺少「辅助功能」权限"
    case .screenRecording: "Mac 端缺少「屏幕录制」权限"
    case .audioRecording: "Mac 端缺少「录制音频」权限"
    case .virtualDisplay: "Mac 端无法创建虚拟显示器"
    case .unsupportedCodecs: "没有共同支持的音视频编码"
    case .screenLocked: "Mac 屏幕处于锁定状态"
    case .noMenuBar: "当前应用没有菜单栏"
    case .changed: "菜单或控件已变化，请重试"
    case .notInDock: "该应用不在程序坞中"
    case .notResponding: "Mac 应用无响应"
    case .noWindow: "该应用当前没有可显示的窗口"
    case .windowGone: "窗口已关闭"
    case .windowUnreachable: "无法切换到该窗口所在桌面"
    case .cannotMove: "无法将该窗口移动到远程屏幕"
    case .noCloseButton: "该窗口没有关闭按钮"
    case .stillOpen: "窗口未能关闭（可能有未保存提示）"
    case .openFailed(let detail): "打开失败：\(detail)"
    case .unknownProvider(let provider): "Mac 端未安装 \(provider) 插件"
    case .threadNotFound: "对话线程不存在或已移除"
    case .appNotInstalled(let app): "Mac 端未安装 \(app)"
    case .other(let detail): detail
    }
  }
}

private extension HostSession.State {
  var associatedUser: MacUser? {
    if case .passwordRequired(let user) = self { return user }
    return nil
  }
}
