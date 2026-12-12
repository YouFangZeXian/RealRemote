import AVFoundation
import Foundation
import PinnaceCore

/// Decodes and plays 48 kHz stereo AAC-ELD audio packets streamed from Pinnace Host.
@MainActor
final class AudioPlayer {
  private let engine = AVAudioEngine()
  private let playerNode = AVAudioPlayerNode()
  private var compressedFormat: AVAudioFormat?
  private var pcmFormat: AVAudioFormat?
  private var converter: AVAudioConverter?
  private var isStarted = false
  private var isPausedForDictation = false

  var isMuted: Bool = false {
    didSet {
      playerNode.volume = isMuted ? 0 : 1
    }
  }

  init() {
    var desc = AudioStreamBasicDescription(
      mSampleRate: 48000,
      mFormatID: kAudioFormatMPEG4AAC_ELD,
      mFormatFlags: 0,
      mBytesPerPacket: 0,
      mFramesPerPacket: 480,
      mBytesPerFrame: 0,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 0,
      mReserved: 0
    )
    if let compressed = AVAudioFormat(streamDescription: &desc),
       let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)
    {
      compressedFormat = compressed
      pcmFormat = pcm
      converter = AVAudioConverter(from: compressed, to: pcm)
    }
  }

  func configure(codec: PinnaceCore.AudioCodec) {
    // Only AAC-ELD is advertised in SessionOptions; reset decoder state on session start.
    _ = codec
    converter?.reset()
  }

  /// Activates the playback audio session so iOS permits Picture-in-Picture and smooth background handoff
  /// even when the stream is temporarily silent or muted.
  func prepareAudioSession() {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
    } catch {
      // Best-effort on simulator / restricted audio routes
    }
  }

  func startIfNeeded() {
    guard !isStarted, !isPausedForDictation, let pcmFormat else { return }
    do {
      prepareAudioSession()
      engine.attach(playerNode)
      engine.connect(playerNode, to: engine.mainMixerNode, format: pcmFormat)
      try engine.start()
      playerNode.volume = isMuted ? 0 : 1
      playerNode.play()
      isStarted = true
    } catch {
      // Audio playback is best-effort on simulator / restricted audio routes
    }
  }

  func pauseForDictation() {
    isPausedForDictation = true
    stop()
  }

  func resumeAfterDictation() {
    isPausedForDictation = false
  }

  func stop() {
    guard isStarted else { return }
    playerNode.stop()
    engine.stop()
    engine.detach(playerNode)
    isStarted = false
  }

  func enqueue(packetData: Data) {
    // Empty packet signals silence -> reset converter per Protocol/v1.md section 7
    guard !packetData.isEmpty else {
      converter?.reset()
      return
    }
    guard !isMuted, !isPausedForDictation else { return }
    startIfNeeded()
    guard isStarted, let compressedFormat, let pcmFormat, let converter else { return }

    let compressed = AVAudioCompressedBuffer(
      format: compressedFormat,
      packetCapacity: 1,
      maximumPacketSize: max(packetData.count, 1536)
    )
    packetData.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      memcpy(compressed.data, base, packetData.count)
    }
    compressed.byteLength = UInt32(packetData.count)
    compressed.packetCount = 1
    compressed.packetDescriptions?[0] = AudioStreamPacketDescription(
      mStartOffset: 0,
      mVariableFramesInPacket: 0,
      mDataByteSize: UInt32(packetData.count)
    )

    guard let output = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 480) else { return }
    var consumed = false
    var convError: NSError?
    let status = converter.convert(to: output, error: &convError) { _, outStatus in
      if consumed {
        outStatus.pointee = .noDataNow
        return nil
      }
      consumed = true
      outStatus.pointee = .haveData
      return compressed
    }
    if (status == .haveData || status == .inputRanDry), output.frameLength > 0 {
      playerNode.scheduleBuffer(output)
    }
  }
}
