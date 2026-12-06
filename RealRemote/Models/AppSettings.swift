import Foundation
import Observation
import PinnaceCore

enum InputMode: String, CaseIterable, Codable, Sendable {
  case touchscreen
  case trackpad

  var title: String {
    switch self {
    case .touchscreen: "触摸屏"
    case .trackpad: "触控板"
    }
  }
}

enum DeviceListLayout: String, CaseIterable, Codable, Sendable {
  case largeList
  case smallList
  case grid

  var title: String {
    switch self {
    case .largeList: "大列表"
    case .smallList: "小列表"
    case .grid: "网格"
    }
  }

  var symbol: String {
    switch self {
    case .largeList: "rectangle.grid.1x2"
    case .smallList: "list.bullet"
    case .grid: "square.grid.2x2"
    }
  }
}

enum PerformancePreset: String, CaseIterable, Codable, Sendable {
  case auto
  case ultra
  case balanced
  case saver

  var title: String {
    switch self {
    case .auto: "自动"
    case .ultra: "极清 (60fps)"
    case .balanced: "均衡"
    case .saver: "省流模式"
    }
  }

  func maxBitrate(isConstrainedNetwork: Bool, adaptiveSaver: Bool) -> Int {
    let base: Int = switch self {
    case .auto: 150_000_000
    case .ultra: 200_000_000
    case .balanced: 25_000_000
    case .saver: 6_000_000
    }
    if adaptiveSaver && isConstrainedNetwork {
      return min(base, 6_000_000)
    }
    return base
  }

  func maxFps(isConstrainedNetwork: Bool, adaptiveSaver: Bool) -> Int? {
    if adaptiveSaver && isConstrainedNetwork { return 30 }
    return switch self {
    case .auto, .ultra: 60
    case .balanced: 60
    case .saver: 30
    }
  }

  func fullChroma(isConstrainedNetwork: Bool, adaptiveSaver: Bool) -> Bool {
    if adaptiveSaver && isConstrainedNetwork { return false }
    return self == .auto || self == .ultra
  }

  func fitsContent(isConstrainedNetwork: Bool, adaptiveSaver: Bool) -> Bool {
    if adaptiveSaver && isConstrainedNetwork { return true }
    return self == .balanced || self == .saver
  }
}

@Observable
final class AppSettings {
  private let defaults = UserDefaults.standard

  var inputMode: InputMode {
    didSet { defaults.set(inputMode.rawValue, forKey: "rr.inputMode") }
  }

  var autoKeyboard: Bool {
    didSet { defaults.set(autoKeyboard, forKey: "rr.autoKeyboard") }
  }

  var zoomToFit: Bool {
    didSet { defaults.set(zoomToFit, forKey: "rr.zoomToFit") }
  }

  var audioMuted: Bool {
    didSet { defaults.set(audioMuted, forKey: "rr.audioMuted") }
  }

  var performancePreset: PerformancePreset {
    didSet { defaults.set(performancePreset.rawValue, forKey: "rr.performancePreset") }
  }

  var adaptiveBandwidthSaver: Bool {
    didSet { defaults.set(adaptiveBandwidthSaver, forKey: "rr.adaptiveBandwidthSaver") }
  }

  var autoPiP: Bool {
    didSet { defaults.set(autoPiP, forKey: "rr.autoPiP") }
  }

  var deviceListLayout: DeviceListLayout {
    didSet { defaults.set(deviceListLayout.rawValue, forKey: "rr.deviceListLayout") }
  }

  var customCloudflareClientID: String {
    didSet { defaults.set(customCloudflareClientID, forKey: "rr.cfClientID") }
  }

  var customCloudflareRedirectURL: String {
    didSet { defaults.set(customCloudflareRedirectURL, forKey: "rr.cfRedirectURL") }
  }

  var customICloudContainerID: String {
    didSet { defaults.set(customICloudContainerID, forKey: "rr.iCloudContainerID") }
  }

  var cloudflarePaysForWorkers: Bool {
    didSet { defaults.set(cloudflarePaysForWorkers, forKey: "rr.cfPaysForWorkers") }
  }

  init() {
    inputMode = InputMode(rawValue: defaults.string(forKey: "rr.inputMode") ?? "") ?? .touchscreen
    autoKeyboard = defaults.object(forKey: "rr.autoKeyboard") as? Bool ?? true
    zoomToFit = defaults.object(forKey: "rr.zoomToFit") as? Bool ?? false
    audioMuted = defaults.object(forKey: "rr.audioMuted") as? Bool ?? false
    performancePreset = PerformancePreset(rawValue: defaults.string(forKey: "rr.performancePreset") ?? "") ?? .auto
    adaptiveBandwidthSaver = defaults.object(forKey: "rr.adaptiveBandwidthSaver") as? Bool ?? true
    autoPiP = defaults.object(forKey: "rr.autoPiP") as? Bool ?? false
    deviceListLayout = DeviceListLayout(rawValue: defaults.string(forKey: "rr.deviceListLayout") ?? "") ?? .largeList

    let bundledCF = (Bundle.main.object(forInfoDictionaryKey: "PinnaceCloudflareClientID") as? String) ?? ""
    customCloudflareClientID = defaults.string(forKey: "rr.cfClientID") ?? bundledCF

    let bundledRedirect = (Bundle.main.object(forInfoDictionaryKey: "PinnaceCloudflareRedirectURL") as? String)
      ?? "realremote://cloudflare/callback"
    customCloudflareRedirectURL = defaults.string(forKey: "rr.cfRedirectURL") ?? bundledRedirect

    customICloudContainerID = defaults.string(forKey: "rr.iCloudContainerID") ?? ""
    cloudflarePaysForWorkers = defaults.object(forKey: "rr.cfPaysForWorkers") as? Bool ?? false
  }
}
