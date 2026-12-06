import Foundation
import Network
import Observation
import PinnaceProtocol

struct DiscoveredLanHost: Identifiable, Hashable, Sendable {
  var id: String { key ?? "\(name)-\(host ?? "")" }
  let name: String
  let key: String?
  let host: String?
  let port: UInt16
}

/// Discovers Pinnace Hosts on the local network advertising `_pinnace._tcp` while their pairing window is open.
@Observable
final class BonjourBrowser {
  private(set) var hosts: [DiscoveredLanHost] = []
  private(set) var isSearching = false
  private(set) var lastError: String?

  private var browser: NWBrowser?
  private var resolvers: [NWBrowser.Result: NWConnection] = [:]

  func start() {
    guard browser == nil else { return }
    let params = NWParameters.tcp
    params.includePeerToPeer = true
    let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Relay.bonjourType, domain: "local."), using: params)
    self.browser = browser
    isSearching = true
    lastError = nil

    browser.stateUpdateHandler = { [weak self] state in
      Task { @MainActor in
        guard let self else { return }
        switch state {
        case .ready:
          self.isSearching = true
          self.lastError = nil
        case .failed(let error):
          self.isSearching = false
          self.lastError = error.localizedDescription
        case .cancelled:
          self.isSearching = false
        default:
          break
        }
      }
    }

    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor in
        self?.handleResults(results)
      }
    }

    browser.start(queue: .main)
  }

  func stop() {
    browser?.cancel()
    browser = nil
    isSearching = false
    for conn in resolvers.values {
      conn.cancel()
    }
    resolvers.removeAll()
  }

  private func handleResults(_ results: Set<NWBrowser.Result>) {
    var updated: [DiscoveredLanHost] = []
    for result in results {
      let serviceName: String = switch result.endpoint {
      case .service(let name, _, _, _): name
      default: "Mac"
      }
      var txtKey: String?
      var txtHost: String?
      if case .bonjour(let record) = result.metadata {
        txtKey = record[Relay.txtKey]
        txtHost = record[Relay.txtHost]
      }
      updated.append(DiscoveredLanHost(
        name: serviceName,
        key: txtKey,
        host: txtHost,
        port: Relay.defaultPort
      ))
    }
    hosts = updated.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  /// Fast TCP reachability probe for a saved host's LAN/Tailscale host:port, returning true within timeout if reachable.
  static func quickTCPProbe(address: String, defaultPort: UInt16 = Relay.defaultPort, timeout: Duration = .milliseconds(1200)) async -> Bool {
    let parsed = parseHostPort(address, defaultPort: defaultPort)
    guard !parsed.host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: parsed.port) else { return false }

    return await withCheckedContinuation { continuation in
      let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(parsed.host), port: nwPort)
      let conn = NWConnection(to: endpoint, using: .tcp)
      let gate = ProbeGate(connection: conn, continuation: continuation)

      conn.stateUpdateHandler = { state in
        switch state {
        case .ready:
          gate.finish(true)
        case .failed, .cancelled:
          gate.finish(false)
        default:
          break
        }
      }
      conn.start(queue: .global(qos: .utility))

      Task.detached {
        try? await Task.sleep(for: timeout)
        gate.finish(false)
      }
    }
  }

  private nonisolated final class ProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private let connection: NWConnection
    private let continuation: CheckedContinuation<Bool, Never>

    init(connection: NWConnection, continuation: CheckedContinuation<Bool, Never>) {
      self.connection = connection
      self.continuation = continuation
    }

    func finish(_ ok: Bool) {
      lock.lock()
      let shouldResume = !resumed
      resumed = true
      lock.unlock()
      guard shouldResume else { return }
      connection.cancel()
      continuation.resume(returning: ok)
    }
  }

  static func parseHostPort(_ raw: String, defaultPort: UInt16 = Relay.defaultPort) -> (host: String, port: UInt16) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return ("", defaultPort) }
    // IPv6 bracketed `[::1]:5988`
    if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
      let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
      let rest = trimmed[trimmed.index(after: close)...]
      if rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()) {
        return (host, port)
      }
      return (host, defaultPort)
    }
    // Single colon `host:port` (avoid raw IPv6 without brackets)
    let colons = trimmed.filter { $0 == ":" }.count
    if colons == 1, let idx = trimmed.lastIndex(of: ":") {
      let host = String(trimmed[..<idx])
      if let port = UInt16(trimmed[trimmed.index(after: idx)...]) {
        return (host, port)
      }
    }
    return (trimmed, defaultPort)
  }
}
