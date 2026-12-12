import PinnaceCore
import SwiftUI

/// Handles 6-digit zero-knowledge passkey pairing and Mac login password authentication.
struct PairingAuthOverlay: View {
  @Bindable var session: HostSession
  var claimSync: DeviceClaimSync? = nil
  var onReconnect: (() -> Void)? = nil
  let onDisconnect: () -> Void

  @State private var codeInput = ""
  @State private var passwordInput = ""
  @State private var savePassword = true

  var body: some View {
    NavigationStack {
      VStack(spacing: 24) {
        switch session.state {
        case .connecting, .startingSession:
          VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(session.state == .connecting ? "正在建立加密通道…" : "正在创建视网膜虚拟显示器…")
              .font(.headline)
            Text("端到端 TLS 1.3 (X25519MLKEM768) 握手验证中")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding(.top, 48)

        case .pairingRequired:
          VStack(spacing: 18) {
            Image(systemName: "lock.shield")
              .font(.system(size: 48))
              .foregroundStyle(.blue)
            Text("需要配对「\(session.mac.displayName)」")
              .font(.title3.bold())
            Text("Mac 端已打开配对窗口。点击下方按钮获取 6 位配对码校验。")
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
            Button("开始配对") {
              session.beginPairing()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
          }
          .padding(.horizontal, 24)
          .padding(.top, 36)

        case .awaitingCodeEntry, .verifyingCode:
          VStack(spacing: 18) {
            Image(systemName: "number.square")
              .font(.system(size: 46))
              .foregroundStyle(.blue)
            Text("输入 Mac 上显示的 6 位配对码")
              .font(.title3.bold())
            Text("配对码每 30 秒刷新一次，仅在本地进行零知识位承诺校验。")
              .font(.caption)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)

            TextField("000000", text: $codeInput)
              .keyboardType(.numberPad)
              .font(.system(size: 32, weight: .bold, design: .monospaced))
              .multilineTextAlignment(.center)
              .padding(.vertical, 12)
              .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
              .onChange(of: codeInput) { _, newValue in
                let digits = String(newValue.filter(\.isNumber).prefix(6))
                if digits != newValue { codeInput = digits }
              }

            if let error = session.pairingError {
              Text(error)
                .font(.caption)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)
            }

            Button {
              session.submitPairingCode(codeInput)
            } label: {
              if session.state == .verifyingCode {
                ProgressView().tint(.white)
                  .frame(maxWidth: .infinity)
              } else {
                Text("验证配对码")
                  .frame(maxWidth: .infinity)
              }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(codeInput.count != 6 || session.state == .verifyingCode)
          }
          .padding(.horizontal, 24)
          .padding(.top, 24)

        case .passwordRequired(let user):
          passwordView(user: user, isAuthenticating: false)

        case .authenticating:
          passwordView(
            user: session.lockedUser ?? MacUser(name: session.mac.displayName, picture: nil, computerName: session.mac.computerName),
            isAuthenticating: true
          )

        case .awaitingHandoffChoice(let info, let controllerName):
          handoffChoiceView(info: info, controllerName: controllerName)

        case .failed(let message):
          disconnectedStateView(title: "连接未能继续", message: message)

        case .closed:
          disconnectedStateView(title: "连接已断开", message: "与「\(session.mac.displayName)」的连接已关闭，可以重新连接。")

        default:
          EmptyView()
        }
        Spacer()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(.systemGroupedBackground))
      .navigationTitle(session.mac.displayName)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("断开") { onDisconnect() }
        }
      }
    }
  }

  private func disconnectedStateView(title: String, message: String) -> some View {
    VStack(spacing: 16) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 44))
        .foregroundStyle(.orange)
      Text(title)
        .font(.title3.bold())
      Text(message)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
      if !session.recentTxLog.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          Text("最近发送帧记录")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
          ForEach(Array(session.recentTxLog.suffix(6).enumerated()), id: \.offset) { _, line in
            Text(line)
              .font(.system(size: 10, design: .monospaced))
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 20)
      }
      HStack(spacing: 12) {
        Button("返回设备列表") {
          onDisconnect()
        }
        .buttonStyle(.bordered)

        if let onReconnect {
          Button("重新连接") {
            onReconnect()
          }
          .buttonStyle(.borderedProminent)
        }
      }
    }
    .padding(.top, 40)
  }

  private func passwordView(user: MacUser, isAuthenticating: Bool) -> some View {
    VStack(spacing: 18) {
      if let pic = user.picture, let img = UIImage(data: pic) {
        Image(uiImage: img)
          .resizable()
          .scaledToFill()
          .frame(width: 68, height: 68)
          .clipShape(Circle())
      } else {
        Image(systemName: "person.crop.circle.fill")
          .font(.system(size: 62))
          .foregroundStyle(.secondary)
      }

      VStack(spacing: 4) {
        Text("输入「\(user.computerName)」登录密码")
          .font(.title3.bold())
        Text("账户：\(user.name)")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }

      SecureField("Mac 登录密码", text: $passwordInput)
        .textFieldStyle(.plain)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

      Toggle("保存到本地钥匙串（用于自动解锁）", isOn: $savePassword)
        .font(.subheadline)

      if let error = session.passwordError {
        Text(error)
          .font(.caption)
          .foregroundStyle(.red)
      }

      Button {
        session.submitPassword(passwordInput, saveToKeychain: savePassword)
      } label: {
        if isAuthenticating {
          ProgressView().tint(.white).frame(maxWidth: .infinity)
        } else {
          Text("验证并连接").frame(maxWidth: .infinity)
        }
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .disabled(passwordInput.isEmpty || isAuthenticating)
    }
    .padding(.horizontal, 24)
    .padding(.top, 20)
  }

  private func handoffChoiceView(info: HostInfo, controllerName: String) -> some View {
    let peerClaim = claimSync?.activePeerClaim(forHostKey: session.mac.key, controllerName: controllerName)
    let activeApp = peerClaim?.appName

    return VStack(spacing: 20) {
      Image(systemName: "person.2.fill")
        .font(.system(size: 46))
        .foregroundStyle(.blue)

      VStack(spacing: 6) {
        Text("「\(controllerName)」正在远控「\(info.computerName)」")
          .font(.title3.bold())
          .multilineTextAlignment(.center)
        if let activeApp, !activeApp.isEmpty {
          Text("对方当前正在操作「\(activeApp)」，请选择接入方式")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        } else {
          Text("该 Mac 已有另一台设备处于远控中，请选择接入方式")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
      }

      VStack(spacing: 12) {
        Button {
          session.chooseTakeover()
        } label: {
          HStack(spacing: 14) {
            Image(systemName: "arrow.triangle.swap")
              .font(.title2.weight(.semibold))
              .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
              Text("接管远控")
                .font(.headline)
              Text(activeApp.map { "直接接管「\(controllerName)」正在远控的「\($0)」" } ?? "直接接管上一个设备当前正在远控的软件画面")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.leading)
            }
            Spacer()
            Image(systemName: "chevron.right")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.white.opacity(0.8))
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.blue, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .foregroundStyle(.white)
        }
        .buttonStyle(.plain)

        Button {
          let excluded = peerClaim.map {
            HostSession.AssistExcludedApp(appName: $0.appName, appPath: $0.appPath)
          }
          session.chooseAssist(excludedApp: excluded)
        } label: {
          HStack(spacing: 14) {
            Image(systemName: "square.grid.2x2.fill")
              .font(.title2.weight(.semibold))
              .foregroundStyle(.blue)
              .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
              Text("协助")
                .font(.headline)
                .foregroundStyle(.primary)
              Text(activeApp.map { "进入全屏应用列表另选一个软件协同（不可选「\($0)」）" } ?? "进入全屏应用列表选择一个协助软件（不可选对方当前软件）")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
            }
            Spacer()
            Image(systemName: "chevron.right")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
              .stroke(Color.primary.opacity(0.08), lineWidth: 1)
          )
        }
        .buttonStyle(.plain)
      }
      .frame(maxWidth: 460)
    }
    .padding(.horizontal, 24)
    .padding(.top, 28)
  }
}
