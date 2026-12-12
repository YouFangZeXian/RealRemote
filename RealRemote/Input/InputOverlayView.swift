import PinnaceCore
import PinnaceProtocol
import SwiftUI
import UIKit

/// Captures touch, trackpad, scroll, pinch-to-zoom, and native keyboard/IME input over the remote video viewport.
struct InputOverlayView: View {
  let inputMode: InputMode
  let videoSize: CGSize
  let zoomToFit: Bool
  let cursorNormalized: CGPoint
  var isKeyboardBridgeActive: Bool = false
  let onCursorMoved: (CGPoint) -> Void
  let onInputEvent: (InputEvent) -> Void

  var body: some View {
    GeometryReader { proxy in
      let contentRect = computeContentRect(containerSize: proxy.size)
      ZStack(alignment: .topLeading) {
        TouchSurfaceRepresentable(
          inputMode: inputMode,
          contentRect: contentRect,
          cursorNormalized: cursorNormalized,
          isKeyboardBridgeActive: isKeyboardBridgeActive,
          onCursorMoved: onCursorMoved,
          onInputEvent: onInputEvent
        )

        if inputMode == .trackpad && contentRect.width > 0 && contentRect.height > 0 {
          TrackpadCursorView()
            .position(
              x: contentRect.minX + cursorNormalized.x * contentRect.width,
              y: contentRect.minY + cursorNormalized.y * contentRect.height
            )
            .allowsHitTesting(false)
        }
      }
    }
  }

  private func computeContentRect(containerSize: CGSize) -> CGRect {
    guard containerSize.width > 0, containerSize.height > 0 else { return .zero }
    guard videoSize.width > 0, videoSize.height > 0 else {
      return CGRect(origin: .zero, size: containerSize)
    }
    let scaleX = containerSize.width / videoSize.width
    let scaleY = containerSize.height / videoSize.height
    let scale = zoomToFit ? max(scaleX, scaleY) : min(scaleX, scaleY)
    let w = videoSize.width * scale
    let h = videoSize.height * scale
    return CGRect(
      x: (containerSize.width - w) / 2,
      y: (containerSize.height - h) / 2,
      width: w,
      height: h
    )
  }
}

private struct TrackpadCursorView: View {
  var body: some View {
    ZStack {
      Image(systemName: "cursorarrow")
        .font(.system(size: 20, weight: .bold))
        .foregroundStyle(.black)
        .offset(x: 1, y: 1)
      Image(systemName: "cursorarrow")
        .font(.system(size: 19, weight: .regular))
        .foregroundStyle(.white)
    }
    .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
  }
}

private struct TouchSurfaceRepresentable: UIViewRepresentable {
  let inputMode: InputMode
  let contentRect: CGRect
  let cursorNormalized: CGPoint
  let isKeyboardBridgeActive: Bool
  let onCursorMoved: (CGPoint) -> Void
  let onInputEvent: (InputEvent) -> Void

  func makeUIView(context: Context) -> TouchSurfaceUIView {
    TouchSurfaceUIView()
  }

  func updateUIView(_ uiView: TouchSurfaceUIView, context: Context) {
    uiView.inputMode = inputMode
    uiView.contentRect = contentRect
    uiView.cursor = cursorNormalized
    uiView.isKeyboardBridgeActive = isKeyboardBridgeActive
    uiView.onCursorMoved = onCursorMoved
    uiView.onInputEvent = onInputEvent
  }
}

final class TouchSurfaceUIView: UIView, UIGestureRecognizerDelegate {
  var inputMode: InputMode = .touchscreen
  var contentRect: CGRect = .zero
  var cursor: CGPoint = CGPoint(x: 0.5, y: 0.5)
  var isKeyboardBridgeActive = false
  var onCursorMoved: ((CGPoint) -> Void)?
  var onInputEvent: ((InputEvent) -> Void)?

  private let hardwareKeyboard = HardwareKeyboardTracker()
  private var lastPanPoint: CGPoint = .zero
  private var lastScrollPoint: CGPoint = .zero
  private var lastPinchScale: CGFloat = 1.0
  private var pressOrigin: CGPoint = .zero
  private var isPressDragging = false

  private var longPressRecognizer: UILongPressGestureRecognizer!
  private var singlePanRecognizer: UIPanGestureRecognizer!

  override var canBecomeFirstResponder: Bool {
    !isKeyboardBridgeActive
  }

  override var keyCommands: [UIKeyCommand]? {
    guard !isKeyboardBridgeActive else { return super.keyCommands }
    return HardwareKeyboardTracker.priorityNavigationKeyCommands(action: #selector(handlePriorityKeyCommand(_:))) + (super.keyCommands ?? [])
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil && !isKeyboardBridgeActive && !isFirstResponder {
      becomeFirstResponder()
    }
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesBegan(touches, with: event)
    if !isKeyboardBridgeActive && !isFirstResponder {
      becomeFirstResponder()
    }
    if inputMode == .touchscreen, let touch = touches.first {
      let pt = normalized(point: touch.location(in: self))
      onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: 0, dy: 0, phase: .momentumEnded))
    }
  }

  @objc private func handlePriorityKeyCommand(_ command: UIKeyCommand) {
    hardwareKeyboard.handlePriorityCommand(command) { [weak self] keysym, down in
      self?.onInputEvent?(.key(keysym: keysym, down: down))
    }
  }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let unhandled = hardwareKeyboard.handlePresses(
      presses,
      down: true,
      interceptPrintable: true,
      interceptNavigation: true
    ) { [weak self] keysym, down in
      self?.onInputEvent?(.key(keysym: keysym, down: down))
    }
    if !unhandled.isEmpty {
      super.pressesBegan(unhandled, with: event)
    }
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let unhandled = hardwareKeyboard.handlePresses(
      presses,
      down: false,
      interceptPrintable: true,
      interceptNavigation: true
    ) { [weak self] keysym, down in
      self?.onInputEvent?(.key(keysym: keysym, down: down))
    }
    if !unhandled.isEmpty {
      super.pressesEnded(unhandled, with: event)
    }
  }

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let unhandled = hardwareKeyboard.handlePresses(
      presses,
      down: false,
      interceptPrintable: true,
      interceptNavigation: true
    ) { [weak self] keysym, down in
      self?.onInputEvent?(.key(keysym: keysym, down: down))
    }
    if !unhandled.isEmpty {
      super.pressesCancelled(unhandled, with: event)
    }
  }

  override func resignFirstResponder() -> Bool {
    let res = super.resignFirstResponder()
    if res {
      hardwareKeyboard.releaseAll { [weak self] keysym, down in
        self?.onInputEvent?(.key(keysym: keysym, down: down))
      }
    }
    return res
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isMultipleTouchEnabled = true
    setupRecognizers()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupRecognizers() {
    let rightClickTap = UITapGestureRecognizer(target: self, action: #selector(handleRightClick(_:)))
    rightClickTap.buttonMaskRequired = .secondary
    rightClickTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    addGestureRecognizer(rightClickTap)

    let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
    doubleTap.numberOfTapsRequired = 2
    addGestureRecognizer(doubleTap)

    let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
    singleTap.numberOfTapsRequired = 1
    singleTap.require(toFail: doubleTap)
    singleTap.require(toFail: rightClickTap)
    addGestureRecognizer(singleTap)

    let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
    twoFingerTap.numberOfTouchesRequired = 2
    addGestureRecognizer(twoFingerTap)

    let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    longPress.minimumPressDuration = 0.32
    longPress.allowableMovement = 8
    longPress.delegate = self
    addGestureRecognizer(longPress)
    longPressRecognizer = longPress

    let singlePan = UIPanGestureRecognizer(target: self, action: #selector(handleSinglePan(_:)))
    singlePan.minimumNumberOfTouches = 1
    singlePan.maximumNumberOfTouches = 1
    singlePan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    singlePan.delegate = self
    addGestureRecognizer(singlePan)
    singlePanRecognizer = singlePan

    let pointerPan = UIPanGestureRecognizer(target: self, action: #selector(handlePointerDrag(_:)))
    pointerPan.minimumNumberOfTouches = 1
    pointerPan.maximumNumberOfTouches = 1
    pointerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    pointerPan.delegate = self
    addGestureRecognizer(pointerPan)

    let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
    twoFingerPan.minimumNumberOfTouches = 2
    twoFingerPan.maximumNumberOfTouches = 2
    twoFingerPan.allowedScrollTypesMask = .all
    twoFingerPan.delegate = self
    addGestureRecognizer(twoFingerPan)

    let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
    addGestureRecognizer(hover)

    let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    pinch.delegate = self
    addGestureRecognizer(pinch)
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
      || (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
  }

  private func normalized(point: CGPoint) -> CGPoint {
    let rect = contentRect.width > 0 && contentRect.height > 0 ? contentRect : bounds
    guard rect.width > 0, rect.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
    let nx = min(max((point.x - rect.minX) / rect.width, 0), 1)
    let ny = min(max((point.y - rect.minY) / rect.height, 0), 1)
    return CGPoint(x: nx, y: ny)
  }

  private func targetPoint(for gesture: UIGestureRecognizer) -> CGPoint {
    switch inputMode {
    case .touchscreen:
      return normalized(point: gesture.location(in: self))
    case .trackpad:
      return cursor
    }
  }

  private func sendClick(at pt: CGPoint, buttons: UInt8) {
    onCursorMoved?(pt)
    onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: 0))
    onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: buttons))
    onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: 0))
  }

  @objc private func handleRightClick(_ gr: UITapGestureRecognizer) {
    let pt = normalized(point: gr.location(in: self))
    sendClick(at: pt, buttons: PointerButtons.right.rawValue)
  }

  @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
    guard gr.state == .began || gr.state == .changed else { return }
    let pt = normalized(point: gr.location(in: self))
    cursor = pt
    onCursorMoved?(pt)
    onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: 0))
  }

  @objc private func handlePointerDrag(_ gr: UIPanGestureRecognizer) {
    let pt = normalized(point: gr.location(in: self))
    cursor = pt
    onCursorMoved?(pt)
    switch gr.state {
    case .began:
      onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: PointerButtons.left.rawValue))
    case .changed:
      onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: PointerButtons.left.rawValue))
    case .ended, .cancelled, .failed:
      onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: 0))
    default:
      break
    }
  }

  @objc private func handleSingleTap(_ gr: UITapGestureRecognizer) {
    let pt = targetPoint(for: gr)
    sendClick(at: pt, buttons: PointerButtons.left.rawValue)
  }

  @objc private func handleDoubleTap(_ gr: UITapGestureRecognizer) {
    let pt = targetPoint(for: gr)
    sendClick(at: pt, buttons: PointerButtons.left.rawValue)
    sendClick(at: pt, buttons: PointerButtons.left.rawValue)
  }

  @objc private func handleTwoFingerTap(_ gr: UITapGestureRecognizer) {
    let pt = targetPoint(for: gr)
    sendClick(at: pt, buttons: PointerButtons.right.rawValue)
  }

  @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
    let loc = gr.location(in: self)
    let pt = targetPoint(for: gr)
    switch gr.state {
    case .began:
      pressOrigin = loc
      isPressDragging = false
    case .changed:
      if !isPressDragging && hypot(loc.x - pressOrigin.x, loc.y - pressOrigin.y) > 7 {
        isPressDragging = true
        onCursorMoved?(pt)
        onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: 0))
        onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: PointerButtons.left.rawValue))
      } else if isPressDragging {
        onCursorMoved?(pt)
        onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: PointerButtons.left.rawValue))
      }
    case .ended:
      if isPressDragging {
        isPressDragging = false
        onCursorMoved?(pt)
        onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: 0))
      } else {
        sendClick(at: pt, buttons: PointerButtons.right.rawValue)
      }
    case .cancelled, .failed:
      if isPressDragging {
        isPressDragging = false
        onInputEvent?(.pointer(x: pt.x, y: pt.y, buttons: 0))
      }
    default:
      break
    }
  }

  @objc private func handleSinglePan(_ gr: UIPanGestureRecognizer) {
    let loc = gr.location(in: self)
    let rect = contentRect.width > 0 && contentRect.height > 0 ? contentRect : bounds
    guard rect.width > 0, rect.height > 0 else { return }

    switch inputMode {
    case .touchscreen:
      // In touchscreen mode, 1-finger pan naturally scrolls the remote page (like iOS/iPadOS touch scrolling).
      // Use long-press + drag to select text or drag windows with the left mouse button.
      let pt = normalized(point: loc)
      cursor = pt
      onCursorMoved?(pt)
      switch gr.state {
      case .began:
        lastScrollPoint = loc
        onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: 0, dy: 0, phase: .began))
      case .changed:
        let dx = (loc.x - lastScrollPoint.x) / rect.width
        let dy = (loc.y - lastScrollPoint.y) / rect.height
        lastScrollPoint = loc
        onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: dx, dy: dy, phase: .changed))
      case .ended:
        onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: 0, dy: 0, phase: .ended))
        let vel = gr.velocity(in: self)
        if hypot(vel.x, vel.y) > 120 {
          onInputEvent?(.scroll(
            x: pt.x,
            y: pt.y,
            dx: vel.x / rect.width,
            dy: vel.y / rect.height,
            phase: .momentumBegan
          ))
        }
      case .cancelled, .failed:
        onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: 0, dy: 0, phase: .ended))
      default:
        break
      }

    case .trackpad:
      switch gr.state {
      case .began:
        lastPanPoint = loc
      case .changed:
        let dx = (loc.x - lastPanPoint.x) * 1.35 / rect.width
        let dy = (loc.y - lastPanPoint.y) * 1.35 / rect.height
        lastPanPoint = loc
        cursor = CGPoint(
          x: min(max(cursor.x + dx, 0), 1),
          y: min(max(cursor.y + dy, 0), 1)
        )
        onCursorMoved?(cursor)
        onInputEvent?(.pointer(x: cursor.x, y: cursor.y, buttons: 0))
      default:
        break
      }
    }
  }

  @objc private func handleTwoFingerPan(_ gr: UIPanGestureRecognizer) {
    let loc = gr.location(in: self)
    let rect = contentRect.width > 0 && contentRect.height > 0 ? contentRect : bounds
    guard rect.width > 0, rect.height > 0 else { return }
    let pt = targetPoint(for: gr)
    switch gr.state {
    case .began:
      lastScrollPoint = loc
      onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: 0, dy: 0, phase: .began))
    case .changed:
      let dx = (loc.x - lastScrollPoint.x) / rect.width
      let dy = (loc.y - lastScrollPoint.y) / rect.height
      lastScrollPoint = loc
      onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: dx, dy: dy, phase: .changed))
    case .ended:
      onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: 0, dy: 0, phase: .ended))
      let vel = gr.velocity(in: self)
      if hypot(vel.x, vel.y) > 120 {
        onInputEvent?(.scroll(
          x: pt.x,
          y: pt.y,
          dx: vel.x / rect.width,
          dy: vel.y / rect.height,
          phase: .momentumBegan
        ))
      }
    case .cancelled, .failed:
      onInputEvent?(.scroll(x: pt.x, y: pt.y, dx: 0, dy: 0, phase: .ended))
    default:
      break
    }
  }

  @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
    let pt = targetPoint(for: gr)
    switch gr.state {
    case .began:
      lastPinchScale = gr.scale
      onInputEvent?(.magnify(x: pt.x, y: pt.y, amount: 0, phase: .began))
    case .changed:
      let delta = Double(gr.scale - lastPinchScale)
      lastPinchScale = gr.scale
      onInputEvent?(.magnify(x: pt.x, y: pt.y, amount: delta, phase: .changed))
    case .ended, .cancelled, .failed:
      onInputEvent?(.magnify(x: pt.x, y: pt.y, amount: 0, phase: .ended))
    default:
      break
    }
  }
}

/// Hidden text input bridge allowing iOS soft keyboard, Chinese/Japanese IME, and voice dictation to type directly into the Mac.
struct KeyboardBridgeRepresentable: UIViewRepresentable {
  @Binding var isFirstResponder: Bool
  let onText: (String) -> Void
  var onComposingTextChanged: ((String) -> Void)? = nil
  let onKey: (UInt32, Bool) -> Void
  let onResign: () -> Void

  func makeUIView(context: Context) -> HiddenKeyInputField {
    let field = HiddenKeyInputField()
    field.onText = onText
    field.onComposingTextChanged = onComposingTextChanged
    field.onKey = onKey
    field.onResign = onResign
    return field
  }

  func updateUIView(_ uiView: HiddenKeyInputField, context: Context) {
    uiView.onText = onText
    uiView.onComposingTextChanged = onComposingTextChanged
    uiView.onKey = onKey
    uiView.onResign = onResign
    if isFirstResponder, !uiView.isFirstResponder {
      uiView.becomeFirstResponder()
    } else if !isFirstResponder, uiView.isFirstResponder {
      _ = uiView.resignFirstResponder()
    }
  }
}

final class HiddenKeyInputField: UITextField, UITextFieldDelegate {
  var onText: ((String) -> Void)?
  var onComposingTextChanged: ((String) -> Void)?
  var onKey: ((UInt32, Bool) -> Void)?
  var onResign: (() -> Void)?

  private let hardwareKeyboard = HardwareKeyboardTracker()

  override var keyCommands: [UIKeyCommand]? {
    // Allow hardware arrows/Tab to navigate IME candidates while composing CJK text
    guard markedTextRange == nil else { return super.keyCommands }
    return HardwareKeyboardTracker.priorityNavigationKeyCommands(action: #selector(handlePriorityKeyCommand(_:))) + (super.keyCommands ?? [])
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    delegate = self
    autocorrectionType = .default
    autocapitalizationType = .none
    spellCheckingType = .default
    returnKeyType = .default
    tintColor = .clear
    textColor = .clear
    backgroundColor = .clear
    addTarget(self, action: #selector(editingChanged), for: .editingChanged)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  @objc private func handlePriorityKeyCommand(_ command: UIKeyCommand) {
    guard markedTextRange == nil else { return }
    hardwareKeyboard.handlePriorityCommand(command) { [weak self] keysym, down in
      self?.onKey?(keysym, down)
    }
  }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let unhandled = hardwareKeyboard.handlePresses(
      presses,
      down: true,
      interceptPrintable: false,
      interceptNavigation: markedTextRange == nil
    ) { [weak self] keysym, down in
      self?.onKey?(keysym, down)
    }
    if !unhandled.isEmpty {
      super.pressesBegan(unhandled, with: event)
    }
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let unhandled = hardwareKeyboard.handlePresses(
      presses,
      down: false,
      interceptPrintable: false,
      interceptNavigation: markedTextRange == nil
    ) { [weak self] keysym, down in
      self?.onKey?(keysym, down)
    }
    if !unhandled.isEmpty {
      super.pressesEnded(unhandled, with: event)
    }
  }

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let unhandled = hardwareKeyboard.handlePresses(
      presses,
      down: false,
      interceptPrintable: false,
      interceptNavigation: markedTextRange == nil
    ) { [weak self] keysym, down in
      self?.onKey?(keysym, down)
    }
    if !unhandled.isEmpty {
      super.pressesCancelled(unhandled, with: event)
    }
  }

  override func deleteBackward() {
    if (text ?? "").isEmpty {
      onKey?(Keysym.backSpace, true)
      onKey?(Keysym.backSpace, false)
    }
    super.deleteBackward()
  }

  func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
    if string == "\n" {
      onKey?(Keysym.returnKey, true)
      onKey?(Keysym.returnKey, false)
      return false
    }
    return true
  }

  @objc private func editingChanged() {
    if markedTextRange != nil {
      onComposingTextChanged?(text ?? "")
      return
    }
    onComposingTextChanged?("")
    guard let committed = text, !committed.isEmpty else { return }
    text = ""
    onText?(committed)
  }

  override func resignFirstResponder() -> Bool {
    let res = super.resignFirstResponder()
    if res {
      text = ""
      onComposingTextChanged?("")
      hardwareKeyboard.releaseAll { [weak self] keysym, down in
        self?.onKey?(keysym, down)
      }
      onResign?()
    }
    return res
  }
}

/// Shared hardware/Bluetooth keyboard translator so both the canvas view (no soft keyboard bar)
/// and the text input bridge forward navigation arrows, modifiers, and shortcuts identically.
@MainActor
private final class HardwareKeyboardTracker {
  private var activeKeysyms: Set<UInt32> = []

  static func priorityNavigationKeyCommands(action: Selector) -> [UIKeyCommand] {
    let inputs = [
      UIKeyCommand.inputUpArrow,
      UIKeyCommand.inputDownArrow,
      UIKeyCommand.inputLeftArrow,
      UIKeyCommand.inputRightArrow,
      UIKeyCommand.inputHome,
      UIKeyCommand.inputEnd,
      UIKeyCommand.inputPageUp,
      UIKeyCommand.inputPageDown,
      UIKeyCommand.inputDelete,
      UIKeyCommand.inputEscape,
    ]
    let modifierSets: [UIKeyModifierFlags] = [
      [],
      .shift,
      .alternate,
      .command,
      .control,
      [.shift, .alternate],
      [.shift, .command],
      [.shift, .control],
      [.alternate, .command],
      [.control, .alternate],
      [.shift, .alternate, .command],
    ]
    var commands: [UIKeyCommand] = []
    commands.reserveCapacity(inputs.count * modifierSets.count)
    for input in inputs {
      for mods in modifierSets {
        let cmd = UIKeyCommand(input: input, modifierFlags: mods, action: action)
        cmd.wantsPriorityOverSystemBehavior = true
        commands.append(cmd)
      }
    }
    return commands
  }

  func handlePriorityCommand(_ command: UIKeyCommand, sendKey: (UInt32, Bool) -> Void) {
    guard let keysym = Self.keysym(forCommandInput: command.input) else { return }
    let modMapping: [(UIKeyModifierFlags, UInt32)] = [
      (.shift, Keysym.shiftLeft),
      (.control, Keysym.controlLeft),
      (.alternate, Keysym.optionLeft),
      (.command, Keysym.commandLeft),
    ]
    var temporaryMods: [UInt32] = []
    for (flag, modKeysym) in modMapping where command.modifierFlags.contains(flag) {
      let alreadyHeld = activeKeysyms.contains(modKeysym)
        || (modKeysym == Keysym.shiftLeft && activeKeysyms.contains(Keysym.shiftRight))
        || (modKeysym == Keysym.controlLeft && activeKeysyms.contains(Keysym.controlRight))
        || (modKeysym == Keysym.optionLeft && activeKeysyms.contains(Keysym.optionRight))
        || (modKeysym == Keysym.commandLeft && activeKeysyms.contains(Keysym.commandRight))
      if !alreadyHeld {
        temporaryMods.append(modKeysym)
        sendKey(modKeysym, true)
      }
    }
    sendKey(keysym, true)
    sendKey(keysym, false)
    for modKeysym in temporaryMods.reversed() {
      sendKey(modKeysym, false)
    }
  }

  func handlePresses(
    _ presses: Set<UIPress>,
    down: Bool,
    interceptPrintable: Bool,
    interceptNavigation: Bool,
    sendKey: (UInt32, Bool) -> Void
  ) -> Set<UIPress> {
    var unhandled = Set<UIPress>()
    for press in presses {
      guard let key = press.key,
            let keysym = Self.keysym(
              for: key,
              interceptPrintable: interceptPrintable,
              interceptNavigation: interceptNavigation
            )
      else {
        unhandled.insert(press)
        continue
      }
      if down {
        activeKeysyms.insert(keysym)
        sendKey(keysym, true)
      } else {
        activeKeysyms.remove(keysym)
        sendKey(keysym, false)
      }
    }
    return unhandled
  }

  func releaseAll(sendKey: (UInt32, Bool) -> Void) {
    guard !activeKeysyms.isEmpty else { return }
    let toRelease = activeKeysyms
    activeKeysyms.removeAll()
    for keysym in toRelease {
      sendKey(keysym, false)
    }
  }

  private static func keysym(forCommandInput input: String?) -> UInt32? {
    switch input {
    case UIKeyCommand.inputUpArrow: return Keysym.up
    case UIKeyCommand.inputDownArrow: return Keysym.down
    case UIKeyCommand.inputLeftArrow: return Keysym.left
    case UIKeyCommand.inputRightArrow: return Keysym.right
    case UIKeyCommand.inputHome: return Keysym.home
    case UIKeyCommand.inputEnd: return Keysym.end
    case UIKeyCommand.inputPageUp: return Keysym.pageUp
    case UIKeyCommand.inputPageDown: return Keysym.pageDown
    // UIKeyCommand.inputDelete in UIKit is "\u{8}" (Apple keyboard delete/backspace)
    case UIKeyCommand.inputDelete: return Keysym.backSpace
    case UIKeyCommand.inputEscape: return Keysym.escape
    default: return nil
    }
  }

  private static func keysym(
    for key: UIKey,
    interceptPrintable: Bool,
    interceptNavigation: Bool
  ) -> UInt32? {
    // Modifiers
    switch key.keyCode {
    case .keyboardLeftShift: return Keysym.shiftLeft
    case .keyboardRightShift: return Keysym.shiftRight
    case .keyboardLeftControl: return Keysym.controlLeft
    case .keyboardRightControl: return Keysym.controlRight
    case .keyboardLeftAlt: return Keysym.optionLeft
    case .keyboardRightAlt: return Keysym.optionRight
    case .keyboardLeftGUI: return Keysym.commandLeft
    case .keyboardRightGUI: return Keysym.commandRight
    case .keyboardCapsLock: return Keysym.capsLock
    default: break
    }

    // Navigation & Function keys (including hardware Backspace & Return when not composing IME)
    if interceptNavigation {
      switch key.keyCode {
      case .keyboardUpArrow: return Keysym.up
      case .keyboardDownArrow: return Keysym.down
      case .keyboardLeftArrow: return Keysym.left
      case .keyboardRightArrow: return Keysym.right
      case .keyboardHome: return Keysym.home
      case .keyboardEnd: return Keysym.end
      case .keyboardPageUp: return Keysym.pageUp
      case .keyboardPageDown: return Keysym.pageDown
      case .keyboardDeleteOrBackspace: return Keysym.backSpace
      case .keyboardDeleteForward: return Keysym.delete
      case .keyboardReturnOrEnter, .keypadEnter: return Keysym.returnKey
      case .keyboardEscape: return Keysym.escape
      case .keyboardTab: return Keysym.tab
      case .keyboardF1: return Keysym.f1
      case .keyboardF2: return Keysym.f2
      case .keyboardF3: return Keysym.f3
      case .keyboardF4: return Keysym.f4
      case .keyboardF5: return Keysym.f5
      case .keyboardF6: return Keysym.f6
      case .keyboardF7: return Keysym.f7
      case .keyboardF8: return Keysym.f8
      case .keyboardF9: return Keysym.f9
      case .keyboardF10: return Keysym.f10
      case .keyboardF11: return Keysym.f11
      case .keyboardF12: return Keysym.f12
      default: break
      }
    }

    let hasShortcutModifiers = !key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty
    guard interceptPrintable || hasShortcutModifiers else { return nil }

    switch key.keyCode {
    case .keyboardDeleteOrBackspace: return Keysym.backSpace
    case .keyboardReturnOrEnter, .keypadEnter: return Keysym.returnKey
    case .keyboardSpacebar: return 0x20
    default:
      if let scalar = key.charactersIgnoringModifiers.unicodeScalars.first {
        return Keysym.forScalar(scalar)
      }
      return nil
    }
  }
}
