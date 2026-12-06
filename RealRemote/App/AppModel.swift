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
  var isConnectingHostKey: String?
  var connectionAlert: String?

  enum SessionPresentationMode: Equatable {
    case desktop
    case codexCompanion
  }

  @ObservationIgnored private var pathMonitor: NWPathMonitor?
  @ObservationIgnored private var probeTask: Task<Void, Never>?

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
  }

  private func startNetworkMonitor() {
    let monitor = NWPathMonitor()
    pathMonitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      let constrained = path.isExpensive || path.isConstrained
      Task { @MainActor in
        guard let self else { return }
        if self.isConstrainedNetwork != constrained {
          self.isConstrainedNetwork = constrained
          self.activeSession?.applyPerformanceSettings(isConstrained: constrained)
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
    mode: SessionPresentationMode = .desktop
  ) {
    guard let connector, let ownIdentity else {
      connectionAlert = "设备密钥初始化失败，无法建立加密连接"
      return
    }
    if isConnectingHostKey != nil { return }
    isConnectingHostKey = mac.key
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
          presentation: mode
        )
      } catch {
        isConnectingHostKey = nil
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
    presentation: SessionPresentationMode
  ) {
    activeSession?.close()
    videoController.reset()
    videoController.setAutoPiP(settings.autoPiP)
    audioPlayer.isMuted = settings.audioMuted

    let session = HostSession(
      mac: mac,
      ownKey: ownKey,
      connection: connection,
      viewport: viewport,
      isConstrainedNetwork: isConstrainedNetwork,
      desiredMode: desiredMode,
      settings: settings,
      traffic: traffic,
      savedMacs: savedMacs
    )

    session.onSessionReady = { [weak self] _, vCodec, aCodec in
      self?.videoController.setCodec(vCodec)
      self?.audioPlayer.configure(codec: aCodec)
    }
    session.onVideoPacket = { [weak self] packet in
      self?.videoController.enqueue(packet)
    }
    session.onAudioPacket = { [weak self] data in
      self?.audioPlayer.enqueue(packetData: data)
    }

    activeSession = session
    activeDisplayMode = presentation
    isConnectingHostKey = nil
    session.start()
  }

  func disconnectSession() {
    claimSync.clearOwnClaim()
    videoController.stopPiP()
    audioPlayer.stop()
    activeSession?.close()
    activeSession = nil
    Task { await refreshReachability() }
  }
}
