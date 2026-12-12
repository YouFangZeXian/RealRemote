import AVFoundation
import Foundation
import Observation
import Speech

/// On-demand speech-to-text service for remote Mac input.
/// Supports both tap-to-toggle continuous dictation and press-and-hold (with slide-up-to-cancel).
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

  @ObservationIgnored private let audioEngine = AVAudioEngine()
  @ObservationIgnored private var recognizer: SFSpeechRecognizer?
  @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
  @ObservationIgnored private var silenceCommitTask: Task<Void, Never>?
  @ObservationIgnored private var committedLength = 0
  @ObservationIgnored private var onCommitText: ((String) -> Void)?
  @ObservationIgnored private var currentLocale: Locale = Locale(identifier: "zh-CN")

  var onDidStop: (() -> Void)?

  init() {
    recognizer = SFSpeechRecognizer(locale: currentLocale) ?? SFSpeechRecognizer()
  }

  func setLocale(_ locale: Locale) {
    guard locale.identifier != currentLocale.identifier else { return }
    currentLocale = locale
    recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer()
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
    flushPendingSegment()
    restartRecognitionBufferIfNeeded()
  }

  func stop(commitPending: Bool) {
    silenceCommitTask?.cancel()
    silenceCommitTask = nil

    if commitPending {
      flushPendingSegment()
    }

    tearDownAudioAndTask()
    liveTranscript = ""
    committedLength = 0
    mode = .idle
    onDidStop?()
  }

  private func start(mode: Mode, onCommit: @escaping (String) -> Void) {
    self.onCommitText = onCommit
    self.errorMessage = nil
    self.liveTranscript = ""
    self.committedLength = 0
    self.mode = mode

    Task {
      let authorized = await requestPermissions()
      guard authorized else {
        self.errorMessage = "请在系统设置中允许「麦克风」与「语音识别」权限"
        self.mode = .idle
        return
      }
      guard self.mode == mode else { return }
      do {
        try startAudioEngineRecognition()
      } catch {
        self.errorMessage = "语音识别启动失败：\(error.localizedDescription)"
        self.stop(commitPending: false)
      }
    }
  }

  private func requestPermissions() async -> Bool {
    let speechOK = await Self.requestSpeechAuthorization()
    guard speechOK else { return false }
    return await Self.requestMicAuthorization()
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

    guard let recognizer, recognizer.isAvailable else {
      throw NSError(domain: "RealRemote.Voice", code: -1, userInfo: [NSLocalizedDescriptionKey: "当前语音识别服务不可用"])
    }

    let audioSession = AVAudioSession.sharedInstance()
    try audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
    try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.addsPunctuation = true
    recognitionRequest = request

    let inputNode = audioEngine.inputNode
    let outputFormat = inputNode.outputFormat(forBus: 0)
    let tapFormat: AVAudioFormat? = (outputFormat.sampleRate > 0 && outputFormat.channelCount > 0) ? outputFormat : nil
    inputNode.removeTap(onBus: 0)
    Self.installInputTap(on: inputNode, format: tapFormat, request: request)

    audioEngine.prepare()
    try audioEngine.start()

    recognitionTask = Self.startRecognitionTask(with: recognizer, request: request) { [weak self] transcript, isFinal, error in
      guard let self, self.isListening else { return }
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
      if let error, self.isListening {
        // Ignore benign cancellation when restarting buffer on cursor change
        let ns = error as NSError
        if ns.domain != "kAFAssistantErrorDomain" || ns.code != 216 {
          self.errorMessage = error.localizedDescription
        }
      }
    }
  }

  nonisolated private static func installInputTap(
    on inputNode: AVAudioInputNode,
    format: AVAudioFormat?,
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
    onCommitText?(text)
  }

  private func restartRecognitionBufferIfNeeded() {
    guard isListening else { return }
    committedLength = 0
    liveTranscript = ""
    try? startAudioEngineRecognition()
  }

  private func tearDownAudioAndTask() {
    if audioEngine.isRunning {
      audioEngine.stop()
    }
    audioEngine.inputNode.removeTap(onBus: 0)
    audioEngine.reset()
    recognitionRequest?.endAudio()
    recognitionRequest = nil
    recognitionTask?.cancel()
    recognitionTask = nil
  }
}
