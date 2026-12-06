import SwiftUI

@main
struct RealRemoteApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @State private var model = AppModel()

  var body: some Scene {
    WindowGroup {
      ContentRootView(model: model)
    }
  }
}

private struct ContentRootView: View {
  @Bindable var model: AppModel
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    ZStack {
      DeviceListView(model: model)

      if let session = model.activeSession {
        SessionContainerView(model: model, session: session)
          .transition(.opacity.combined(with: .scale(scale: 0.98)))
          .zIndex(10)
      }
    }
    .animation(.snappy(duration: 0.25), value: model.activeSession != nil)
    .onChange(of: scenePhase) { _, phase in
      guard let session = model.activeSession else { return }
      if phase == .background && model.settings.autoPiP && model.activeDisplayMode == .desktop {
        model.videoController.startPiP()
      } else if phase == .active {
        Task { await model.refreshReachability() }
        if case .running = session.state {
          session.requestKeyframe()
        }
      }
    }
    .alert("连接失败", isPresented: Binding(
      get: { model.connectionAlert != nil },
      set: { if !$0 { model.connectionAlert = nil } }
    )) {
      Button("确定", role: .cancel) {}
    } message: {
      Text(model.connectionAlert ?? "")
    }
  }
}
