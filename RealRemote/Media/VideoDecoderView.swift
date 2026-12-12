import AVFoundation
import AVKit
import CoreMedia
import Foundation
import Observation
import os
import PinnaceCore
import PinnaceProtocol
import SwiftUI
import UIKit

private nonisolated let videoLog = Logger(subsystem: "com.realremote.app", category: "VideoDecoder")

@MainActor
@Observable
final class VideoStreamController: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
  let displayLayer = AVSampleBufferDisplayLayer()
  private(set) var pipController: AVPictureInPictureController?
  private(set) var isPiPActive = false
  private(set) var videoSize: CGSize = .zero
  private(set) var layoutRevision: Int = 0
  private(set) var decodedFrameCount: Int = 0
  private(set) var receivedPacketCount: Int = 0
  private(set) var keyframeCount: Int = 0
  private(set) var lastDecodeError: String?

  var onNeedKeyframe: (() -> Void)?
  var onPiPStopped: ((_ wasBackgrounded: Bool) -> Void)?
  var onRestoreFromPiP: (() -> Void)?

  @ObservationIgnored private var formatDescription: CMVideoFormatDescription?
  @ObservationIgnored private var currentCodec: VideoCodec = .hevc
  @ObservationIgnored private var lastParameterSignature: Data?
  @ObservationIgnored private var expectedSequence: UInt32?
  @ObservationIgnored private var awaitingKeyframe = true
  @ObservationIgnored private var lastKeyframeRequestAt: ContinuousClock.Instant?

  override init() {
    super.init()
    displayLayer.videoGravity = .resizeAspect
    displayLayer.backgroundColor = UIColor.black.cgColor
    configureTimebase()
    setupPiP()
  }

  private func configureTimebase() {
    var timebase: CMTimebase?
    let status = CMTimebaseCreateWithSourceClock(
      allocator: kCFAllocatorDefault,
      sourceClock: CMClockGetHostTimeClock(),
      timebaseOut: &timebase
    )
    if status == noErr, let timebase {
      CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
      CMTimebaseSetRate(timebase, rate: 1.0)
      displayLayer.controlTimebase = timebase
    }
  }

  private func setupPiP() {
    guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
    let source = AVPictureInPictureController.ContentSource(
      sampleBufferDisplayLayer: displayLayer,
      playbackDelegate: self
    )
    let controller = AVPictureInPictureController(contentSource: source)
    controller.delegate = self
    controller.canStartPictureInPictureAutomaticallyFromInline = false
    pipController = controller
  }

  func setAutoPiP(_ enabled: Bool) {
    pipController?.canStartPictureInPictureAutomaticallyFromInline = enabled
  }

  func startPiP() {
    guard let pipController, !pipController.isPictureInPictureActive else { return }
    pipController.startPictureInPicture()
  }

  func stopPiP() {
    guard let pipController, pipController.isPictureInPictureActive else { return }
    pipController.stopPictureInPicture()
  }

  func setCodec(_ codec: VideoCodec, preserveDisplayedImage: Bool = false) {
    currentCodec = codec
    if preserveDisplayedImage {
      prepareForReconnect()
    } else {
      reset()
    }
  }

  func reset() {
    formatDescription = nil
    lastParameterSignature = nil
    expectedSequence = nil
    awaitingKeyframe = true
    lastDecodeError = nil
    decodedFrameCount = 0
    receivedPacketCount = 0
    keyframeCount = 0
    videoSize = .zero
    displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: false)
    configureTimebase()
  }

  /// Prepares the video decoder for a seamless reconnect while keeping the last frame visible on screen.
  func prepareForReconnect() {
    formatDescription = nil
    lastParameterSignature = nil
    expectedSequence = nil
    awaitingKeyframe = true
    lastDecodeError = nil
    displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: false)
    configureTimebase()
  }

  /// Recovers the display layer after returning from background or PiP stop and requests a fresh keyframe.
  func recoverAfterForeground() {
    if displayLayer.sampleBufferRenderer.status == .failed || !isPiPActive {
      lastParameterSignature = nil
      expectedSequence = nil
      awaitingKeyframe = true
      lastDecodeError = nil
      displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: false)
      configureTimebase()
    }
    layoutRevision &+= 1
    requestKeyframeThrottled()
  }

  private func requestKeyframeThrottled() {
    let now = ContinuousClock.now
    if let last = lastKeyframeRequestAt, last.duration(to: now) < .milliseconds(500) {
      return
    }
    lastKeyframeRequestAt = now
    onNeedKeyframe?()
  }

  func enqueue(_ packet: VideoPacket) {
    receivedPacketCount += 1
    if packet.keyframe { keyframeCount += 1 }

    if displayLayer.sampleBufferRenderer.status == .failed {
      let errDesc = displayLayer.sampleBufferRenderer.error?.localizedDescription ?? "unknown"
      lastDecodeError = errDesc
      videoLog.error("DisplayLayer renderer FAILED: \(errDesc, privacy: .public)")
      displayLayer.sampleBufferRenderer.flush()
      configureTimebase()
      awaitingKeyframe = true
      requestKeyframeThrottled()
    }

    if let expected = expectedSequence, packet.sequence != expected, !packet.keyframe {
      awaitingKeyframe = true
      requestKeyframeThrottled()
      return
    }
    expectedSequence = packet.sequence &+ 1

    if awaitingKeyframe && !packet.keyframe {
      return
    }

    let units = packet.units
    guard !units.isEmpty else { return }

    var paramSets: [Data] = []
    var sliceData = Data()

    for unit in units {
      guard let first = unit.first else { continue }
      let isParam: Bool = switch currentCodec {
      case .hevc:
        ((first >> 1) & 0x3F) >= 32 && ((first >> 1) & 0x3F) <= 34
      case .h264:
        (first & 0x1F) == 7 || (first & 0x1F) == 8
      }
      if isParam {
        paramSets.append(unit)
      } else {
        var beLen = UInt32(unit.count).bigEndian
        sliceData.append(Data(bytes: &beLen, count: 4))
        sliceData.append(unit)
      }
    }

    if !paramSets.isEmpty {
      let signature = paramSets.reduce(into: Data()) { $0.append($1) }
      if signature != lastParameterSignature {
        if let newDesc = makeFormatDescription(paramSets: paramSets, codec: currentCodec) {
          formatDescription = newDesc
          lastParameterSignature = signature
          let dims = CMVideoFormatDescriptionGetDimensions(newDesc)
          let size = CGSize(width: Int(dims.width), height: Int(dims.height))
          videoLog.info("New VideoFormatDescription \(dims.width)x\(dims.height) codec=\(String(describing: self.currentCodec), privacy: .public) paramSets=\(paramSets.count)")
          if size != videoSize { videoSize = size }
        } else {
          videoLog.error("Failed to create VideoFormatDescription paramSets=\(paramSets.count)")
        }
      }
    }

    guard let formatDescription, !sliceData.isEmpty else { return }
    awaitingKeyframe = false

    guard let sampleBuffer = makeSampleBuffer(sliceData: sliceData, formatDescription: formatDescription) else {
      videoLog.error("Failed to create CMSampleBuffer")
      return
    }
    displayLayer.sampleBufferRenderer.enqueue(sampleBuffer)
    decodedFrameCount += 1
    if displayLayer.sampleBufferRenderer.status == .failed {
      let err = displayLayer.sampleBufferRenderer.error?.localizedDescription ?? "unknown"
      lastDecodeError = err
      videoLog.error("Renderer failed after enqueue #\(self.decodedFrameCount): \(err, privacy: .public)")
    } else if decodedFrameCount <= 3 {
      videoLog.info("Enqueued frame #\(self.decodedFrameCount) seq=\(packet.sequence) key=\(packet.keyframe) status=\(self.displayLayer.sampleBufferRenderer.status.rawValue)")
    }
  }

  private func makeFormatDescription(paramSets: [Data], codec: VideoCodec) -> CMVideoFormatDescription? {
    var pointers: [UnsafePointer<UInt8>] = []
    var sizes: [Int] = []
    var allocations: [UnsafeMutablePointer<UInt8>] = []
    defer { allocations.forEach { $0.deallocate() } }

    for data in paramSets {
      let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
      data.copyBytes(to: ptr, count: data.count)
      allocations.append(ptr)
      pointers.append(UnsafePointer(ptr))
      sizes.append(data.count)
    }

    var desc: CMVideoFormatDescription?
    let status: OSStatus = switch codec {
    case .hevc:
      CMVideoFormatDescriptionCreateFromHEVCParameterSets(
        allocator: kCFAllocatorDefault,
        parameterSetCount: pointers.count,
        parameterSetPointers: pointers,
        parameterSetSizes: sizes,
        nalUnitHeaderLength: 4,
        extensions: nil,
        formatDescriptionOut: &desc
      )
    case .h264:
      CMVideoFormatDescriptionCreateFromH264ParameterSets(
        allocator: kCFAllocatorDefault,
        parameterSetCount: pointers.count,
        parameterSetPointers: pointers,
        parameterSetSizes: sizes,
        nalUnitHeaderLength: 4,
        formatDescriptionOut: &desc
      )
    }
    return status == noErr ? desc : nil
  }

  private func makeSampleBuffer(sliceData: Data, formatDescription: CMVideoFormatDescription) -> CMSampleBuffer? {
    var blockBuffer: CMBlockBuffer?
    let length = sliceData.count
    let status1 = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault,
      memoryBlock: nil,
      blockLength: length,
      blockAllocator: kCFAllocatorDefault,
      customBlockSource: nil,
      offsetToData: 0,
      dataLength: length,
      flags: 0,
      blockBufferOut: &blockBuffer
    )
    guard status1 == kCMBlockBufferNoErr, let blockBuffer else { return nil }

    let status2 = sliceData.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
      return CMBlockBufferReplaceDataBytes(
        with: base,
        blockBuffer: blockBuffer,
        offsetIntoDestination: 0,
        dataLength: length
      )
    }
    guard status2 == kCMBlockBufferNoErr else { return nil }

    var sampleBuffer: CMSampleBuffer?
    var sampleSize = length
    let now = CMClockGetTime(CMClockGetHostTimeClock())
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: now, decodeTimeStamp: .invalid)
    let status3 = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault,
      dataBuffer: blockBuffer,
      formatDescription: formatDescription,
      sampleCount: 1,
      sampleTimingEntryCount: 1,
      sampleTimingArray: &timing,
      sampleSizeEntryCount: 1,
      sampleSizeArray: &sampleSize,
      sampleBufferOut: &sampleBuffer
    )
    guard status3 == noErr, let sampleBuffer else { return nil }

    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(
        dict,
        Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
      )
    }
    return sampleBuffer
  }

  // MARK: - AVPictureInPictureControllerDelegate

  nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
    Task { @MainActor in self.isPiPActive = true }
  }

  nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
    Task { @MainActor in
      self.isPiPActive = false
      self.layoutRevision &+= 1
      let wasBackgrounded = UIApplication.shared.applicationState == .background
      self.onPiPStopped?(wasBackgrounded)
    }
  }

  nonisolated func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    videoLog.error("PiP failed to start: \(error.localizedDescription, privacy: .public)")
    Task { @MainActor in
      self.isPiPActive = false
    }
  }

  nonisolated func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
  ) {
    Task { @MainActor in
      self.recoverAfterForeground()
      self.onRestoreFromPiP?()
    }
    completionHandler(true)
  }

  // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

  nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

  nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
    CMTimeRange(start: .zero, duration: .positiveInfinity)
  }

  nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
    false
  }

  nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

  nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {}
}

struct VideoLayerView: UIViewRepresentable {
  let controller: VideoStreamController
  let fillScreen: Bool

  func makeUIView(context: Context) -> VideoHostUIView {
    let view = VideoHostUIView()
    view.attach(controller.displayLayer)
    if controller.decodedFrameCount > 0 {
      controller.onNeedKeyframe?()
    }
    return view
  }

  func updateUIView(_ uiView: VideoHostUIView, context: Context) {
    _ = controller.layoutRevision
    uiView.attach(controller.displayLayer)
    controller.displayLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
    uiView.syncLayerLayout()
  }
}

final class VideoHostUIView: UIView {
  private weak var attachedLayer: AVSampleBufferDisplayLayer?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func attach(_ layer: AVSampleBufferDisplayLayer) {
    if attachedLayer !== layer || layer.superlayer !== self.layer {
      attachedLayer?.removeFromSuperlayer()
      self.layer.addSublayer(layer)
      attachedLayer = layer
    }
    setNeedsLayout()
  }

  func syncLayerLayout() {
    setNeedsLayout()
    layoutIfNeeded()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    attachedLayer?.transform = CATransform3DIdentity
    attachedLayer?.frame = bounds
    CATransaction.commit()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    attachedLayer?.transform = CATransform3DIdentity
    attachedLayer?.frame = bounds
    CATransaction.commit()
  }
}
