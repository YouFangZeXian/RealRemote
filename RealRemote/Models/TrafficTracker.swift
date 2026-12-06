import Foundation
import Observation

@Observable
final class TrafficTracker {
  private static let totalKey = "realremote.traffic.totalBytes"

  private(set) var totalBytes: UInt64
  private(set) var sessionRxBytes: UInt64 = 0
  private(set) var sessionTxBytes: UInt64 = 0

  init() {
    totalBytes = UInt64(UserDefaults.standard.object(forKey: Self.totalKey) as? Int64 ?? 0)
  }

  func recordRx(_ count: Int) {
    guard count > 0 else { return }
    let delta = UInt64(count)
    sessionRxBytes += delta
    totalBytes += delta
    persistThrottled()
  }

  func recordTx(_ count: Int) {
    guard count > 0 else { return }
    let delta = UInt64(count)
    sessionTxBytes += delta
    totalBytes += delta
    persistThrottled()
  }

  func resetSession() {
    sessionRxBytes = 0
    sessionTxBytes = 0
    UserDefaults.standard.set(Int64(bitPattern: totalBytes), forKey: Self.totalKey)
  }

  func resetAll() {
    sessionRxBytes = 0
    sessionTxBytes = 0
    totalBytes = 0
    UserDefaults.standard.set(0, forKey: Self.totalKey)
  }

  private var lastPersist = ContinuousClock.now

  private func persistThrottled() {
    let now = ContinuousClock.now
    guard now - lastPersist >= .seconds(2) else { return }
    lastPersist = now
    UserDefaults.standard.set(Int64(bitPattern: totalBytes), forKey: Self.totalKey)
  }

  static func formatBytes(_ bytes: UInt64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .binary
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    return formatter.string(fromByteCount: Int64(clamping: bytes))
  }
}
