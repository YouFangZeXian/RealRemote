import Foundation
import Network
import Observation
import UIKit

/// Coordinates active app claims across multiple RealRemote clients (e.g. iPad + iPhone)
/// over local Bonjour/UDP so two devices avoid accidentally controlling the same Mac app simultaneously.
@Observable
final class DeviceClaimSync {
  nonisolated struct Claim: Codable, Equatable, Sendable {
    let deviceID: String
    let deviceName: String
    let hostKey: String
    let appName: String
    let appPath: String?
    let updatedAt: TimeInterval
  }

  private(set) var peerClaims: [String: Claim] = [:] // keyed by deviceID
  private(set) var ownClaim: Claim?

  private let ownDeviceID: String
  private let ownDeviceName: String
  @ObservationIgnored private var listener: NWListener?
  @ObservationIgnored private var browser: NWBrowser?
  @ObservationIgnored private var peerEndpoints: [String: NWEndpoint] = [:]
  @ObservationIgnored private var broadcastTask: Task<Void, Never>?

  private static let bonjourType = "_realremote-sync._udp"

  init(deviceID: String) {
    self.ownDeviceID = deviceID
    self.ownDeviceName = UIDevice.current.name
    startNetworkSync()
  }

  func updateOwnClaim(hostKey: String, appName: String?, appPath: String?) {
    guard let appName, !appName.isEmpty else {
      ownClaim = nil
      broadcastCurrentClaim()
      return
    }
    ownClaim = Claim(
      deviceID: ownDeviceID,
      deviceName: ownDeviceName,
      hostKey: hostKey,
      appName: appName,
      appPath: appPath,
      updatedAt: Date.now.timeIntervalSince1970
    )
    broadcastCurrentClaim()
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      self?.broadcastCurrentClaim()
    }
  }

  func clearOwnClaim() {
    ownClaim = nil
    broadcastCurrentClaim()
  }

  /// Returns the active peer claim on `hostKey`, preferring the device matching `controllerName` when present.
  func activePeerClaim(forHostKey hostKey: String, controllerName: String? = nil) -> Claim? {
    let now = Date.now.timeIntervalSince1970
    let active = peerClaims.values.filter { claim in
      claim.deviceID != ownDeviceID
        && claim.hostKey == hostKey
        && !claim.appName.isEmpty
        && (now - claim.updatedAt) < 60
    }
    if let controllerName, !controllerName.isEmpty {
      let target = controllerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if let matched = active
        .filter({ $0.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target })
        .max(by: { $0.updatedAt < $1.updatedAt })
      {
        return matched
      }
    }
    return active.max(by: { $0.updatedAt < $1.updatedAt })
  }

  /// Checks if another RealRemote device is currently operating the target app on the same Mac host.
  func conflictingPeer(
    forHostKey hostKey: String,
    appName: String,
    appPath: String?,
    activeControllerName: String?,
    remoteFrontAppName: String? = nil
  ) -> String? {
    let now = Date.now.timeIntervalSince1970
    let targetName = appName.lowercased()

    for (_, claim) in peerClaims {
      guard claim.deviceID != ownDeviceID,
            claim.hostKey == hostKey,
            now - claim.updatedAt < 45
      else { continue }

      if let appPath, let peerPath = claim.appPath, !peerPath.isEmpty, peerPath == appPath {
        return claim.deviceName
      }
      if !targetName.isEmpty, claim.appName.lowercased() == targetName {
        return claim.deviceName
      }
    }

    // Cross-network fallback: when PinnaceHost reports another device holds control and the frontmost app matches
    if let activeControllerName, !activeControllerName.isEmpty,
       let remoteFrontAppName, !remoteFrontAppName.isEmpty,
       remoteFrontAppName.lowercased() == targetName
    {
      return activeControllerName
    }
    return nil
  }

  private func startNetworkSync() {
    let params = NWParameters.udp
    params.includePeerToPeer = true
    params.allowLocalEndpointReuse = true

    if let listener = try? NWListener(using: params) {
      listener.service = NWListener.Service(name: ownDeviceID, type: Self.bonjourType)
      listener.newConnectionHandler = { [weak self] conn in
        conn.start(queue: .global(qos: .utility))
        conn.receiveMessage { data, _, _, _ in
          if let data, let claim = try? JSONDecoder().decode(Claim.self, from: data) {
            Task { @MainActor in
              self?.ingest(claim)
            }
          }
          conn.cancel()
        }
      }
      listener.start(queue: .global(qos: .utility))
      self.listener = listener
    }

    let browser = NWBrowser(for: .bonjour(type: Self.bonjourType, domain: "local."), using: params)
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      var endpoints: [String: NWEndpoint] = [:]
      for res in results {
        if case .service(let name, _, _, _) = res.endpoint, name != self?.ownDeviceID {
          endpoints[name] = res.endpoint
        }
      }
      Task { @MainActor in
        self?.peerEndpoints = endpoints
        self?.broadcastCurrentClaim()
      }
    }
    browser.start(queue: .global(qos: .utility))
    self.browser = browser

    broadcastTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        self?.broadcastCurrentClaim()
      }
    }
  }

  private func ingest(_ claim: Claim) {
    guard claim.deviceID != ownDeviceID else { return }
    if claim.appName.isEmpty {
      peerClaims.removeValue(forKey: claim.deviceID)
    } else {
      peerClaims[claim.deviceID] = claim
    }
  }

  private func broadcastCurrentClaim() {
    let claimToSend = ownClaim ?? Claim(
      deviceID: ownDeviceID,
      deviceName: ownDeviceName,
      hostKey: "",
      appName: "",
      appPath: nil,
      updatedAt: Date.now.timeIntervalSince1970
    )
    guard let payload = try? JSONEncoder().encode(claimToSend) else { return }
    let endpoints = Array(peerEndpoints.values)
    for endpoint in endpoints {
      let conn = NWConnection(to: endpoint, using: .udp)
      conn.stateUpdateHandler = { state in
        if case .ready = state {
          conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
          })
        } else if case .failed = state {
          conn.cancel()
        }
      }
      conn.start(queue: .global(qos: .utility))
    }
  }
}
