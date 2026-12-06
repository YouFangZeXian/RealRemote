import Foundation
import Observation

/// A user-pinned app shortcut stored locally on the mobile client for quick launch in the Drawer or Session bar.
struct PinnedApp: Codable, Identifiable, Hashable, Sendable {
  var id: String { path }
  let path: String
  let name: String
}

@Observable
final class PinnedAppsStore {
  private static let storageKey = "realremote.pinnedApps.v1"

  /// Keyed by host device key (or `"global"` fallback).
  private var map: [String: [PinnedApp]] = [:]

  init() {
    if let data = UserDefaults.standard.data(forKey: Self.storageKey),
       let decoded = try? JSONDecoder().decode([String: [PinnedApp]].self, from: data)
    {
      map = decoded
    }
  }

  func apps(forHostKey key: String) -> [PinnedApp] {
    map[key] ?? []
  }

  func isPinned(path: String, forHostKey key: String) -> Bool {
    (map[key] ?? []).contains { $0.path == path }
  }

  func add(path: String, name: String, forHostKey key: String) {
    var list = map[key] ?? []
    guard !list.contains(where: { $0.path == path }) else { return }
    list.append(PinnedApp(path: path, name: name))
    map[key] = list
    persist()
  }

  func toggle(path: String, name: String, forHostKey key: String) {
    var list = map[key] ?? []
    if let idx = list.firstIndex(where: { $0.path == path }) {
      list.remove(at: idx)
    } else {
      list.append(PinnedApp(path: path, name: name))
    }
    map[key] = list
    persist()
  }

  func move(from source: IndexSet, to destination: Int, forHostKey key: String) {
    var list = map[key] ?? []
    let items = source.map { list[$0] }
    for index in source.sorted(by: >) {
      list.remove(at: index)
    }
    let adjustedDestination = min(destination, list.count)
    list.insert(contentsOf: items, at: adjustedDestination)
    map[key] = list
    persist()
  }

  func remove(path: String, forHostKey key: String) {
    var list = map[key] ?? []
    list.removeAll { $0.path == path }
    map[key] = list
    persist()
  }

  private func persist() {
    guard let data = try? JSONEncoder().encode(map) else { return }
    UserDefaults.standard.set(data, forKey: Self.storageKey)
  }
}
