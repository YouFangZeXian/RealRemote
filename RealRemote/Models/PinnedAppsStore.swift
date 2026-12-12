import CryptoKit
import Foundation
import Observation
import PinnaceCore

/// A user-pinned app shortcut stored locally on the mobile client for quick launch in the Drawer or Session bar.
struct PinnedApp: Codable, Identifiable, Hashable, Sendable {
  var id: String { path }
  let path: String
  let name: String
}

@Observable
final class PinnedAppsStore {
  private static let storageKey = "realremote.pinnedApps.v1"
  private static let dockCacheKey = "realremote.cachedDockApps.v1"
  private static let knownAppsCacheKey = "realremote.cachedKnownApps.v1"

  /// Keyed by host device key (or `"global"` fallback).
  private var map: [String: [PinnedApp]] = [:]
  /// Recent Dock apps synced from each Mac, used as quick shortcuts when user hasn't pinned custom apps yet.
  private var dockCache: [String: [PinnedApp]] = [:]
  /// Full known apps synced from each Mac so shortcuts can be managed offline from the device list.
  private var knownAppsCache: [String: [PinnedApp]] = [:]
  /// In-memory PNG icon cache keyed by `"\(hostKey)|\(path)"`.
  private var iconMemoryCache: [String: Data] = [:]

  @ObservationIgnored private let iconCacheDirectory: URL? = {
    guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      return nil
    }
    let dir = base.appendingPathComponent("RealRemoteAppIcons", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }()

  init() {
    if let data = UserDefaults.standard.data(forKey: Self.storageKey),
       let decoded = try? JSONDecoder().decode([String: [PinnedApp]].self, from: data)
    {
      map = decoded
    }
    if let data = UserDefaults.standard.data(forKey: Self.dockCacheKey),
       let decoded = try? JSONDecoder().decode([String: [PinnedApp]].self, from: data)
    {
      dockCache = decoded
    }
    if let data = UserDefaults.standard.data(forKey: Self.knownAppsCacheKey),
       let decoded = try? JSONDecoder().decode([String: [PinnedApp]].self, from: data)
    {
      knownAppsCache = decoded
    }
  }

  func apps(forHostKey key: String) -> [PinnedApp] {
    map[key] ?? []
  }

  /// Returns pinned apps for `key` if non-empty; otherwise falls back to cached Dock apps from the last sync.
  func quickBarApps(forHostKey key: String, fallbackLimit: Int = 8) -> (apps: [PinnedApp], isUsingFallbackDock: Bool) {
    let pinned = apps(forHostKey: key)
    if !pinned.isEmpty {
      return (pinned, false)
    }
    let dock = Array((dockCache[key] ?? []).prefix(fallbackLimit))
    return (dock, !dock.isEmpty)
  }

  func knownApps(forHostKey key: String) -> [PinnedApp] {
    knownAppsCache[key] ?? dockCache[key] ?? []
  }

  func updateKnownApps(from contents: LauncherContents, forHostKey key: String) {
    guard !key.isEmpty else { return }

    var dockSeen = Set<String>()
    var dockList: [PinnedApp] = []
    for item in contents.dock where !item.path.isEmpty && dockSeen.insert(item.path).inserted {
      dockList.append(PinnedApp(path: item.path, name: item.name))
    }

    var allSeen = Set<String>()
    var allList: [PinnedApp] = []
    for item in dockList where allSeen.insert(item.path).inserted {
      allList.append(item)
    }
    for win in contents.windows {
      if let path = win.appPath, !path.isEmpty, allSeen.insert(path).inserted {
        allList.append(PinnedApp(path: path, name: win.appName))
      }
    }
    for app in contents.apps where !app.path.isEmpty && allSeen.insert(app.path).inserted {
      allList.append(PinnedApp(path: app.path, name: app.name))
    }

    if dockCache[key] != dockList {
      dockCache[key] = dockList
      if let data = try? JSONEncoder().encode(dockCache) {
        UserDefaults.standard.set(data, forKey: Self.dockCacheKey)
      }
    }
    if knownAppsCache[key] != allList {
      knownAppsCache[key] = allList
      if let data = try? JSONEncoder().encode(knownAppsCache) {
        UserDefaults.standard.set(data, forKey: Self.knownAppsCacheKey)
      }
    }
  }

  func iconData(path: String, forHostKey key: String) -> Data? {
    let cacheKey = Self.iconCompositeKey(hostKey: key, path: path)
    if let mem = iconMemoryCache[cacheKey] {
      return mem
    }
    guard let fileURL = iconFileURL(forCompositeKey: cacheKey),
          let diskData = try? Data(contentsOf: fileURL),
          !diskData.isEmpty
    else {
      return nil
    }
    iconMemoryCache[cacheKey] = diskData
    return diskData
  }

  func cacheIcon(_ png: Data, path: String, forHostKey key: String) {
    guard !key.isEmpty, !path.isEmpty, !png.isEmpty else { return }
    let cacheKey = Self.iconCompositeKey(hostKey: key, path: path)
    if iconMemoryCache[cacheKey] == png { return }
    iconMemoryCache[cacheKey] = png
    if let fileURL = iconFileURL(forCompositeKey: cacheKey) {
      try? png.write(to: fileURL, options: .atomic)
    }
  }

  func cachedIconsDictionary(forHostKey key: String) -> [String: Data] {
    var result: [String: Data] = [:]
    let candidates = Set((apps(forHostKey: key) + knownApps(forHostKey: key)).map(\.path))
    for path in candidates {
      if let data = iconData(path: path, forHostKey: key) {
        result[path] = data
      }
    }
    return result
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

  private static func iconCompositeKey(hostKey: String, path: String) -> String {
    "\(hostKey)|\(path)"
  }

  private func iconFileURL(forCompositeKey compositeKey: String) -> URL? {
    guard let iconCacheDirectory else { return nil }
    let digest = SHA256.hash(data: Data(compositeKey.utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return iconCacheDirectory.appendingPathComponent("\(hex).png")
  }
}
