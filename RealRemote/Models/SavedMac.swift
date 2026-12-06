import Foundation
import PinnaceCore
import PinnaceProtocol

/// Represents a Mac host known to RealRemote (manually added, paired over LAN, or discovered via iCloud/Tailscale/Cloudflare).
struct SavedMac: Codable, Identifiable, Hashable, Sendable {
  enum Source: String, Codable, Hashable, Sendable {
    case paired
    case manual
    case iCloud
    case tailscale
    case cloudflare
  }

  var id: String { key }
  var key: String
  var customName: String?
  var computerName: String
  var addresses: [String]
  var tailscaleIP: String?
  var kind: DeviceKind
  var source: Source
  var addedAt: Date
  var lastConnectedAt: Date?
  var previewJPEG: Data?

  var displayName: String {
    let trimmed = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? computerName : trimmed
  }

  var primaryAddressText: String {
    if let first = addresses.first, !first.isEmpty { return first }
    if let tailscaleIP, !tailscaleIP.isEmpty { return tailscaleIP }
    return String(key.prefix(12)) + "…"
  }

  init(
    key: String,
    customName: String? = nil,
    computerName: String,
    addresses: [String] = [],
    tailscaleIP: String? = nil,
    kind: DeviceKind = .mac,
    source: Source = .paired,
    addedAt: Date = .now,
    lastConnectedAt: Date? = nil,
    previewJPEG: Data? = nil
  ) {
    self.key = key
    self.customName = customName
    self.computerName = computerName
    self.addresses = addresses
    self.tailscaleIP = tailscaleIP
    self.kind = kind
    self.source = source
    self.addedAt = addedAt
    self.lastConnectedAt = lastConnectedAt
    self.previewJPEG = previewJPEG
  }

  /// Merges freshly discovered host metadata (addresses, name, Tailscale IP) without overwriting user customName.
  mutating func merge(
    computerName: String? = nil,
    addresses incoming: [String] = [],
    tailscaleIP: String? = nil,
    kind: DeviceKind? = nil
  ) {
    if let computerName, !computerName.isEmpty {
      self.computerName = computerName
    }
    if let tailscaleIP, !tailscaleIP.isEmpty {
      self.tailscaleIP = tailscaleIP
    }
    if let kind {
      self.kind = kind
    }
    for addr in incoming where !addr.isEmpty && !addresses.contains(addr) {
      addresses.append(addr)
    }
    if addresses.count > 8 {
      addresses = Array(addresses.prefix(8))
    }
  }
}

/// Persists saved hosts in UserDefaults.
@Observable
final class SavedMacStore {
  private static let storageKey = "realremote.savedMacs.v1"

  private(set) var hosts: [SavedMac] = []

  init() {
    load()
  }

  func load() {
    guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
          let decoded = try? JSONDecoder().decode([SavedMac].self, from: data)
    else { return }
    hosts = decoded
  }

  private func persist() {
    guard let data = try? JSONEncoder().encode(hosts) else { return }
    UserDefaults.standard.set(data, forKey: Self.storageKey)
  }

  func upsert(_ mac: SavedMac) {
    if let idx = hosts.firstIndex(where: { $0.key == mac.key }) {
      var merged = hosts[idx]
      merged.merge(
        computerName: mac.computerName,
        addresses: mac.addresses,
        tailscaleIP: mac.tailscaleIP,
        kind: mac.kind
      )
      if let customName = mac.customName { merged.customName = customName }
      if let preview = mac.previewJPEG { merged.previewJPEG = preview }
      if let last = mac.lastConnectedAt { merged.lastConnectedAt = last }
      hosts[idx] = merged
    } else {
      hosts.insert(mac, at: 0)
    }
    persist()
  }

  func mergeAccountHosts(_ accountHosts: [AccountHost], source: SavedMac.Source) {
    var changed = false
    for remote in accountHosts {
      if let idx = hosts.firstIndex(where: { $0.key == remote.key }) {
        let before = hosts[idx]
        hosts[idx].merge(computerName: remote.name, addresses: remote.addresses, kind: remote.kind)
        if hosts[idx] != before { changed = true }
      } else {
        hosts.append(SavedMac(
          key: remote.key,
          computerName: remote.name,
          addresses: remote.addresses,
          kind: remote.kind,
          source: source
        ))
        changed = true
      }
    }
    if changed { persist() }
  }

  func updatePreview(_ jpeg: Data, forHostKey key: String) {
    guard let idx = hosts.firstIndex(where: { $0.key == key }) else { return }
    hosts[idx].previewJPEG = jpeg
    hosts[idx].lastConnectedAt = .now
    persist()
  }

  func rename(hostKey key: String, customName: String?) {
    guard let idx = hosts.firstIndex(where: { $0.key == key }) else { return }
    hosts[idx].customName = customName
    persist()
  }

  func remove(hostKey key: String) {
    hosts.removeAll { $0.key == key }
    PasswordVault.delete(forHostKey: key)
    persist()
  }
}
