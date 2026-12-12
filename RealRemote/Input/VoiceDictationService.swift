import AVFoundation
import Foundation
import Observation
import Speech

/// On-demand speech-to-text service for remote Mac input.
/// Supports both tap-to-toggle continuous dictation and press-and-hold (with slide-up-to-cancel).
@MainActor
@Observable
final class VoiceDictationService {
  enum Mode: Equatable {
    case idle
    case toggleListening
    case holdListening
  }

  private(set) var mode: Mode = .idle
  private(set) var liveTranscript: String = ""
  private(set) var errorMessage: String?
  var isCancellingHold = false

  var isListening: Bool { mode != .idle }

  @ObservationIgnored private var audioEngine: AVAudioEngine?
  @ObservationIgnored private var recognizer: SFSpeechRecognizer?
  @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
  @ObservationIgnored private var silenceCommitTask: Task<Void, Never>?
  @ObservationIgnored private var committedLength = 0
  @ObservationIgnored private var onCommitText: ((String) -> Void)?
  @ObservationIgnored private var currentLocale: Locale = Locale(identifier: "zh-CN")
  @ObservationIgnored private var lastSelfCommitAt: ContinuousClock.Instant?
  @ObservationIgnored private var preferOnDevice = false
  @ObservationIgnored private var activeGeneration: UInt64 = 0

  var onWillStart: (() -> Void)?
  var onDidStop: (() -> Void)?

  init() {
    recognizer = Self.makeRecognizer(for: currentLocale)
  }

  func setLocale(_ locale: Locale) {
    guard locale.identifier != currentLocale.identifier else { return }
    currentLocale = locale
    preferOnDevice = false
    recognizer = Self.makeRecognizer(for: locale)
  }

  private static func makeRecognizer(for locale: Locale) -> SFSpeechRecognizer? {
    if let direct = SFSpeechRecognizer(locale: locale) {
      return direct
    }
    let normalized = locale.identifier.replacingOccurrences(of: "_", with: "-")
    if let fallback = SFSpeechRecognizer(locale: Locale(identifier: normalized)) {
      return fallback
    }
    return SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) ?? SFSpeechRecognizer()
  }

  func toggle(onCommit: @escaping (String) -> Void) {
    if isListening {
      stop(commitPending: true)
    } else {
      start(mode: .toggleListening, onCommit: onCommit)
    }
  }

  func beginHold(onCommit: @escaping (String) -> Void) {
    isCancellingHold = false
    if isListening {
      stop(commitPending: true)
    }
    start(mode: .holdListening, onCommit: onCommit)
  }

  func endHold() {
    guard mode == .holdListening else { return }
    let shouldCommit = !isCancellingHold
    isCancellingHold = false
    stop(commitPending: shouldCommit)
  }

  /// Called whenever the Mac text focus or pointer click location changes so text spoken before the switch
  /// stays at the previous position and new speech starts cleanly at the new position.
  func handleInputPositionChanged() {
    guard isListening else { return }
    if let lastSelfCommitAt, lastSelfCommitAt.duration(to: .now) < .milliseconds(900) {
      return
    }
    flushPendingSegment()
    restartRecognitionBufferIfNeeded()
  }

  func stop(commitPending: Bool, clearError: Bool = true) {
    silenceCommitTask?.cancel()
    silenceCommitTask = nil
    activeGeneration &+= 1

    if commitPending {
      flushPendingSegment()
    }

    tearDownAudioAndTask()
    liveTranscript = ""
    committedLength = 0
    if clearError {
      errorMessage = nil
    }
    mode = .idle
    onDidStop?()
  }

  private func start(mode: Mode, onCommit: @escaping (String) -> Void) {
    self.onCommitText = onCommit
    self.errorMessage = nil
    self.liveTranscript = ""
    self.committedLength = 0
    self.preferOnDevice = false
    self.mode = mode
    activeGeneration &+= 1
    let startGen = activeGeneration

    Task {
      let authorized = await requestPermissions()
      guard self.activeGeneration == startGen, self.mode == mode else { return }
      guard authorized.speech else {
        self.errorMessage = "请在系统设置中允许「语音识别」权限（并确保键盘已开启听写）"
        self.stop(commitPending: false, clearError: false)
        return
      }
      guard authorized.mic else {
        self.errorMessage = "请在系统设置中允许「麦克风」权限"
        self.stop(commitPending: false, clearError: false)
        return
      }
      do {
        try startAudioEngineRecognition()
      } catch {
        self.errorMessage = "语音识别启动失败：\(error.localizedDescription)"
        self.stop(commitPending: false, clearError: false)
      }
    }
  }

  private func requestPermissions() async -> (speech: Bool, mic: Bool) {
    let speechOK = await Self.requestSpeechAuthorization()
    let micOK = await Self.requestMicAuthorization()
    return (speechOK, micOK)
  }

  nonisolated private static func requestSpeechAuthorization() async -> Bool {
    await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { status in
        continuation.resume(returning: status == .authorized)
      }
    }
  }

  nonisolated private static func requestMicAuthorization() async -> Bool {
    await withCheckedContinuation { continuation in
      AVAudioApplication.requestRecordPermission { granted in
        continuation.resume(returning: granted)
      }
    }
  }

  private func startAudioEngineRecognition() throws {
    tearDownAudioAndTask()
    onWillStart?()

    if recognizer == nil {
      recognizer = Self.makeRecognizer(for: currentLocale)
    }
    guard let recognizer else {
      throw NSError(domain: "RealRemote.Voice", code: -1, userInfo: [NSLocalizedDescriptionKey: "当前设备不支持该语言的语音识别"])
    }
    if !recognizer.isAvailable && !recognizer.supportsOnDeviceRecognition {
      throw NSError(domain: "RealRemote.Voice", code: -1, userInfo: [NSLocalizedDescriptionKey: "语音识别服务暂不可用，请检查网络或开启系统听写"])
    }

    let audioSession = AVAudioSession.sharedInstance()
    do {
      try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
    } catch {
      try audioSession.setCategory(.record, mode: .default)
    }
    try audioSession.setActive(true)

    guard audioSession.isInputAvailable else {
      throw NSError(domain: "RealRemote.Voice", code: -2, userInfo: [NSLocalizedDescriptionKey: "未检测到可用麦克风输入设备"])
    }

    let engine = AVAudioEngine()
    audioEngine = engine

    let inputNode = engine.inputNode
    let outputFormat = inputNode.outputFormat(forBus: 0)
    guard outputFormat.sampleRate > 0, outputFormat.channelCount > 0 else {
      throw NSError(domain: "RealRemote.Voice", code: -3, userInfo: [NSLocalizedDescriptionKey: "麦克风音频格式初始化失败，请重试"])
    }

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.addsPunctuation = true
    if (preferOnDevice || !recognizer.isAvailable), recognizer.supportsOnDeviceRecognition {
      request.requiresOnDeviceRecognition = true
    }
    recognitionRequest = request

    inputNode.removeTap(onBus: 0)
    Self.installInputTap(on: inputNode, format: outputFormat, request: request)

    engine.prepare()
    try engine.start()

    let generation = activeGeneration
    recognitionTask = Self.startRecognitionTask(with: recognizer, request: request) { [weak self] transcript, isFinal, error in
      guard let self, self.isListening, self.activeGeneration == generation else { return }
      if let transcript {
        let full = transcript
        if full.count >= self.committedLength {
          let startIdx = full.index(full.startIndex, offsetBy: self.committedLength)
          self.liveTranscript = String(full[startIdx...])
        } else {
          self.committedLength = 0
          self.liveTranscript = full
        }

        if isFinal {
          self.flushPendingSegment()
          if self.mode == .toggleListening {
            self.restartRecognitionBufferIfNeeded()
          }
        } else if self.mode == .toggleListening {
          self.scheduleSilenceAutoCommit()
        }
      }
      if let error, self.isListening, self.activeGeneration == generation {
        let ns = error as NSError
        // 216: cancelled during buffer restart; 1110: no speech detected during pause
        if ns.domain == "kAFAssistantErrorDomain" && (ns.code == 216 || ns.code == 1110) {
          if ns.code == 1110 && self.mode == .toggleListening {
            self.restartRecognitionBufferIfNeeded()
          }
          return
        }
        if !self.preferOnDevice && recognizer.supportsOnDeviceRecognition {
          self.preferOnDevice = true
          self.restartRecognitionBufferIfNeeded()
          return
        }
        self.errorMessage = error.localizedDescription
        self.stop(commitPending: true, clearError: false)
      }
    }
  }

  nonisolated private static func installInputTap(
    on inputNode: AVAudioInputNode,
    format: AVAudioFormat,
    request: SFSpeechAudioBufferRecognitionRequest
  ) {
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
      request?.append(buffer)
    }
  }

  nonisolated private static func startRecognitionTask(
    with recognizer: SFSpeechRecognizer,
    request: SFSpeechAudioBufferRecognitionRequest,
    onUpdate: @escaping @MainActor @Sendable (String?, Bool, Error?) -> Void
  ) -> SFSpeechRecognitionTask {
    recognizer.recognitionTask(with: request) { result, error in
      let transcript = result?.bestTranscription.formattedString
      let isFinal = result?.isFinal ?? false
      Task { @MainActor in
        onUpdate(transcript, isFinal, error)
      }
    }
  }

  private func scheduleSilenceAutoCommit() {
    silenceCommitTask?.cancel()
    silenceCommitTask = Task {
      try? await Task.sleep(for: .milliseconds(950))
      guard !Task.isCancelled, mode == .toggleListening else { return }
      flushPendingSegment()
    }
  }

  private func flushPendingSegment() {
    let text = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    committedLength += liveTranscript.count
    liveTranscript = ""
    lastSelfCommitAt = .now
    onCommitText?(text)
  }

  private func restartRecognitionBufferIfNeeded() {
    guard isListening else { return }
    committedLength = 0
    liveTranscript = ""
    do {
      try startAudioEngineRecognition()
    } catch {
      errorMessage = "语音识别重启失败：\(error.localizedDescription)"
      stop(commitPending: false, clearError: false)
    }
  }

  private func tearDownAudioAndTask() {
    if let engine = audioEngine {
      if engine.isRunning {
        engine.stop()
      }
      engine.inputNode.removeTap(onBus: 0)
      engine.reset()
      audioEngine = nil
    }
    recognitionRequest?.endAudio()
    recognitionRequest = nil
    recognitionTask?.cancel()
    recognitionTask = nil
  }
}
