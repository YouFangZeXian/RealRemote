import AVFoundation
import Foundation
import Network
import Observation
import PinnaceCore
import PinnaceProtocol
import SwiftUI
import UIKit

@MainActor
@Observable
final class AppModel {
  let settings = AppSettings()
  let traffic = TrafficTracker()
  let savedMacs = SavedMacStore()
  let pinnedApps = PinnedAppsStore()
  let bonjour = BonjourBrowser()
  let tailscale = TailscaleClient()
  let videoController = VideoStreamController()
  let audioPlayer = AudioPlayer()
  private(set) var claimSync: DeviceClaimSync!

  private(set) var ownIdentity: DeviceIdentity?
  private(set) var coreIdentity: PinnaceCore.Identity?
  private(set) var signaling: RemoteSignaling!
  private(set) var connector: HostConnector?

  private(set) var reachability: [String: HostReachability] = [:]
  private(set) var isRefreshingReachability = false
  private(set) var isConstrainedNetwork = false

  // Active session (either full desktop or non-blackout Codex companion)
  var activeSession: HostSession?
  var activeDisplayMode: SessionPresentationMode = .desktop
  var activeViewport: DisplaySize = DisplaySize(width: 1180, height: 820)
  var isConnectingHostKey: String?
  var connectingLaunchAppName: String?
  var connectionAlert: String?

  enum ReconnectState: Equatable {
    case idle
    case waitingForForeground(reason: String?)
    case reconnecting(attempt: Int, maxAttempts: Int)
    case restoringSession
    case failed(reason: String)

    var isBusy: Bool {
      switch self {
      case .reconnecting, .restoringSession: return true
      default: return false
      }
    }
  }

  private(set) var reconnectState: ReconnectState = .idle
  private(set) var isAppInBackground = false

  enum SessionPresentationMode: Equatable {
    case desktop
    case codexCompanion
  }

  @ObservationIgnored private var pathMonitor: NWPathMonitor?
  @ObservationIgnored private var probeTask: Task<Void, Never>?
  @ObservationIgnored private var reconnectTask: Task<Void, Never>?
  @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
  @ObservationIgnored private var isUserDisconnecting = false
  @ObservationIgnored private var lastNetworkSatisfied = true

  init() {
    let tag = (Bundle.main.bundleIdentifier ?? "com.realremote.app") + ".identity"
    let identity = DeviceIdentity.load(tag: tag)
    self.ownIdentity = identity
    self.claimSync = DeviceClaimSync(deviceID: identity?.key ?? UUID().uuidString)

    if let identity, let der = identity.transportDER {
      self.coreIdentity = try? PinnaceCore.Identity.fromDer(
        certificate: der.certificate,
        privateKey: der.privateKey
      )
    }

    self.signaling = RemoteSignaling(settings: settings, ownIdentity: identity)

    if let identity, let coreIdentity {
      self.connector = HostConnector(
        ownIdentity: identity,
        coreIdentity: coreIdentity,
        tailscale: tailscale,
        signaling: signaling
      )
    }

    setupCallbacks()
    startNetworkMonitor()
    startPeriodicReachability()
  }

  private func setupCallbacks() {
    tailscale.onPeersUpdated = { [weak self] peers in
      self?.mergeTailscalePeers(peers)
      Task { await self?.refreshReachability() }
    }

    signaling.onHostsDiscovered = { [weak self] hosts, source in
      self?.savedMacs.mergeAccountHosts(hosts, source: source)
      Task { await self?.refreshReachability() }
    }

    videoController.onNeedKeyframe = { [weak self] in
      self?.activeSession?.requestKeyframe()
    }

    videoController.onPiPStopped = { [weak self] wasBackgrounded in
      guard let self, self.activeSession != nil else { return }
      if wasBackgrounded || self.isAppInBackground {
        self.beginBackgroundGraceTask()
      } else if case .running = self.activeSession?.state {
        self.videoController.recoverAfterForeground()
      }
    }

    videoController.onRestoreFromPiP = { [weak self] in
      guard let self else { return }
      self.endBackgroundGraceTask()
      self.handleReturnToForeground()
    }
  }

  private func startNetworkMonitor() {
    let monitor = NWPathMonitor()
    pathMonitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      let constrained = path.isExpensive || path.isConstrained
      let satisfied = path.status == .satisfied
      Task { @MainActor in
        guard let self else { return }
        if self.isConstrainedNetwork != constrained {
          self.isConstrainedNetwork = constrained
          self.activeSession?.applyPerformanceSettings(isConstrained: constrained)
        }
        let becameSatisfied = satisfied && !self.lastNetworkSatisfied
        self.lastNetworkSatisfied = satisfied
        if becameSatisfied, !self.isAppInBackground, self.activeSession != nil {
          self.triggerReconnectIfNeeded()
        }
      }
    }
    monitor.start(queue: .global(qos: .utility))
  }

  private func startPeriodicReachability() {
    probeTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.refreshReachability()
        try? await Task.sleep(for: .seconds(12))
      }
    }
  }

  func refreshReachability() async {
    guard let connector else { return }
    isRefreshingReachability = true
    defer { isRefreshingReachability = false }

    await signaling.refreshCloudflareHosts()
    tailscale.refreshPeers()

    let hosts = savedMacs.hosts
    for mac in hosts where reachability[mac.key] == nil {
      reachability[mac.key] = .checking
    }

    await withTaskGroup(of: (String, HostReachability).self) { group in
      for mac in hosts {
        group.addTask {
          let result = await connector.probeReachability(for: mac)
          return (mac.key, result)
        }
      }
      for await (key, result) in group {
        reachability[key] = result
      }
    }
  }

  private func mergeTailscalePeers(_ peers: [TailnetPeer]) {
    for peer in peers where !peer.ip.isEmpty && peer.os.lowercased().contains("mac") {
      // Match existing saved host by name if it doesn't have a Tailscale IP yet
      for existing in savedMacs.hosts {
        let nameLower = existing.computerName.lowercased()
        let peerLower = peer.name.lowercased()
        if peerLower == nameLower || peerLower.hasPrefix(nameLower + ".") {
          var updated = existing
          updated.merge(tailscaleIP: peer.ip)
          savedMacs.upsert(updated)
        }
      }
    }
  }

  // MARK: - Connecting to Hosts

  func connect(
    to mac: SavedMac,
    viewport: DisplaySize,
    mode: SessionPresentationMode = .desktop,
    launchApp: PinnedApp? = nil,
    displayMode: RemoteDisplayMode? = nil
  ) {
    guard let connector, let ownIdentity else {
      connectionAlert = "设备密钥初始化失败，无法建立加密连接"
      return
    }
    if isConnectingHostKey != nil { return }
    if let displayMode {
      settings.remoteDisplayMode = displayMode
    }
    activeViewport = viewport
    reconnectTask?.cancel()
    reconnectTask = nil
    reconnectState = .idle
    isConnectingHostKey = mac.key
    connectingLaunchAppName = launchApp?.name
    connectionAlert = nil

    Task {
      do {
        let conn = try await connector.connect(to: mac)
        let launchMode: HostSession.DesiredLaunchMode = switch mode {
        case .desktop: .desktop(role: .control)
        case .codexCompanion: .codexSurfacesOnly
        }
        startSession(
          mac: mac,
          ownKey: ownIdentity.key,
          connection: conn,
          viewport: viewport,
          desiredMode: launchMode,
          presentation: mode,
          initialLaunchApp: launchApp
        )
      } catch {
        isConnectingHostKey = nil
        connectingLaunchAppName = nil
        connectionAlert = "无法连接到「\(mac.displayName)」：\(error.localizedDescription)"
      }
    }
  }

  func connectDirect(
    address: String,
    customName: String?,
    hostKey: String?,
    viewport: DisplaySize,
    mode: SessionPresentationMode = .desktop
  ) async throws {
    guard let connector, let ownIdentity else {
      throw PinnaceError.Identity(detail: "设备密钥不可用")
    }
    activeViewport = viewport
    reconnectTask?.cancel()
    reconnectTask = nil
    reconnectState = .idle
    let conn = try await connector.connectDirect(address: address, hostKey: hostKey)
    let resolvedKey = conn.peerKey()
    let mac = SavedMac(
      key: resolvedKey,
      customName: customName?.isEmpty == false ? customName : nil,
      computerName: customName?.isEmpty == false ? customName! : address,
      addresses: [address],
      source: .manual
    )
    savedMacs.upsert(mac)
    startSession(
      mac: mac,
      ownKey: ownIdentity.key,
      connection: conn,
      viewport: viewport,
      desiredMode: mode == .desktop ? .desktop(role: .control) : .codexSurfacesOnly,
      presentation: mode
    )
  }

  private func startSession(
    mac: SavedMac,
    ownKey: String,
    connection: Connection,
    viewport: DisplaySize,
    desiredMode: HostSession.DesiredLaunchMode,
    presentation: SessionPresentationMode,
    isReconnect: Bool = false,
    previousSession: HostSession? = nil,
    initialLaunchApp: PinnedApp? = nil
  ) {
    isUserDisconnecting = false
    reconnectState = isReconnect ? .restoringSession : .idle
    activeViewport = viewport
    activeSession?.close()
    if isReconnect {
      videoController.prepareForReconnect()
    } else {
      videoController.reset()
    }
    videoController.setAutoPiP(settings.autoPiP && presentation == .desktop)
    audioPlayer.isMuted = !settings.shouldReceiveMacAudio
    if presentation == .desktop {
      audioPlayer.prepareAudioSession()
    }

    let session = HostSession(
      mac: mac,
      ownKey: ownKey,
      connection: connection,
      viewport: viewport,
      isConstrainedNetwork: isConstrainedNetwork,
      desiredMode: desiredMode,
      settings: settings,
      traffic: traffic,
      savedMacs: savedMacs,
      isReconnect: isReconnect,
      initialLaunchApp: initialLaunchApp
    )
    if !mac.key.isEmpty {
      session.prepopulateCachedIcons(pinnedApps.cachedIconsDictionary(forHostKey: mac.key))
    }
    if let previousSession {
      session.adoptPreservedState(from: previousSession)
    }

    session.onLauncherSynced = { [weak self] hostKey, contents in
      self?.pinnedApps.updateKnownApps(from: contents, forHostKey: hostKey)
    }
    session.onAppIconCached = { [weak self] hostKey, path, png in
      self?.pinnedApps.cacheIcon(png, path: path, forHostKey: hostKey)
    }
    session.onAdmitted = { [weak self, weak session] in
      guard let self, let session, session === self.activeSession else { return }
      if self.activeDisplayMode == .codexCompanion {
        self.reconnectState = .idle
      }
    }
    session.onSessionReady = { [weak self, weak session] _, vCodec, aCodec in
      guard let self, let session, session === self.activeSession else { return }
      self.reconnectState = .idle
      self.videoController.setCodec(vCodec, preserveDisplayedImage: isReconnect)
      self.audioPlayer.configure(codec: aCodec)
      if self.activeDisplayMode == .desktop {
        self.audioPlayer.prepareAudioSession()
        self.videoController.setAutoPiP(self.settings.autoPiP)
      }
    }
    session.onVideoPacket = { [weak self] packet in
      self?.videoController.enqueue(packet)
    }
    session.onAudioPacket = { [weak self] data in
      self?.audioPlayer.enqueue(packetData: data)
    }
    session.onUnexpectedDisconnect = { [weak self, weak session] reason, wasEstablished in
      guard let self, let session, session === self.activeSession else { return }
      guard !self.isUserDisconnecting, wasEstablished else { return }
      self.handleUnexpectedDisconnect(reason: reason)
    }

    activeSession = session
    activeDisplayMode = presentation
    isConnectingHostKey = nil
    connectingLaunchAppName = nil
    session.start()
  }

  func disconnectSession() {
    isUserDisconnecting = true
    reconnectTask?.cancel()
    reconnectTask = nil
    reconnectState = .idle
    endBackgroundGraceTask()
    videoController.setAutoPiP(false)
    claimSync.clearOwnClaim()
    videoController.stopPiP()
    audioPlayer.stop()
    activeSession?.close()
    activeSession = nil
    Task { await refreshReachability() }
  }

  // MARK: - Background Continuity & Auto-Reconnect

  func handleScenePhaseChange(_ phase: ScenePhase) {
    switch phase {
    case .inactive:
      if activeSession != nil, activeDisplayMode == .desktop {
        videoController.setAutoPiP(settings.autoPiP)
        audioPlayer.prepareAudioSession()
      }
    case .background:
      isAppInBackground = true
      if activeSession != nil {
        beginBackgroundGraceTask()
        if settings.autoPiP && activeDisplayMode == .desktop && !videoController.isPiPActive {
          videoController.startPiP()
        }
      }
    case .active:
      isAppInBackground = false
      endBackgroundGraceTask()
      handleReturnToForeground()
    @unknown default:
      break
    }
  }

  func startPiP() {
    audioPlayer.prepareAudioSession()
    videoController.startPiP()
  }

  func setAudioOutputMode(_ mode: AudioOutputMode) {
    settings.audioOutputMode = mode
    applyAudioOutputState()
  }

  func setRemoteDisplayMode(_ mode: RemoteDisplayMode) {
    settings.remoteDisplayMode = mode
    activeSession?.setRemoteDisplayMode(mode)
  }

  func setAudioMuted(_ muted: Bool) {
    settings.audioMuted = muted
    applyAudioOutputState()
  }

  func applyAudioOutputState() {
    let receiveAudio = settings.shouldReceiveMacAudio
    audioPlayer.isMuted = !receiveAudio
    if !receiveAudio {
      audioPlayer.stop()
      if activeSession != nil && activeDisplayMode == .desktop {
        audioPlayer.prepareAudioSession()
      }
    }
    activeSession?.setAudioEnabled(receiveAudio)
  }

  func prepareAudioSessionForDictation() {
    audioPlayer.pauseForDictation()
  }

  func restoreAudioSessionAfterDictation() {
    audioPlayer.resumeAfterDictation()
    if settings.shouldReceiveMacAudio || (activeSession != nil && activeDisplayMode == .desktop) {
      audioPlayer.prepareAudioSession()
    } else {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }

  func triggerReconnectNow() {
    guard activeSession != nil else { return }
    reconnectTask?.cancel()
    reconnectTask = nil
    performReconnect()
  }

  private func handleReturnToForeground() {
    Task { await refreshReachability() }
    guard let session = activeSession else { return }

    if triggerReconnectIfNeeded() {
      return
    }
    if case .running = session.state {
      videoController.recoverAfterForeground()
    }
  }

  @discardableResult
  private func triggerReconnectIfNeeded() -> Bool {
    guard let session = activeSession, !isUserDisconnecting else { return false }
    switch reconnectState {
    case .waitingForForeground, .failed:
      triggerReconnectNow()
      return true
    case .reconnecting, .restoringSession:
      return true
    case .idle:
      switch session.state {
      case .closed:
        if session.hasBeenAdmitted || session.hasEnteredRunning {
          triggerReconnectNow()
          return true
        }
      case .failed:
        if session.hasBeenAdmitted || session.hasEnteredRunning {
          triggerReconnectNow()
          return true
        }
      default:
        break
      }
      return false
    }
  }

  private func handleUnexpectedDisconnect(reason: String?) {
    // When backgrounded without an active PiP stream, iOS suspends networking shortly after.
    // Wait cleanly for foreground activation instead of burning retries while suspended.
    if isAppInBackground && !videoController.isPiPActive {
      reconnectState = .waitingForForeground(reason: reason)
      return
    }
    guard reconnectTask == nil else { return }
    performReconnect()
  }

  private func performReconnect() {
    guard let connector, let ownIdentity, let currentSession = activeSession else { return }
    let mac = savedMacs.hosts.first(where: { $0.key == currentSession.mac.key }) ?? currentSession.mac
    let viewport = activeViewport
    let mode = activeDisplayMode
    let launchMode: HostSession.DesiredLaunchMode = switch mode {
    case .desktop: .desktop(role: .control)
    case .codexCompanion: .codexSurfacesOnly
    }

    reconnectTask = Task { [weak self] in
      guard let self else { return }
      let backoffSeconds: [Double] = [0, 0.8, 1.8, 3.0, 4.5]
      var lastErrorMessage = "连接已断开"

      for (index, delay) in backoffSeconds.enumerated() {
        if Task.isCancelled || self.isUserDisconnecting || self.activeSession == nil { return }
        if self.isAppInBackground && !self.videoController.isPiPActive {
          self.reconnectState = .waitingForForeground(reason: lastErrorMessage)
          self.reconnectTask = nil
          return
        }

        if delay > 0 {
          try? await Task.sleep(for: .seconds(delay))
          if Task.isCancelled || self.isUserDisconnecting || self.activeSession == nil { return }
        }

        self.reconnectState = .reconnecting(attempt: index + 1, maxAttempts: backoffSeconds.count)
        do {
          let conn = try await connector.connect(to: mac)
          if Task.isCancelled || self.isUserDisconnecting {
            conn.close()
            return
          }
          self.startSession(
            mac: mac,
            ownKey: ownIdentity.key,
            connection: conn,
            viewport: viewport,
            desiredMode: launchMode,
            presentation: mode,
            isReconnect: true,
            previousSession: currentSession
          )
          self.reconnectTask = nil
          return
        } catch {
          lastErrorMessage = error.localizedDescription
        }
      }

      self.reconnectState = .failed(reason: lastErrorMessage)
      self.reconnectTask = nil
    }
  }

  private func beginBackgroundGraceTask() {
    guard backgroundTaskID == .invalid else { return }
    backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "RealRemoteSessionGrace") { [weak self] in
      Task { @MainActor in
        self?.endBackgroundGraceTask()
      }
    }
  }

  private func endBackgroundGraceTask() {
    guard backgroundTaskID != .invalid else { return }
    let id = backgroundTaskID
    backgroundTaskID = .invalid
    UIApplication.shared.endBackgroundTask(id)
  }
}
