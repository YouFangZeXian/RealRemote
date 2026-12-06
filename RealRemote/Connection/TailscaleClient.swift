import Foundation
import Observation
import PinnaceCore
import PinnaceProtocol
import UIKit

/// Embedded userspace Tailscale / Headscale client powered by `pinnace-core`, requiring no system VPN extension.
@Observable
final class TailscaleClient {
  enum Phase: Equatable {
    case off
    case configuring
    case signingIn
    case on(TailnetStatus)
  }

  enum Issue: Equatable {
    case problem(TailnetProblem)
    case unreachable
    case other(detail: String)

    init(_ error: any Error) {
      self = switch error as? PinnaceError {
      case .Tailnet(let problem): .problem(problem)
      case .Unreachable: .unreachable
      case .Protocol(let detail), .Dead(let detail), .Network(let detail), .Identity(let detail): .other(detail: detail)
      case .Closed: .other(detail: "已取消")
      case nil: .other(detail: error.localizedDescription)
      }
    }

    var message: String {
      switch self {
      case .problem(let problem):
        switch problem {
        case .nodeRemoved: "节点已从 Tailnet 移除，请重新登录"
        case .keyExpired: "节点密钥已过期，请重新登录"
        case .noLoginLink: "未收到 Tailscale 登录链接"
        case .loginTimedOut: "登录超时，请重试"
        case .loginEnded: "登录流程已结束"
        case .badState(let detail): "状态异常：\(detail)"
        case .refused(let message): "服务器拒绝：\(message)"
        case .other(let detail): detail
        }
      case .unreachable:
        "无法连接 Tailscale 控制服务器"
      case .other(let detail):
        detail
      }
    }
  }

  private(set) var phase = Phase.off
  private(set) var failure: Issue?
  private(set) var peers: [TailnetPeer] = []
  var customControlURL = ""
  var authKey = ""

  @ObservationIgnored private(set) var node: Tailnet?
  @ObservationIgnored private var activeLogin: TailnetLogin?
  @ObservationIgnored private(set) var authURL: URL?
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var watching: Task<Void, Never>?

  private let machineItem: KeychainItem<String>
  private let stateItem: KeychainItem<String>

  var onPeersUpdated: (([TailnetPeer]) -> Void)?

  init() {
    let prefix = (Bundle.main.bundleIdentifier ?? "com.realremote.app") + ".tailscale"
    machineItem = KeychainItem(service: prefix + ".machine")
    stateItem = KeychainItem(service: prefix + ".state")
    if let saved = stateItem.load() {
      work = Task { await resume(saved) }
    }
  }

  var isConnected: Bool {
    if case .on(let status) = phase { return status.connected }
    return false
  }

  var statusText: String {
    switch phase {
    case .off: "未连接"
    case .configuring: "配置服务器"
    case .signingIn: authURL == nil ? "正在连接…" : "等待浏览器授权…"
    case .on(let status):
      if !status.connected {
        "正在重连…"
      } else if !status.account.isEmpty {
        status.account
      } else {
        "已连接 · \(status.peerCount) 台节点"
      }
    }
  }

  var ipv4: String? {
    if case .on(let status) = phase, !status.ipv4.isEmpty { return status.ipv4 }
    return nil
  }

  func configure() {
    failure = nil
    phase = .configuring
  }

  func cancel() {
    clearPendingLogin()
    work?.cancel()
    work = nil
    phase = .off
  }

  func signIn(custom: Bool, openURL: @escaping @MainActor (URL) -> Void) {
    let control = custom ? customControlURL.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    let controlURL = control.isEmpty ? nil : control
    let key = custom ? authKey.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    let hostname = Self.deviceHostname()
    let machineKey = loadOrCreateMachineKey()

    phase = .signingIn
    failure = nil
    authURL = nil

    work = Task {
      do {
        let stateJson: String
        if !key.isEmpty {
          stateJson = try await tailnetLoginWithAuthKey(
            controlUrl: controlURL, hostname: hostname, authKey: key, machineKey: machineKey
          )
          authKey = ""
        } else {
          let login = try await TailnetLogin.start(
            controlUrl: controlURL, hostname: hostname, machineKey: machineKey
          )
          activeLogin = login
          let rawURL = login.authUrl()
          if let url = URL(string: rawURL), !rawURL.isEmpty {
            authURL = url
            openURL(url)
          }
          stateJson = try await login.waitAuthorized()
          clearPendingLogin()
        }
        stateItem.save(stateJson)
        try await startNode(stateJson)
      } catch is CancellationError, PinnaceError.Closed {
        clearPendingLogin()
        phase = .off
      } catch {
        clearPendingLogin()
        failure = Issue(error)
        phase = .off
      }
    }
  }

  func signOut() {
    clearPendingLogin()
    watching?.cancel()
    watching = nil
    work?.cancel()
    work = nil
    stateItem.delete()
    let previous = node
    node = nil
    peers = []
    failure = nil
    phase = .off
    onPeersUpdated?([])
    if let previous {
      Task {
        await previous.logout()
        previous.close()
      }
    }
  }

  func refreshPeers() {
    guard let node else { return }
    let list = node.peers()
    peers = list
    onPeersUpdated?(list)
  }

  func hasOnlinePeer(ip: String) -> Bool {
    guard let node else { return false }
    return node.hasPeerIp(ip: ip)
  }

  func dial(identity: PinnaceCore.Identity, hostKey: String?, ip: String?, allowDerp: Bool) async throws -> Connection? {
    guard let node else { return nil }
    return try await node.dial(identity: identity, hostKey: hostKey, ip: ip, allowDerp: allowDerp)
  }

  private func resume(_ stateJson: String) async {
    do {
      try await startNode(stateJson)
    } catch is CancellationError {
      phase = .off
    } catch {
      failure = Issue(error)
      phase = .off
    }
  }

  private func startNode(_ stateJson: String) async throws {
    let started = try await Tailnet.resume(stateJson: stateJson)
    node = started
    let initial = started.status()
    phase = .on(initial)
    if let problem = initial.problem { failure = .problem(problem) }
    peers = started.peers()
    onPeersUpdated?(peers)

    watching?.cancel()
    watching = Task { [weak self] in
      await self?.watch(started, initialState: stateJson)
    }
  }

  private func watch(_ watched: Tailnet, initialState: String) async {
    var savedState = initialState
    while let current = await watched.nextStatus() {
      guard !Task.isCancelled, node === watched else { return }
      phase = .on(current)
      failure = current.problem.map(Issue.problem)
      peers = watched.peers()
      onPeersUpdated?(peers)
      let snapshot = watched.stateJson()
      if snapshot != savedState, !snapshot.isEmpty {
        savedState = snapshot
        stateItem.save(snapshot)
      }
    }
  }

  private func clearPendingLogin() {
    activeLogin?.cancel()
    activeLogin = nil
    authURL = nil
  }

  private func loadOrCreateMachineKey() -> String {
    if let saved = machineItem.load(), !saved.isEmpty { return saved }
    let generated = tailnetGenerateMachineKey()
    machineItem.save(generated)
    return generated
  }

  private static func deviceHostname() -> String {
    let raw = UIDevice.current.name
    let clean = raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
    let result = String(String.UnicodeScalarView(clean)).lowercased()
    return result.isEmpty ? "realremote-ios" : String(result.prefix(24))
  }
}
