import Foundation
import Network
import Observation
import PinnaceCore
import PinnaceProtocol

enum HostReachability: Equatable, Sendable {
  case unknown
  case checking
  case onlineLAN(address: String)
  case onlineTailscale(ip: String)
  case remoteCloudflare
  case remoteICloud
  case offline

  var label: String {
    switch self {
    case .unknown: "待检测"
    case .checking: "检测中…"
    case .onlineLAN: "在线 · 局域网"
    case .onlineTailscale: "在线 · Tailscale"
    case .remoteCloudflare: "可远程 · Cloudflare"
    case .remoteICloud: "可远程 · iCloud"
    case .offline: "离线"
    }
  }

  var isAvailable: Bool {
    switch self {
    case .onlineLAN, .onlineTailscale, .remoteCloudflare, .remoteICloud: true
    case .unknown, .checking, .offline: false
    }
  }
}

/// Races direct LAN, cached ICE, embedded Tailscale (direct UDP -> DERP), and remote ICE signaling (Cloudflare / CloudKit),
/// and provides fast multi-signal reachability probing so the device list stays accurate even off-LAN.
@MainActor
final class HostConnector {
  private let ownIdentity: DeviceIdentity
  private let coreIdentity: PinnaceCore.Identity
  private let tailscale: TailscaleClient
  private let signaling: RemoteSignaling

  init(
    ownIdentity: DeviceIdentity,
    coreIdentity: PinnaceCore.Identity,
    tailscale: TailscaleClient,
    signaling: RemoteSignaling
  ) {
    self.ownIdentity = ownIdentity
    self.coreIdentity = coreIdentity
    self.tailscale = tailscale
    self.signaling = signaling
  }

  /// Fast non-blocking reachability probe solving slow/stale offline indicators:
  /// 1) Checks live Tailnet peer presence & TCP probe to Tailscale IP
  /// 2) Checks LAN addresses via fast 1.2s TCP probe
  /// 3) Checks whether host is registered in Cloudflare D1 or iCloud directory
  func probeReachability(for mac: SavedMac) async -> HostReachability {
    // 1. Check LAN / explicit addresses concurrently
    if !mac.addresses.isEmpty {
      let lanHit: String? = await withTaskGroup(of: String?.self) { group in
        for addr in mac.addresses {
          group.addTask {
            let ok = await BonjourBrowser.quickTCPProbe(address: addr, timeout: .milliseconds(1100))
            return ok ? addr : nil
          }
        }
        for await result in group {
          if let hit = result {
            group.cancelAll()
            return hit
          }
        }
        return nil
      }
      if let lanHit {
        return .onlineLAN(address: lanHit)
      }
    }

    // 2. Check embedded Tailscale peer table (instant, no round-trip)
    if let tsIP = resolveTailscaleIP(for: mac) {
      if tailscale.isConnected, tailscale.hasOnlinePeer(ip: tsIP) {
        return .onlineTailscale(ip: tsIP)
      }
    }

    // 3. Check remote signaling mailboxes (Cloudflare D1 host listing / iCloud Directory)
    if signaling.cloudflareHosts.contains(where: { $0.key == mac.key }) {
      return .remoteCloudflare
    }
    if signaling.iCloudHosts.contains(where: { $0.key == mac.key }) {
      return .remoteICloud
    }

    return .offline
  }

  /// Resolves the best known Tailscale IPv4 for `mac` from either saved metadata or live Tailnet peer list.
  func resolveTailscaleIP(for mac: SavedMac) -> String? {
    if let saved = mac.tailscaleIP, !saved.isEmpty { return saved }
    let cleanTarget = mac.computerName.lowercased()
    if let matched = tailscale.peers.first(where: {
      !$0.ip.isEmpty && ($0.name.lowercased() == cleanTarget || $0.name.lowercased().hasPrefix(cleanTarget + "."))
    }) {
      return matched.ip
    }
    return nil
  }

  /// Connects to a known or newly discovered Mac by racing all viable transport paths simultaneously.
  func connect(to mac: SavedMac) async throws -> Connection {
    let identity = coreIdentity
    let hostKey = mac.key.isEmpty ? nil : mac.key
    let addresses = mac.addresses
    let tsIP = resolveTailscaleIP(for: mac)
    let hasTailscale = tailscale.node != nil
    let hasMailbox = signaling.hasAnyRemoteMailbox && hostKey != nil

    return try await withThrowingTaskGroup(of: Connection?.self) { group in
      // Path 1: Cached ICE path (fastest when reconnecting from afar)
      if let hostKey {
        group.addTask {
          try? await connectCached(identity: identity, hostKey: hostKey)
        }
      }

      // Path 2: Direct LAN / saved host:port addresses
      for raw in addresses {
        let parsed = BonjourBrowser.parseHostPort(raw)
        guard !parsed.host.isEmpty else { continue }
        group.addTask {
          try? await PinnaceCore.connect(
            identity: identity,
            host: parsed.host,
            port: parsed.port,
            hostKey: hostKey
          )
        }
      }

      // Path 3: Embedded Tailscale direct UDP first, then DERP relay fallback after 600 ms
      if hasTailscale, (hostKey != nil || tsIP != nil) {
        group.addTask { [tailscale] in
          try? await tailscale.dial(identity: identity, hostKey: hostKey, ip: tsIP, allowDerp: false)
        }
        group.addTask { [tailscale] in
          try? await Task.sleep(for: .milliseconds(600))
          return try? await tailscale.dial(identity: identity, hostKey: hostKey, ip: tsIP, allowDerp: true)
        }
      }

      // Path 4: Remote ICE punch / TURN relay via Cloudflare D1 and/or CloudKit
      if hasMailbox, let hostKey {
        group.addTask { [signaling] in
          try? await Self.dialViaICE(
            identity: identity,
            hostKey: hostKey,
            signaling: signaling
          )
        }
      }

      var lastError: Error = PinnaceError.Unreachable
      do {
        for try await winner in group {
          if let winner {
            group.cancelAll()
            return winner
          }
        }
      } catch {
        lastError = error
      }
      throw lastError
    }
  }

  /// Direct address connection used by "Manual Entry -> Test Connection" or newly discovered Bonjour pairing.
  func connectDirect(address: String, hostKey: String? = nil) async throws -> Connection {
    let parsed = BonjourBrowser.parseHostPort(address)
    guard !parsed.host.isEmpty else {
      throw PinnaceError.Network(detail: "地址格式无效")
    }
    return try await PinnaceCore.connect(
      identity: coreIdentity,
      host: parsed.host,
      port: parsed.port,
      hostKey: hostKey
    )
  }

  private static func dialViaICE(
    identity: PinnaceCore.Identity,
    hostKey: String,
    signaling: RemoteSignaling
  ) async throws -> Connection? {
    let serverEntries = await signaling.cloudflareIceServers(forHostKey: hostKey)
    let coreServers = serverEntries.flatMap { entry in
      entry.urls.map {
        IceServer(url: $0, username: entry.username ?? "", credential: entry.credential ?? "")
      }
    }
    let agent = try await IceAgent.gather(servers: coreServers)
    defer { agent.cancel() }

    let candidates = try await agent.candidates()
    let creds = try await agent.credentials()
    let mapping = try await agent.mapping()

    let offer = SignalBody.Ice(
      attempt: SignalBody.newAttempt(),
      ufrag: creds.ufrag,
      pwd: creds.pwd,
      candidates: candidates,
      nat: SignalBody.Mapping(core: mapping)
    )

    guard let answer = await signaling.exchangeOffer(offer, to: hostKey, timeout: .seconds(35)) else {
      return nil
    }
    try await agent.addRemote(candidates: answer.candidates, mapping: answer.nat.core)
    return try await agent.dial(
      identity: identity,
      remoteUfrag: answer.ufrag,
      remotePwd: answer.pwd,
      hostKey: hostKey
    )
  }
}

private extension SignalBody.Mapping {
  init(core mapping: PinnaceCore.Mapping) {
    self = switch mapping {
    case .independent: .independent
    case .dependent: .dependent
    case .unknown: .unknown
    }
  }

  var core: PinnaceCore.Mapping {
    switch self {
    case .independent: .independent
    case .dependent: .dependent
    case .unknown: .unknown
    }
  }
}
