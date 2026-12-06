import AuthenticationServices
import CloudKit
import Foundation
import Observation
import PinnaceCloudflare
import PinnaceCore
import PinnaceProtocol
import UIKit

/// Manages remote discovery & ICE signaling mailboxes via Cloudflare (OAuth PKCE or API Token) and iCloud (CloudKit).
@Observable
final class RemoteSignaling {
  enum CloudflarePhase: Equatable {
    case off
    case signingIn
    case on(accountName: String)
  }

  enum ICloudPhase: Equatable {
    case unavailable(String)
    case connecting
    case on
  }

  private(set) var cloudflarePhase = CloudflarePhase.off
  private(set) var cloudflareFailure: String?
  private(set) var cloudflareHosts: [AccountHost] = []
  private(set) var cloudflareUsage: CloudflareUsage?
  private(set) var cloudflareUsageError: String?

  private(set) var iCloudPhase: ICloudPhase = .unavailable("未配置 iCloud 容器签名")
  private(set) var iCloudHosts: [AccountHost] = []

  private let settings: AppSettings
  private let ownIdentity: DeviceIdentity?
  private let tokensItem: KeychainItem<CloudflareTokens>
  private let apiTokenItem: KeychainItem<String>

  @ObservationIgnored private var cfSession: CloudflareSession?
  @ObservationIgnored private var cfMailbox: Mailbox?
  @ObservationIgnored private var directory: DeviceDirectory?
  @ObservationIgnored private var ckMailbox: CloudKitMailbox?
  @ObservationIgnored private var pollTask: Task<Void, Never>?

  var onHostsDiscovered: (([AccountHost], SavedMac.Source) -> Void)?

  init(settings: AppSettings, ownIdentity: DeviceIdentity?) {
    self.settings = settings
    self.ownIdentity = ownIdentity
    let prefix = (Bundle.main.bundleIdentifier ?? "com.realremote.app") + ".remote"
    tokensItem = KeychainItem(service: prefix + ".cfTokens")
    apiTokenItem = KeychainItem(service: prefix + ".cfApiToken")

    restoreCloudflare()
    configureICloudIfAvailable()
  }

  // MARK: - Cloudflare

  private func restoreCloudflare() {
    if let tokens = tokensItem.load() {
      let clientID = settings.customCloudflareClientID.trimmingCharacters(in: .whitespacesAndNewlines)
      let oauth = CloudflareOAuth(clientID: clientID.isEmpty ? "api-token" : clientID)
      let session = CloudflareSession(oauth: oauth, tokens: tokens) { [tokensItem] fresh in
        tokensItem.save(fresh)
      }
      cfSession = session
      cloudflarePhase = .on(accountName: "Cloudflare 已连接")
      Task { await refreshCloudflareHosts() }
      return
    }
    if let apiToken = apiTokenItem.load(), !apiToken.isEmpty {
      if let session = makeTokenSession(apiToken: apiToken) {
        cfSession = session
        cloudflarePhase = .on(accountName: "API Token")
        Task { await refreshCloudflareHosts() }
      }
    }
  }

  /// Signs in using Cloudflare API Token (ideal for personal/sideloaded builds without a custom HTTPS OAuth bounce server).
  func signInCloudflareWithAPIToken(_ rawToken: String) async {
    let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else {
      cloudflareFailure = "请输入有效的 Cloudflare API Token"
      return
    }
    cloudflareFailure = nil
    cloudflarePhase = .signingIn
    guard let session = makeTokenSession(apiToken: token) else {
      cloudflareFailure = "无法初始化 Cloudflare 会话"
      cloudflarePhase = .off
      return
    }
    do {
      let api = try await session.api()
      let accounts = try await api.accounts()
      guard let first = accounts.first else {
        throw CloudflareError.noAccount
      }
      apiTokenItem.save(token)
      cfSession = session
      cloudflarePhase = .on(accountName: first.name)
      await refreshCloudflareHosts()
    } catch {
      cloudflareFailure = (error as? CloudflareError)?.localizedDescription ?? error.localizedDescription
      cfSession = nil
      cloudflarePhase = .off
    }
  }

  /// Signs in via Cloudflare OAuth PKCE using `ASWebAuthenticationSession`.
  func signInCloudflareOAuth(anchor: ASPresentationAnchor?) async {
    let clientID = settings.customCloudflareClientID.trimmingCharacters(in: .whitespacesAndNewlines)
    let redirectStr = settings.customCloudflareRedirectURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clientID.isEmpty, let redirectURL = URL(string: redirectStr) else {
      cloudflareFailure = "请先填写 Cloudflare OAuth Client ID 与 Redirect URL，或改用 API Token 登录"
      return
    }
    cloudflareFailure = nil
    cloudflarePhase = .signingIn
    let oauth = CloudflareOAuth(clientID: clientID)
    do {
      let tokens = try await oauth.signIn(redirect: redirectURL) { authURL in
        try await withCheckedThrowingContinuation { continuation in
          let scheme = redirectURL.scheme ?? "realremote"
          let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { callbackURL, error in
            if let error {
              continuation.resume(throwing: error)
            } else if let callbackURL {
              continuation.resume(returning: callbackURL)
            } else {
              continuation.resume(throwing: CancellationError())
            }
          }
          session.presentationContextProvider = WebAuthPresenter(anchor: anchor)
          session.prefersEphemeralWebBrowserSession = false
          session.start()
        }
      }
      tokensItem.save(tokens)
      let session = CloudflareSession(oauth: oauth, tokens: tokens) { [tokensItem] fresh in
        tokensItem.save(fresh)
      }
      cfSession = session
      let api = try await session.api()
      let name = try await api.accounts().first?.name ?? "Cloudflare"
      cloudflarePhase = .on(accountName: name)
      await refreshCloudflareHosts()
    } catch is CancellationError {
      cloudflarePhase = .off
    } catch {
      cloudflareFailure = (error as? CloudflareError)?.localizedDescription ?? error.localizedDescription
      cloudflarePhase = .off
    }
  }

  func signOutCloudflare() {
    let session = cfSession
    cfSession = nil
    cfMailbox = nil
    cloudflareHosts = []
    cloudflareFailure = nil
    cloudflareUsage = nil
    cloudflareUsageError = nil
    tokensItem.delete()
    apiTokenItem.delete()
    cloudflarePhase = .off
    if let session {
      Task { await session.revoke() }
    }
  }

  func refreshCloudflareHosts() async {
    guard let cfSession else { return }
    do {
      let api = try await cfSession.api()
      guard let mailbox = try await Mailbox.find(api: api) else {
        cloudflareFailure = "未找到 pinnace D1 数据库，请先在 Mac 端开启 Cloudflare 远程连接"
        return
      }
      cfMailbox = mailbox
      let accountName = mailbox.account.name
      cloudflarePhase = .on(accountName: accountName)
      let hosts = try await mailbox.hosts(api: api)
      cloudflareHosts = hosts
      cloudflareFailure = nil
      onHostsDiscovered?(hosts, .cloudflare)
      await refreshCloudflareUsage()
    } catch {
      cloudflareFailure = (error as? CloudflareError)?.localizedDescription ?? error.localizedDescription
    }
  }

  func refreshCloudflareUsage() async {
    guard let cfSession else { return }
    do {
      let api = try await cfSession.api()
      let account: CloudflareAPI.Account? = if let mb = cfMailbox {
        mb.account
      } else {
        try await api.accounts().first
      }
      guard let account else { return }
      cloudflareUsage = try await CloudflareUsage.fetch(in: account, api: api)
      cloudflareUsageError = nil
    } catch {
      cloudflareUsageError = error.localizedDescription
    }
  }

  func cloudflareIceServers(forHostKey key: String) async -> [IceServerEntry] {
    guard let cfSession else { return [StunServers.entry] }
    do {
      let api = try await cfSession.api()
      let mailbox = if let existing = cfMailbox { existing } else { try await Mailbox.find(api: api) }
      guard let mailbox else { return [StunServers.entry] }
      cfMailbox = mailbox
      let listed = try await mailbox.iceServers(of: key, api: api) ?? []
      return ([StunServers.entry] + listed).merged()
    } catch {
      return [StunServers.entry]
    }
  }

  // MARK: - iCloud (CloudKit)

  func configureICloudIfAvailable() {
    let containerID = settings.customICloudContainerID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !containerID.isEmpty else {
      iCloudPhase = .unavailable("未配置 iCloud 容器（需付费开发者签名）")
      return
    }
    directory = DeviceDirectory(containerIdentifier: containerID)
    ckMailbox = CloudKitMailbox(containerIdentifier: containerID)
    iCloudPhase = .connecting
    Task { await refreshICloudHosts() }
  }

  func refreshICloudHosts() async {
    guard let directory, let ownIdentity else { return }
    do {
      if let ckMailbox {
        try? await ckMailbox.subscribe()
      }
      let kind: DeviceKind = UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
      let own = DeviceDirectory.Entry(
        key: ownIdentity.key,
        role: .client,
        name: UIDevice.current.name,
        addresses: [],
        kind: kind
      )
      let entries = try await directory.sync(publishing: own)
      let hosts = entries.compactMap(\.accountHost)
      iCloudHosts = hosts
      iCloudPhase = .on
      onHostsDiscovered?(hosts, .iCloud)
    } catch {
      iCloudPhase = .unavailable(error.localizedDescription)
    }
  }

  // MARK: - ICE Signaling Exchange

  var hasAnyRemoteMailbox: Bool {
    cfSession != nil || ckMailbox != nil
  }

  /// Sends an ICE offer into every active remote mailbox and polls for the matching answer up to `timeout`.
  func exchangeOffer(_ offer: SignalBody.Ice, to hostKey: String, timeout: Duration = .seconds(35)) async -> SignalBody.Ice? {
    guard let ownKey = ownIdentity?.key else { return nil }
    var sentAny = false

    if let cfSession {
      if let api = try? await cfSession.api() {
        let mb = if let existing = cfMailbox { existing } else { try? await Mailbox.find(api: api) }
        if let mb {
          cfMailbox = mb
          if (try? await mb.send(.offer(offer), from: ownKey, to: hostKey, api: api)) != nil {
            sentAny = true
          }
        }
      }
    }

    if let ckMailbox {
      if (try? await ckMailbox.send(.offer(offer), from: ownKey, to: hostKey)) != nil {
        sentAny = true
      }
    }

    guard sentAny else { return nil }

    let deadline = ContinuousClock.now + timeout
    let pushStart = CloudKitMailbox.pushCount

    while ContinuousClock.now < deadline, !Task.isCancelled {
      if let cfSession, let mb = cfMailbox, let api = try? await cfSession.api() {
        if let envelopes = try? await mb.takeSignals(for: ownKey, api: api) {
          for env in envelopes {
            if case .answer(let ans) = env.body, ans.attempt == offer.attempt {
              return ans
            }
          }
        }
      }

      if let ckMailbox {
        if let envelopes = try? await ckMailbox.takeSignals(for: ownKey) {
          for env in envelopes {
            if case .answer(let ans) = env.body, ans.attempt == offer.attempt {
              return ans
            }
          }
        }
      }

      await CloudKitMailbox.waitForPush(after: pushStart, upTo: .milliseconds(900))
    }
    return nil
  }

  /// Bridges a bearer API token into `CloudflareSession` without requiring an OAuth refresh round-trip.
  private func makeTokenSession(apiToken: String) -> CloudflareSession? {
    let payload: [String: Any] = [
      "accessToken": apiToken,
      "refreshToken": "api-token",
      "expiry": Date.distantFuture.timeIntervalSinceReferenceDate,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload),
          let tokens = try? JSONDecoder().decode(CloudflareTokens.self, from: data)
    else { return nil }
    let oauth = CloudflareOAuth(clientID: "api-token")
    return CloudflareSession(oauth: oauth, tokens: tokens) { _ in }
  }
}

private final class WebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let anchor: ASPresentationAnchor?

  init(anchor: ASPresentationAnchor?) {
    self.anchor = anchor
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    if let anchor { return anchor }
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
      return ASPresentationAnchor(windowScene: scene)
    }
    return ASPresentationAnchor()
  }
}
