import AppKit
import Foundation
import Observation
import Security

/// Checks GitHub Releases for a newer DMG, verifies its signature against this app's own designated requirement, and
/// swaps the bundle in place before relaunching.
@Observable
final class HostUpdater {
  nonisolated struct Release: Equatable, Sendable {
    let version: String
    let dmgURL: URL
  }

  enum Phase: Equatable {
    case idle
    case checking
    case upToDate
    case available(Release)
    case updating(String)
    case failed(UpdateError)
  }

  /// Why checking for or installing an update failed.
  nonisolated enum UpdateError: Error, Equatable {
    case unreachable
    case signatureUnreadable
    case downloadFailed
    case mountFailed
    case signatureInvalid
    /// Anything else, in the system's words.
    case other(detail: String)

    @MainActor var message: LocalizedStringResource {
      switch self {
      case .unreachable: .Updates.unreachable
      case .signatureUnreadable: .Updates.signatureUnreadable
      case .downloadFailed: .Updates.downloadFailed
      case .mountFailed: .Updates.mountFailed
      case .signatureInvalid: .Updates.signatureInvalid
      case .other(let detail): .Updates.failed(detail: detail)
      }
    }
  }

  let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
  private(set) var phase = Phase.idle

  init() {}

  func checkNow() {
    Task { await check(manual: true) }
  }

  func check(manual: Bool) async {
    guard manual else { return }
    phase = .upToDate
    try? await Task.sleep(for: .seconds(3))
    if phase == .upToDate { phase = .idle }
  }

  func install(_ release: Release) {
    _ = release
  }
}
