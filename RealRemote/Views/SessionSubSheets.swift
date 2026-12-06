import PinnaceCore
import SwiftUI

// MARK: - 1. 连接信息弹窗

struct ConnectionInfoSheet: View {
  @Bindable var model: AppModel
  @Bindable var session: HostSession
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section("链路状态") {
          row("主机名称", session.mac.displayName)
          row("传输协议", session.carrier == .quic ? "QUIC (TLS 1.3 · X25519MLKEM768)" : "TCP Stream (TLS 1.3 · X25519MLKEM768)")
          row("连接路径", pathLabel(session.pathKind))
          row("往返延迟 (RTT)", session.rttMs > 0 ? "\(session.rttMs) ms" : "—")
          if let bottle = session.bottleText {
            row("握手签名", bottle)
          }
        }

        Section("音视频流") {
          if let quality = session.streamQuality {
            row("分辨率", "\(quality.size.width) × \(quality.size.height)")
            row("帧率", "\(quality.fps) fps")
            row("当前码率", "\(quality.bitrate / 1000) kbps")
            row("色度 / 动态范围", "\(quality.fullChroma ? "4:4:4" : "4:2:0") · \(quality.hdr ? "HDR (HLG)" : "SDR")")
          }
          row("视频编码", session.videoCodec == .hevc ? "HEVC (H.265)" : "H.264")
          row("音频编码", session.audioCodec == .aacEld ? "AAC-ELD 48kHz" : "Opus")
          row("已收/已解/关键帧", "\(model.videoController.receivedPacketCount) / \(model.videoController.decodedFrameCount) / \(model.videoController.keyframeCount)")
          if let err = model.videoController.lastDecodeError {
            row("解码告警", err)
          }
        }

        Section("流量统计") {
          row("本次下行", TrafficTracker.formatBytes(model.traffic.sessionRxBytes))
          row("本次上行", TrafficTracker.formatBytes(model.traffic.sessionTxBytes))
          row("历史累计", TrafficTracker.formatBytes(model.traffic.totalBytes))
        }
      }
      .navigationTitle("连接信息")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func row(_ title: String, _ value: String) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(value)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
    }
  }

  private func pathLabel(_ kind: PathKind) -> String {
    switch kind {
    case .direct: "直连"
    case .lan: "局域网直连"
    case .punched: "P2P 打洞直连"
    case .peerRelay: "Tailscale 对等中继"
    case .relayed: "中继转发 (DERP / TURN)"
    case .unknown: "未知"
    }
  }
}

// MARK: - 2. 原生菜单栏弹窗

struct MenuBarSheet: View {
  @Bindable var session: HostSession
  @Environment(\.dismiss) private var dismiss

  @State private var selectedMenuIndex: Int?

  var body: some View {
    NavigationStack {
      Group {
        if let bar = session.menuBar, !bar.titles.isEmpty {
          List {
            if let selected = selectedMenuIndex {
              Section {
                Button {
                  selectedMenuIndex = nil
                } label: {
                  Label("返回顶级菜单", systemImage: "chevron.left")
                }
              }
              if let items = session.openMenus[selected] {
                Section(bar.titles[safe: selected] ?? "菜单") {
                  ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    menuItemRow(item, pid: bar.pid, path: [selected, idx])
                  }
                }
              } else if let err = session.menuError {
                Section {
                  VStack(alignment: .leading, spacing: 8) {
                    Text(err)
                      .font(.subheadline)
                      .foregroundStyle(.secondary)
                    Button("重新读取菜单") {
                      session.fetchMenu(pid: bar.pid, index: selected)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                  }
                  .padding(.vertical, 6)
                }
              } else {
                Section {
                  HStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取「\(bar.titles[safe: selected] ?? "菜单")」…")
                      .foregroundStyle(.secondary)
                  }
                }
              }
            } else {
              Section(bar.appName ?? "前台应用菜单栏") {
                ForEach(Array(bar.titles.enumerated()), id: \.offset) { idx, title in
                  Button {
                    selectedMenuIndex = idx
                    session.fetchMenu(pid: bar.pid, index: idx)
                  } label: {
                    HStack {
                      Text(title == "Apple" ? "" : title)
                      Spacer()
                      Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    }
                  }
                }
              }
            }
          }
        } else if let err = session.menuError {
          ContentUnavailableView {
            Label("未能读取菜单栏", systemImage: "menubar.rectangle")
          } description: {
            Text(err)
          } actions: {
            Button("重新读取") {
              selectedMenuIndex = nil
              session.fetchMenuBar()
            }
            .buttonStyle(.borderedProminent)
          }
        } else if let bar = session.menuBar, bar.titles.isEmpty {
          ContentUnavailableView {
            Label("当前窗口暂无可用菜单栏", systemImage: "menubar.rectangle")
          } description: {
            Text(bar.appName.map { "「\($0)」当前未提供应用菜单栏，或请先点击目标应用窗口。" } ?? "请先点击 Mac 上的目标应用窗口后再试。")
          } actions: {
            Button("重新读取") {
              selectedMenuIndex = nil
              session.fetchMenuBar()
            }
            .buttonStyle(.borderedProminent)
          }
        } else {
          VStack(spacing: 14) {
            ProgressView("读取菜单栏…")
            Button("重新请求") {
              selectedMenuIndex = nil
              session.fetchMenuBar()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        }
      }
      .navigationTitle(session.menuBar?.appName ?? "菜单栏")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            selectedMenuIndex = nil
            session.fetchMenuBar()
          } label: {
            Image(systemName: "arrow.clockwise")
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("关闭") { dismiss() }
        }
      }
    }
    .onAppear { session.fetchMenuBar() }
    .presentationDetents([.medium, .large])
  }

  private func menuItemRow(_ item: PinnaceCore.MenuItem, pid: Int32, path: [Int]) -> AnyView {
    if item.title.isEmpty {
      return AnyView(Divider())
    }
    if let sub = item.submenu, !sub.isEmpty {
      return AnyView(
        DisclosureGroup {
          ForEach(Array(sub.enumerated()), id: \.offset) { subIdx, child in
            menuItemRow(child, pid: pid, path: path + [subIdx])
          }
        } label: {
          Text(item.title)
            .foregroundStyle(item.isEnabled ? .primary : .secondary)
        }
      )
    }
    return AnyView(
      Button {
        session.pressMenuItem(pid: pid, path: path)
        dismiss()
      } label: {
        HStack {
          if let mark = item.mark, !mark.isEmpty {
            Text(mark).frame(width: 18)
          }
          Text(item.title)
          Spacer()
          if let shortcut = item.shortcut, !shortcut.isEmpty {
            Text(shortcut)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
          }
        }
      }
      .disabled(!item.isEnabled)
    )
  }
}

// MARK: - 3. 语义化 Touch Bar

struct TouchBarStripView: View {
  @Bindable var session: HostSession

  var body: some View {
    if let pid = session.touchBarPID, !session.touchBarItems.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(session.touchBarItems) { item in
            switch item {
            case .buttons(let buttons):
              HStack(spacing: 4) {
                ForEach(buttons) { btn in
                  touchBarButtonView(btn, pid: pid)
                }
              }
              .padding(3)
              .background(Color.white.opacity(0.08), in: Capsule())

            case .scrubber(_, let items):
              HStack(spacing: 6) {
                ForEach(items) { btn in
                  touchBarButtonView(btn, pid: pid)
                }
              }

            case .slider(let slider):
              HStack(spacing: 6) {
                if let title = slider.title {
                  Text(title).font(.caption2).foregroundStyle(.secondary)
                }
                Slider(
                  value: Binding(
                    get: { slider.value },
                    set: { session.setTouchBarValue(pid: pid, path: slider.path, value: $0) }
                  ),
                  in: 0...1
                )
                .frame(width: 110)
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 4)
              .background(Color.white.opacity(0.1), in: Capsule())
            }
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
      }
      .background(.ultraThinMaterial)
    }
  }

  private func touchBarButtonView(_ btn: TouchBarButton, pid: Int32) -> some View {
    Button {
      session.pressTouchBarItem(pid: pid, path: btn.path)
    } label: {
      HStack(spacing: 4) {
        if let color = btn.color {
          Circle()
            .fill(Color(
              red: Double((color >> 16) & 0xFF) / 255,
              green: Double((color >> 8) & 0xFF) / 255,
              blue: Double(color & 0xFF) / 255
            ))
            .frame(width: 12, height: 12)
        }
        if let symbol = btn.symbol, !symbol.isEmpty {
          Image(systemName: symbol)
            .font(.caption)
        }
        if let title = btn.title, !title.isEmpty {
          Text(title)
            .font(.caption.weight(.medium))
            .lineLimit(1)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(btn.isSelected ? Color.blue : Color.white.opacity(0.12), in: Capsule())
      .foregroundStyle(.white)
    }
    .buttonStyle(.plain)
    .disabled(!btn.isEnabled)
  }
}

// MARK: - 4. Codex 伴随面板（不触发 Mac 隐私黑屏）

struct CodexCompanionView: View {
  @Bindable var model: AppModel
  @Bindable var session: HostSession
  let onSwitchToDesktop: () -> Void
  let onDisconnect: () -> Void

  @State private var selectedThread: SurfaceThread?
  @State private var promptInput = ""

  var body: some View {
    NavigationStack {
      Group {
        if let thread = selectedThread {
          threadDetailView(thread)
        } else {
          threadsListView
        }
      }
      .background(Color(.systemGroupedBackground))
      .navigationTitle(selectedThread?.title ?? "Codex 伴随监控")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          if selectedThread != nil {
            Button {
              if let t = selectedThread {
                session.unwatchSurfaceThread(provider: t.provider, id: t.id)
              }
              selectedThread = nil
            } label: {
              Label("线程", systemImage: "chevron.left")
            }
          } else {
            Button("返回列表") { onDisconnect() }
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("切到桌面") {
            onSwitchToDesktop()
          }
          .fontWeight(.semibold)
        }
      }
    }
    .onAppear {
      session.fetchSurfaceThreads(provider: nil)
    }
  }

  private var threadsListView: some View {
    List {
      Section {
        HStack(spacing: 10) {
          Image(systemName: "eye.slash.circle.fill")
            .font(.title2)
            .foregroundStyle(.green)
          VStack(alignment: .leading, spacing: 2) {
            Text("当前处于「无黑屏伴随模式」")
              .font(.subheadline.weight(.semibold))
            Text("Mac 未创建虚拟显示器，也不会触发隐私黑屏；您可以在电脑正常看视频的同时实时查看 Codex 进展与审批命令。")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .padding(.vertical, 4)
      }

      if let err = session.surfaceError {
        Section {
          Text(err).foregroundStyle(.orange).font(.caption)
        }
      }

      Section("进行中与最近线程") {
        if session.surfaceThreads.isEmpty {
          VStack(spacing: 10) {
            Text("暂未发现活跃的 Codex / 终端线程")
              .font(.subheadline)
              .foregroundStyle(.secondary)
            Button("刷新线程") {
              session.fetchSurfaceThreads(provider: nil)
            }
            .buttonStyle(.bordered)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 24)
        } else {
          ForEach(session.surfaceThreads, id: \.id) { thread in
            Button {
              selectedThread = thread
              session.watchSurfaceThread(provider: thread.provider, id: thread.id)
            } label: {
              VStack(alignment: .leading, spacing: 5) {
                HStack {
                  Text(thread.title.isEmpty ? thread.id : thread.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  Spacer()
                  statusBadge(session.surfaceStatusByThread[thread.id] ?? thread.status)
                }
                if let cwd = thread.cwd, !cwd.isEmpty {
                  Text(cwd)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
              }
              .padding(.vertical, 4)
            }
          }
        }
      }
    }
    .refreshable {
      session.fetchSurfaceThreads(provider: nil)
    }
  }

  private func threadDetailView(_ thread: SurfaceThread) -> some View {
    let blocks = session.surfaceBlocksByThread[thread.id] ?? []
    let status = session.surfaceStatusByThread[thread.id] ?? thread.status

    return VStack(spacing: 0) {
      HStack {
        statusBadge(status)
        Spacer()
        if case .running = status {
          Button("中断") {
            session.interruptSurfaceThread(provider: thread.provider, threadID: thread.id)
          }
          .buttonStyle(.bordered)
          .tint(.red)
          .controlSize(.small)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(Color(.secondarySystemGroupedBackground))

      if case .awaitingApproval(let approvalId, let command, let reason) = status {
        VStack(alignment: .leading, spacing: 8) {
          Text("等待审批执行命令")
            .font(.subheadline.bold())
            .foregroundStyle(.orange)
          Text(command)
            .font(.caption.monospaced())
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
          if let reason, !reason.isEmpty {
            Text(reason).font(.caption).foregroundStyle(.secondary)
          }
          HStack {
            Button("拒绝", role: .destructive) {
              session.approveSurfaceAction(provider: thread.provider, threadID: thread.id, approvalID: approvalId, allow: false)
            }
            .buttonStyle(.bordered)
            Spacer()
            Button("允许执行") {
              session.approveSurfaceAction(provider: thread.provider, threadID: thread.id, approvalID: approvalId, allow: true)
            }
            .buttonStyle(.borderedProminent)
          }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12))
      }

      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(blocks, id: \.id) { block in
              blockView(block)
                .id(block.id)
            }
          }
          .padding(16)
        }
        .onChange(of: blocks.count) { _, _ in
          if let lastID = blocks.last?.id {
            withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
          }
        }
      }

      HStack(spacing: 10) {
        TextField("继续向 Codex 发送消息…", text: $promptInput, axis: .vertical)
          .lineLimit(1...4)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

        Button {
          let text = promptInput
          promptInput = ""
          session.sendSurfacePrompt(provider: thread.provider, threadID: thread.id, text: text)
        } label: {
          Image(systemName: "arrow.up.circle.fill")
            .font(.system(size: 30))
        }
        .disabled(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .padding(12)
      .background(.ultraThinMaterial)
    }
  }

  @ViewBuilder
  private func blockView(_ block: SurfaceBlock) -> some View {
    switch block.body {
    case .input(let text):
      Text(text)
        .font(.subheadline)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .background(Color.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))

    case .markdown(let text):
      Text(text)
        .font(.subheadline)
        .textSelection(.enabled)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

    case .thought(let text):
      DisclosureGroup("思考过程") {
        Text(text)
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.caption.weight(.semibold))
      .padding(10)
      .background(Color(.secondarySystemGroupedBackground).opacity(0.7), in: RoundedRectangle(cornerRadius: 12))

    case .command(let command, _, let output, let exitCode, let isRunning):
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Label(command, systemImage: "terminal")
            .font(.caption.monospaced().weight(.semibold))
            .lineLimit(1)
          Spacer()
          if isRunning {
            ProgressView().controlSize(.mini)
          } else if let exitCode {
            Text("exit \(exitCode)")
              .font(.caption2.monospaced())
              .foregroundStyle(exitCode == 0 ? .green : .orange)
          }
        }
        if !output.isEmpty {
          Text(output.suffix(1200))
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

    case .patch(let files, let diff):
      DisclosureGroup("修改文件 (\(files.count))：\(files.joined(separator: ", "))") {
        Text(diff.prefix(2500))
          .font(.caption2.monospaced())
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.caption.weight(.medium))
      .padding(10)
      .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
  }

  @ViewBuilder
  private func statusBadge(_ status: SurfaceStatus) -> some View {
    switch status {
    case .idle:
      Label("空闲", systemImage: "circle").font(.caption).foregroundStyle(.secondary)
    case .running(let activity):
      HStack(spacing: 4) {
        ProgressView().controlSize(.mini)
        Text(activityText(activity))
          .font(.caption.weight(.medium))
          .foregroundStyle(.blue)
      }
    case .awaitingApproval:
      Label("等待审批", systemImage: "hand.raised.fill").font(.caption.weight(.semibold)).foregroundStyle(.orange)
    case .completed:
      Label("已完成", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
    case .failed(let message):
      Label(message, systemImage: "xmark.circle.fill").font(.caption).foregroundStyle(.red)
    }
  }

  private func activityText(_ activity: SurfaceActivity?) -> String {
    switch activity {
    case .thinking: "思考中…"
    case .continuing: "继续执行…"
    case .reasoning(let text): text
    case .running(let command): "运行: \(command)"
    case .editing(let files): "编辑 \(files.count) 个文件"
    case nil: "运行中…"
    }
  }
}

private extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
