import OrcaCore
import UIKit

/// The chat composer: the official card's layout (text, then + · model · … · mic · send) on a Liquid Glass
/// surface, with a send button that changes with the chat's state.
final class ChatComposerView: UIView, UITextViewDelegate, UIDropInteractionDelegate {
  enum Action: Equatable {
    case send, stop, loading, dictate
  }

  /// The text and attachments, and whether to hold them until the running turn ends (queue) rather than
  /// steer into it.
  var onSend: ((String, [OutgoingAttachment], Bool) -> Void)?
  var onStop: (() -> Void)?
  var onHeightChange: (() -> Void)?
  /// The + menu's sources: photos, the camera, files. The composer pastes on its own.
  var onPickPhotos: (() -> Void)?
  var onTakePhoto: (() -> Void)?
  var onPickFiles: (() -> Void)?
  /// An image chip was tapped: the images waiting to go, and which one.
  var onOpenImages: (([UIImage], Int) -> Void)?
  /// Something the composer can't do, said by its screen.
  var onError: ((String) -> Void)?
  var onAttachmentEdit: (() -> Void)?
  private var dictationBase = ""

  let textView = ComposerTextView()
  /// What goes with the next message, shown as chips above the text.
  private(set) var attachments: [OutgoingAttachment] = [] { didSet { drawAttachments() } }
  private let attachmentStrip = UIScrollView()
  private let attachmentRow = UIStackView()
  private let placeholder = TextLabel(size: 16, color: Palette.textMuted, lines: 1)
  private static let placeholderText = String(
    localized: "chat.composer.placeholder", defaultValue: "Ask anything, @ to mention files, / for commands")
  private var readOnlyPlaceholder: (title: String, color: UIColor)?
  private let container = UIVisualEffectView(effect: UIGlassContainerEffect())
  private let surface = UIVisualEffectView()
  private let attach = UIButton(configuration: .glass())
  private let mention = UIButton(configuration: .glass())
  let modelChip = UIButton(configuration: .glass())
  /// Where hints about sending point.
  var sendAnchor: UIView { sendButton }
  /// How full the context window is; the chat opens the breakdown from it.
  let contextRing = ContextRingButton()
  private let mic = UIButton(configuration: .plain())
  private let sendButton = SendButton()
  private var textHeight: NSLayoutConstraint!
  /// The composer: one line at rest (+, the field, the mic and send), a card with its controls row while
  /// editing or holding a draft, and, dragged up by its grabber, the whole screen for writing.
  private let row = UIStackView()
  /// The row's flexible gap; in the one-line state the field fills it, whichever controls follow.
  private let rowSpacer = UIView()
  private let grabber = UIView()
  private let grabberArea = UIView()
  private var expandedSet: [NSLayoutConstraint] = []
  private var collapsedSet: [NSLayoutConstraint] = []
  private(set) var isCollapsed = false
  /// 0 inline, 1 full screen; in between while dragged.
  private(set) var fullScreenProgress: CGFloat = 0
  private var dragStart: CGFloat = 0
  /// The tallest the field may grow, from the chat (the space above the composer).
  var fullTextHeight: (() -> CGFloat)?
  /// The full-screen progress changed: the chat dims behind it.
  var onFullScreen: ((CGFloat) -> Void)?
  private var textTop: NSLayoutConstraint!
  private var textUnderChips: NSLayoutConstraint!
  private var working = false
  private let groupPlaceholder: String?
  private var sendAvailable = true
  private var sending = false
  private var groupAttachmentNotice: String?

  init(groupPlaceholder: String? = nil) {
    self.groupPlaceholder = groupPlaceholder
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    (container.effect as? UIGlassContainerEffect)?.spacing = 8
    container.translatesAutoresizingMaskIntoConstraints = false
    let glass = UIGlassEffect(style: .regular)
    // Not interactive: an interactive glass takes the text view's long press, and with it Paste.
    glass.isInteractive = false
    surface.effect = glass
    surface.cornerConfiguration = .uniformCorners(radius: .fixed(Radius.floating))
    surface.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)
    container.contentView.addSubview(surface)

    textView.font = .systemFont(ofSize: 16)
    textView.textColor = Palette.textPrimary
    textView.backgroundColor = .clear
    // One line sits in the middle of the 32 pt field: the inset is half of what the line leaves.
    let inset = floor((32 - (UIFont.systemFont(ofSize: 16).lineHeight)) / 2)
    textView.textContainerInset = UIEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
    textView.textContainer.lineFragmentPadding = 0
    textView.isScrollEnabled = false
    textView.delegate = self
    textView.translatesAutoresizingMaskIntoConstraints = false
    textView.keyboardDismissMode = .interactive
    // A long draft must never squeeze the buttons beside the one-line field.
    textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
    placeholder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    placeholder.text = groupPlaceholder ?? Self.placeholderText
    placeholder.isUserInteractionEnabled = false

    attach.configuration?.image = Lucide.plus.image(size: 20, strokeWidth: 2)
    attach.configuration?.baseForegroundColor = Palette.textPrimary
    attach.configuration?.cornerStyle = .capsule
    attach.configuration?.contentInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
    attach.accessibilityLabel = String(localized: "chat.composer.addToMessage", defaultValue: "Add to message")
    // The system menu, grown out of the + itself; built as it opens so Paste and the panel follow the moment.
    attach.showsMenuAsPrimaryAction = true
    attach.preferredMenuElementOrder = .fixed
    attach.menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] completion in
        guard let self else { return completion([]) }
        if let groupAttachmentNotice {
          return completion([UIAction(title: groupAttachmentNotice, attributes: .disabled) { _ in }])
        }
        completion(self.attachChoices().map { choice in
          UIAction(title: choice.title, image: choice.image) { [weak self] _ in
            if choice.morphs, let self { ChatAttachMenu.lastFrame = self.attach.convert(self.attach.bounds, to: nil) }
            choice.run()
          }
        })
      }
    ])
    if groupPlaceholder == nil {
      textView.onPasteAttachments = { [weak self] providers in self?.take(providers) }
      textView.onPasteText = { [weak self] text in self?.add([AttachmentIntake.textFile(text)]) }
      addInteraction(UIDropInteraction(delegate: self))
    } else {
      mention.showsMenuAsPrimaryAction = true
      mention.accessibilityLabel = String(localized: "bots.groups.mention", defaultValue: "Mention a bot")
      textView.font = .preferredFont(forTextStyle: .body)
      textView.adjustsFontForContentSizeCategory = true
    }
    mention.isHidden = true

    attachmentStrip.showsHorizontalScrollIndicator = false
    attachmentStrip.translatesAutoresizingMaskIntoConstraints = false
    attachmentRow.spacing = Spacing.sm
    attachmentRow.alignment = .center
    attachmentRow.translatesAutoresizingMaskIntoConstraints = false
    attachmentStrip.addSubview(attachmentRow)
    attachmentStrip.isHidden = true

    modelChip.configuration?.cornerStyle = .capsule
    modelChip.configuration?.baseForegroundColor = Palette.textPrimary
    modelChip.configuration?.imagePadding = 6
    modelChip.configuration?.image = Lucide.shieldAlert.image(size: 15, strokeWidth: 2).withTintColor(Palette.statusAmber, renderingMode: .alwaysOriginal)
    modelChip.configuration?.contentInsets = .init(top: 10, leading: 12, bottom: 10, trailing: 14)
    modelChip.showsMenuAsPrimaryAction = true
    // The menu opens upward; keep the model first, as it reads.
    modelChip.preferredMenuElementOrder = .fixed
    modelChip.isHidden = true

    mic.configuration?.image = Lucide.mic.image(size: 20, strokeWidth: 2)
    mic.configuration?.baseForegroundColor = Palette.textSecondary
    mic.accessibilityLabel = String(localized: "dictation.controls.start", defaultValue: "Dictate")
    mic.addAction(UIAction { [weak self] _ in self?.toggleDictation() }, for: .primaryActionTriggered)

    sendButton.addAction(UIAction { [weak self] _ in self?.primaryTapped() }, for: .touchUpInside)
    // Holding send while the agent works offers the other way to send (MobileNativeChatSendButton.tsx).
    sendButton.addInteraction(UIContextMenuInteraction(delegate: self))

    [attach, modelChip, rowSpacer, contextRing, mention, mic, sendButton].forEach { row.addArrangedSubview($0) }
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = Spacing.sm
    row.translatesAutoresizingMaskIntoConstraints = false
    for view in [attachmentStrip, textView, placeholder, row, grabberArea] as [UIView] { surface.contentView.addSubview(view) }
    // In the one-line state the field sits inside the controls row's span; it must take its own touches.
    surface.contentView.bringSubviewToFront(textView)
    grabber.backgroundColor = Palette.textMuted.withAlphaComponent(0.5)
    grabber.layer.cornerRadius = 2.5
    grabber.translatesAutoresizingMaskIntoConstraints = false
    grabberArea.translatesAutoresizingMaskIntoConstraints = false
    grabberArea.addSubview(grabber)
    grabberArea.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
    grabberArea.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleFullScreen)))
    grabberArea.isAccessibilityElement = true
    grabberArea.accessibilityTraits = .button
    grabberArea.accessibilityLabel = String(localized: "orcaios.composer.fullScreen", defaultValue: "Full screen editor")
    textView.onHardwareReturn = { [weak self] in
      guard self?.sendButton.action == .send else { return }
      self?.send(queue: (self?.working ?? false) && SendWhileWorking.current == .queue)
    }
    // The text sits under the attachment chips when there are any.
    textTop = textView.topAnchor.constraint(equalTo: surface.contentView.topAnchor, constant: Spacing.md + 2)
    textUnderChips = textView.topAnchor.constraint(equalTo: attachmentStrip.bottomAnchor, constant: Spacing.sm)

    textHeight = textView.heightAnchor.constraint(equalToConstant: 32)
    NSLayoutConstraint.activate([
      container.topAnchor.constraint(equalTo: topAnchor),
      container.leadingAnchor.constraint(equalTo: leadingAnchor),
      container.trailingAnchor.constraint(equalTo: trailingAnchor),
      container.bottomAnchor.constraint(equalTo: bottomAnchor),
      surface.topAnchor.constraint(equalTo: container.contentView.topAnchor),
      surface.leadingAnchor.constraint(equalTo: container.contentView.leadingAnchor, constant: Spacing.md),
      surface.trailingAnchor.constraint(equalTo: container.contentView.trailingAnchor, constant: -Spacing.md),
      surface.bottomAnchor.constraint(equalTo: container.contentView.bottomAnchor, constant: -Spacing.sm),
      textTop,
      attachmentStrip.topAnchor.constraint(equalTo: surface.contentView.topAnchor, constant: Spacing.md),
      attachmentStrip.leadingAnchor.constraint(equalTo: surface.contentView.leadingAnchor, constant: Spacing.md),
      attachmentStrip.trailingAnchor.constraint(equalTo: surface.contentView.trailingAnchor, constant: -Spacing.md),
      attachmentStrip.heightAnchor.constraint(equalToConstant: 56),
      attachmentRow.leadingAnchor.constraint(equalTo: attachmentStrip.contentLayoutGuide.leadingAnchor),
      attachmentRow.trailingAnchor.constraint(equalTo: attachmentStrip.contentLayoutGuide.trailingAnchor),
      attachmentRow.topAnchor.constraint(equalTo: attachmentStrip.contentLayoutGuide.topAnchor),
      attachmentRow.bottomAnchor.constraint(equalTo: attachmentStrip.contentLayoutGuide.bottomAnchor),
      attachmentRow.heightAnchor.constraint(equalTo: attachmentStrip.frameLayoutGuide.heightAnchor),
      textHeight,
      placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
      placeholder.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
      // On the first line, however tall the field grows.
      placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: textView.textContainerInset.top),
      row.leadingAnchor.constraint(equalTo: surface.contentView.leadingAnchor, constant: Spacing.md),
      row.trailingAnchor.constraint(equalTo: surface.contentView.trailingAnchor, constant: -Spacing.md),
      row.bottomAnchor.constraint(equalTo: surface.contentView.bottomAnchor, constant: -Spacing.md),
      mic.widthAnchor.constraint(equalToConstant: 44),
      attach.widthAnchor.constraint(equalToConstant: 44),
      attach.heightAnchor.constraint(equalToConstant: 44),
      mic.heightAnchor.constraint(equalToConstant: 44),
      grabberArea.topAnchor.constraint(equalTo: surface.contentView.topAnchor),
      grabberArea.centerXAnchor.constraint(equalTo: surface.contentView.centerXAnchor),
      grabberArea.widthAnchor.constraint(equalToConstant: 120),
      grabberArea.heightAnchor.constraint(equalToConstant: 18),
      grabber.centerXAnchor.constraint(equalTo: grabberArea.centerXAnchor),
      grabber.topAnchor.constraint(equalTo: grabberArea.topAnchor, constant: 6),
      grabber.widthAnchor.constraint(equalToConstant: 36),
      grabber.heightAnchor.constraint(equalToConstant: 5),
    ])
    // The card: the field across the surface, its controls row under it.
    expandedSet = [
      textView.leadingAnchor.constraint(equalTo: surface.contentView.leadingAnchor, constant: Spacing.lg + 2),
      textView.trailingAnchor.constraint(equalTo: surface.contentView.trailingAnchor, constant: -Spacing.lg),
      row.topAnchor.constraint(equalTo: textView.bottomAnchor, constant: Spacing.sm),
    ]
    // At rest: one line, the field between + and the mic.
    collapsedSet = [
      textView.leadingAnchor.constraint(equalTo: attach.trailingAnchor, constant: Spacing.xs),
      textView.trailingAnchor.constraint(equalTo: rowSpacer.trailingAnchor, constant: -Spacing.xs),
      textView.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      row.topAnchor.constraint(equalTo: surface.contentView.topAnchor, constant: Spacing.sm),
    ]
    NSLayoutConstraint.activate(expandedSet)
    refresh()
    updateCollapsed(animated: false)
  }

  // MARK: Rest, card and full screen

  func showReadOnly(_ title: String, color: UIColor) {
    readOnlyPlaceholder = (title, color)
    textView.isEditable = false
    textView.isSelectable = false
    attach.isEnabled = false
    mic.isEnabled = false
    sendButton.isEnabled = false
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = title
    accessibilityTraits = .staticText
    refresh()
  }

  func textViewDidBeginEditing(_ textView: UITextView) {
    updateCollapsed(animated: true)
    if groupPlaceholder != nil { reportToken() }
  }

  func textViewDidEndEditing(_ textView: UITextView) {
    updateCollapsed(animated: true)
    if groupPlaceholder != nil {
      lastToken = nil
      onToken?(nil)
    }
  }

  /// One line when nothing is being written; the card otherwise.
  /// At rest the + is a bare glyph inside the bar; while writing it sits on its own glass.
  private func styleAttach(collapsed: Bool) {
    var configuration: UIButton.Configuration = collapsed ? .plain() : .glass()
    configuration.image = Lucide.plus.image(size: 20, strokeWidth: 2)
    configuration.baseForegroundColor = Palette.textPrimary
    configuration.cornerStyle = .capsule
    configuration.contentInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
    attach.configuration = configuration
    configuration.image = Lucide.atSign.image(size: 20, strokeWidth: 2)
    mention.configuration = configuration
  }

  private var shouldCollapse: Bool {
    !textView.isFirstResponder && fullScreenProgress == 0 && (groupPlaceholder == nil || (attachments.isEmpty && reading == 0))
  }

  private func updateCollapsed(animated: Bool) {
    // Resting means not being written in: a draft rests too, as one line of its words.
    let collapse = shouldCollapse
    guard collapse != isCollapsed || expandedSet.first?.isActive == collapse else { return }
    isCollapsed = collapse
    styleAttach(collapsed: collapse)
    let change = {
      NSLayoutConstraint.deactivate(collapse ? self.expandedSet + [self.textTop, self.textUnderChips] : self.collapsedSet)
      NSLayoutConstraint.activate(collapse ? self.collapsedSet : self.expandedSet)
      if !collapse {
        let chips = !self.attachments.isEmpty || self.reading > 0
        self.textTop.isActive = !chips
        self.textUnderChips.isActive = chips
      }
      self.modelChip.alpha = collapse ? 0 : 1
      self.grabberArea.alpha = collapse ? 0 : 1
      self.layoutIfNeeded()
      self.superview?.layoutIfNeeded()
    }
    // The chip leaves the row in the one-line state, so the field has the room.
    modelChip.isHidden = collapse || modelChip.menu == nil
    refresh()
    if animated { UIView.animate(withDuration: 0.24, delay: 0, options: .curveEaseOut, animations: change) } else { change() }
    refresh()
    onHeightChange?()
  }

  @objc private func toggleFullScreen() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    settleFullScreen(fullScreenProgress < 0.5)
  }

  @objc private func dragged(_ pan: UIPanGestureRecognizer) {
    let range = max(1, fullHeight - inlineHeight)
    switch pan.state {
    case .began:
      dragStart = fullScreenProgress
    case .changed:
      let progress = min(1, max(0, dragStart - pan.translation(in: self).y / range))
      setFullScreen(progress)
    case .ended, .cancelled:
      let velocity = pan.velocity(in: self).y
      let dragged = pan.translation(in: self).y
      // Pulled down from the inline card: put the keyboard away.
      if dragStart == 0, dragged > 60 {
        settleFullScreen(false)
        textView.resignFirstResponder()
        return
      }
      settleFullScreen(abs(velocity) > 600 ? velocity < 0 : fullScreenProgress > 0.5)
    default: break
    }
  }

  private var inlineHeight: CGFloat { (textView.font?.lineHeight ?? 20) * 6 + 8 }
  private var fullHeight: CGFloat { max(inlineHeight, fullTextHeight?() ?? inlineHeight) }

  private func setFullScreen(_ progress: CGFloat) {
    fullScreenProgress = progress
    textView.isScrollEnabled = true
    textHeight.constant = max(32, fittingHeight(capped: inlineHeight)) + (fullHeight - max(32, fittingHeight(capped: inlineHeight))) * progress
    onFullScreen?(progress)
    onHeightChange?()
    superview?.layoutIfNeeded()
  }

  private func settleFullScreen(_ full: Bool) {
    if full, !textView.isFirstResponder { textView.becomeFirstResponder() }
    UIView.animate(springDuration: 0.42, bounce: 0) {
      self.setFullScreen(full ? 1 : 0)
    } completion: { _ in
      if !full { self.refresh() }
    }
  }

  private func fittingHeight(capped: CGFloat) -> CGFloat {
    let width = max(textView.bounds.width, 100)
    return min(ceil(textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height), capped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The model chip's label and menu, from the session's options.
  /// "Opus 5.5 Med": the model in the primary colour, its effort muted, as the official chip.
  func setModel(title: String?, detail: String? = nil, menu: UIMenu?) {
    modelChip.isHidden = title == nil || isCollapsed
    var configuration = modelChip.configuration
    configuration?.attributedTitle = title.map {
      var text = AttributedString($0, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: Palette.textPrimary]))
      if let detail {
        text += AttributedString(" \(detail)", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15), .foregroundColor: Palette.textMuted]))
      }
      return text
    }
    modelChip.configuration = configuration
    modelChip.menu = menu
  }

  func setWorking(_ working: Bool) {
    self.working = working
    refresh()
  }

  func setGroupSendState(available: Bool, sending: Bool) {
    guard sendAvailable != available || self.sending != sending else { return }
    sendAvailable = available
    self.sending = sending
    // A draft remains editable while offline and stays in the field until acknowledged.
    textView.isEditable = !sending
    attach.isEnabled = !sending
    mention.isEnabled = !sending
    refresh()
  }

  func setGroupAttachmentNotice(_ message: String?) { groupAttachmentNotice = message }

  func setMentionMenu(_ menu: UIMenu?) {
    mention.menu = menu
    mention.isHidden = menu == nil
  }

  func insertMention(_ name: String) {
    guard textView.isEditable else { return }
    focus()
    if let token = ComposerToken.at(draftText, cursor: textView.selectedRange.location), case .file = token {
      complete(token, with: "@" + name)
      return
    }
    let source = draftText as NSString
    let cursor = textView.selectedRange.location
    guard cursor <= source.length else { return }
    let spacing = source.substring(to: cursor).last.map { $0.isWhitespace ? "" : " " } ?? ""
    textView.insertText("\(spacing)@\(name) ")
    textViewDidChange(textView)
  }

  func textViewDidChange(_ textView: UITextView) {
    refresh()
    reportToken()
  }

  func textViewDidChangeSelection(_ textView: UITextView) {
    reportToken()
  }

  /// A `/command` or `@mention` being typed, for the suggestion panel; nil when there is none.
  var onToken: ((ComposerToken?) -> Void)?
  private var lastToken: ComposerToken?

  private func reportToken() {
    let token = ComposerToken.at(textView.text ?? "", cursor: textView.selectedRange.location)
    guard token != lastToken else { return }
    lastToken = token
    onToken?(token)
  }

  /// Puts a picked command or file in place of the token being typed, with a space after it.
  func complete(_ token: ComposerToken, with insert: String) {
    let ns = (textView.text ?? "") as NSString
    guard NSMaxRange(token.range) <= ns.length else { return }
    let replacement = insert + " "
    textView.text = ns.replacingCharacters(in: token.range, with: replacement)
    textView.selectedRange = NSRange(location: token.range.location + (replacement as NSString).length, length: 0)
    refresh()
    reportToken()
  }

  private var currentText: String { textView.text.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func refresh() {
    // At rest a draft reads as one line (its attachments counted first), drawn by the placeholder label
    // over the field's own text, which goes clear so a tap still lands in the field.
    let summarizing = isCollapsed && (!currentText.isEmpty || !attachments.isEmpty)
    textView.textColor = summarizing ? .clear : Palette.textPrimary
    attachmentStrip.isHidden = isCollapsed || (attachments.isEmpty && (groupPlaceholder == nil || reading == 0))
    if summarizing {
      let words = currentText.replacingOccurrences(of: "\n", with: " ")
      var files = attachments.isEmpty && reading == 0 ? nil : "📎 \(attachments.count + reading)"
      if !uploadTasks.isEmpty || reading > 0 {
        files = (files ?? "") + " " + String(localized: "orcaios.composer.uploading", defaultValue: "Uploading…")
      }
      placeholder.text = [files, words.isEmpty ? nil : words].compactMap { $0 }.joined(separator: "  ")
      placeholder.textColor = Palette.textPrimary
      placeholder.isHidden = false
    } else {
      placeholder.text = readOnlyPlaceholder?.title ?? groupPlaceholder ?? Self.placeholderText
      placeholder.textColor = readOnlyPlaceholder?.color ?? Palette.textMuted
      placeholder.isHidden = !textView.text.isEmpty
    }
    let action: Action = !currentText.isEmpty || !attachments.isEmpty ? .send : working ? .stop : .dictate
    sendButton.set(sending ? .loading : action)
    // Held until every attachment is on the host.
    let waitingForUpload = action == .send && (reading > 0 || attachments.contains { $0.uploadedPath == nil })
    let unavailableGroupSend = groupPlaceholder != nil && action == .send && !sendAvailable
    sendButton.alpha = readOnlyPlaceholder != nil || waitingForUpload || (unavailableGroupSend && !sending) ? 0.4 : 1
    if groupPlaceholder != nil {
      sendButton.isEnabled = !sending && !unavailableGroupSend
      mic.isEnabled = !sending
    }
    // Full screen holds its height; the drag owns it.
    guard fullScreenProgress == 0 else { return }
    if isCollapsed != shouldCollapse {
      DispatchQueue.main.async { self.updateCollapsed(animated: true) }
    }
    if isCollapsed {
      textView.isScrollEnabled = false
      if textHeight.constant != 32 {
        textHeight.constant = 32
        onHeightChange?()
      }
      return
    }
    // Grow up to six lines, then scroll, as the official field does.
    let width = max(textView.bounds.width, 100)
    let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    let maximum = (textView.font?.lineHeight ?? 20) * 6 + 8
    let height = min(max(32, ceil(fitting)), maximum)
    textView.isScrollEnabled = fitting > maximum
    if textHeight.constant != height {
      textHeight.constant = height
      onHeightChange?()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    refresh()
  }

  private func primaryTapped() {
    switch sendButton.action {
    case .send:
      // While the agent works, a tap sends the way Settings › Chat UI says.
      send(queue: working && SendWhileWorking.current == .queue)
    case .stop:
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      sendButton.set(.loading)
      onStop?()
    case .dictate:
      toggleDictation()
    case .loading:
      break
    }
  }

  private func send(queue: Bool) {
    let text = textView.text ?? ""
    guard sendAvailable, !sending, !currentText.isEmpty || !attachments.isEmpty else { return }
    if !failedGroupUploads.isEmpty { return }
    if let waiting = attachments.first(where: { uploadTasks[$0.id] != nil }) ?? (reading > 0 ? attachments.first : nil) {
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
      onError?(String(format: String(localized: "bots.failures.attachmentUploading", defaultValue: "%1$@ is still uploading."), waiting.name))
      return
    }
    if reading > 0 { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    let outgoing = attachments
    if groupPlaceholder == nil {
      textView.text = ""
      attachments = []
      refresh()
    }
    onSend?(text, outgoing, queue)
    if fullScreenProgress > 0 { settleFullScreen(false) }
  }

  /// What is typed, unsent.
  var draftText: String { textView.text ?? "" }

  /// Puts a saved draft back, without raising the keyboard.
  func restore(text: String, attachments saved: [OutgoingAttachment]) {
    if groupPlaceholder != nil {
      let kept = Set(saved.map(\.id))
      for id in Set(uploadTasks.keys).union(failedGroupUploads).subtracting(kept) { cancelUpload(id) }
    }
    textView.text = text
    attachments = saved
    saved.forEach(startUpload)
    refresh()
  }

  /// Raises the keyboard in the field, as after choosing to quote something.
  func focus() {
    textView.becomeFirstResponder()
  }

  /// Puts text in the field (a rewound message, ready to edit), with the keyboard up.
  func setText(_ value: String) {
    textView.text = value
    refresh()
    textView.becomeFirstResponder()
  }

  // MARK: Dictation

  /// Tap to listen, tap again to stop; the words land after whatever was typed.
  private func toggleDictation() {
    let dictation = Dictation.shared
    if dictation.isListening {
      dictation.stop()
      return
    }
    dictationBase = textView.text.isEmpty || textView.text.hasSuffix(" ") || textView.text.hasSuffix("\n") ? textView.text : textView.text + " "
    setListening(true)
    Task {
      let refusal = await dictation.start(
        onText: { [weak self] text in
          guard let self else { return }
          self.textView.text = self.dictationBase + text
          self.refresh()
        },
        onEnd: { [weak self] in self?.setListening(false) })
      if let refusal {
        setListening(false)
        onError?(refusal)
      }
    }
  }

  private func setListening(_ listening: Bool) {
    mic.configuration?.image = Lucide.mic.image(size: 20, strokeWidth: 2)
    mic.configuration?.baseForegroundColor = listening ? Palette.statusRed : Palette.textSecondary
    mic.accessibilityValue = listening ? String(localized: "orcaios.dictation.listening", defaultValue: "Listening") : nil
  }

  // MARK: Attachments

  /// Uploads an attachment to the host, reporting progress; set by the chat.
  var upload: ((OutgoingAttachment, @escaping @Sendable (Double) -> Void) async throws -> String)?
  /// Attachments on their way to the host; the message can't go until they're there.
  private var uploadTasks: [UUID: Task<Void, Never>] = [:]
  private var lastGroupUpload: Task<Void, Never>?
  private var failedGroupUploads: Set<UUID> = []
  private var uploadProgress: [UUID: Float] = [:]
  private var progressViews: [UUID: UIProgressView] = [:]
  /// Picks still being read off the device (a video from Photos takes a moment), each a spinning chip.
  private var reading = 0 { didSet { drawAttachments() } }

  func add(_ new: [OutgoingAttachment]) {
    guard !new.isEmpty else { return }
    if groupPlaceholder != nil {
      guard !sending else { return }
      if let groupAttachmentNotice {
        onError?(groupAttachmentNotice)
        return
      }
      do { try BotGroupPost.validateImageLimits(attachments + new) }
      catch {
        onError?(ChatSessionModel.uploadFailure(error))
        return
      }
      onAttachmentEdit?()
    }
    attachments += new
    new.forEach(startUpload)
    refresh()
  }

  /// Shows a spinning chip while `load` reads the picked items, then adds them.
  func adding(expectedCount: Int? = nil, _ load: @escaping () async -> [OutgoingAttachment]) {
    reading += 1
    refresh()
    Task {
      let loaded = await load()
      reading -= 1
      add(loaded)
      if let expectedCount, loaded.count < expectedCount { onError?(Self.unreadableAttachment) }
      refresh()
    }
  }

  static let unreadableAttachment = String(localized: "bots.groups.attachmentUnreadable", defaultValue: "Couldn’t open the attachment. Check the file and its size, then try again.")

  private func startUpload(_ attachment: OutgoingAttachment) {
    guard attachment.uploadedPath == nil, uploadTasks[attachment.id] == nil, let upload else { return }
    let id = attachment.id
    let isGroup = groupPlaceholder != nil
    // The attachment store limits simultaneous staged uploads, including those from other rooms.
    let previous = isGroup ? lastGroupUpload : nil
    if isGroup { uploadProgress[id] = 0 }
    failedGroupUploads.remove(id)
    let task = Task { [weak self] in
      await previous?.value
      guard !Task.isCancelled, self != nil else { return }
      do {
        let path = try await upload(attachment) { [weak self] progress in
          guard isGroup else { return }
          Task { @MainActor in
            guard let self, self.uploadProgress[id] != nil else { return }
            self.uploadProgress[id] = Float(progress)
            self.progressViews[id]?.setProgress(Float(progress), animated: true)
          }
        }
        guard let self, !Task.isCancelled else { return }
        if let index = attachments.firstIndex(where: { $0.id == id }) { attachments[index].uploadedPath = path }
      } catch {
        guard let self, !Task.isCancelled else { return }
        if isGroup { failedGroupUploads.insert(id) }
        else { attachments.removeAll { $0.id == id } }
        onError?(ChatSessionModel.uploadFailure(error))
      }
      guard let self, !Task.isCancelled else { return }
      uploadTasks.removeValue(forKey: id)
      uploadProgress.removeValue(forKey: id)
      drawAttachments()
      refresh()
    }
    uploadTasks[id] = task
    if isGroup { lastGroupUpload = task }
    drawAttachments()
    refresh()
  }

  private func cancelUpload(_ id: UUID) {
    uploadTasks.removeValue(forKey: id)?.cancel()
    failedGroupUploads.remove(id)
    uploadProgress.removeValue(forKey: id)
  }

  private func retryUpload(_ attachment: OutgoingAttachment) {
    guard !sending else { return }
    if let groupAttachmentNotice {
      onError?(groupAttachmentNotice)
      return
    }
    onAttachmentEdit?()
    startUpload(attachment)
  }

  private func take(_ providers: [NSItemProvider]) {
    adding { await AttachmentIntake.load(providers) }
  }

  /// One row of the attach card.
  struct AttachChoice {
    let title: String
    let image: UIImage?
    /// Opens in place (the photo panel grows out of the +).
    var morphs = false
    let run: () -> Void
  }


  /// Camera, Photos, Files, as ChatGPT lists them; Paste when the clipboard holds something to attach.
  private func attachChoices() -> [AttachChoice] {
    var rows: [AttachChoice] = []
    if UIImagePickerController.isSourceTypeAvailable(.camera) {
      rows.append(
        AttachChoice(
          title: String(localized: "orcaios.composer.camera", defaultValue: "Take Photo"), image: UIImage(systemName: "camera")
        ) { [weak self] in self?.onTakePhoto?() })
    }
    rows.append(
      AttachChoice(
        title: String(localized: "session.nativeChatAttachActions.photos", defaultValue: "Photos"),
        image: UIImage(systemName: "photo.on.rectangle"), morphs: groupPlaceholder == nil && isCollapsed
      ) { [weak self] in self?.onPickPhotos?() })
    rows.append(
      AttachChoice(
        title: String(localized: "session.nativeChatAttachActions.files", defaultValue: "Files"), image: UIImage(systemName: "paperclip")
      ) { [weak self] in self?.onPickFiles?() })
    let pasteboard = UIPasteboard.general
    if groupPlaceholder == nil, pasteboard.hasImages || AttachmentIntake.canAttach(pasteboard.itemProviders) {
      rows.append(
        AttachChoice(
          title: String(localized: "session.accessoryKeys.pasteFromClipboard", defaultValue: "Paste from clipboard"),
          image: UIImage(systemName: "doc.on.clipboard")
        ) { [weak self] in self?.take(UIPasteboard.general.itemProviders) })
    }
    return rows
  }

  /// Where the attach card grows from.
  var attachAnchor: UIView { attach }

  private func drawAttachments() {
    progressViews.removeAll()
    attachmentRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for attachment in attachments {
      let chip = chip(for: attachment)
      if uploadTasks[attachment.id] != nil {
        let label = attachment.kind == .image
          ? String(localized: "chat.composerAttachments.uploadingImage", defaultValue: "Uploading image")
          : String(format: String(localized: "chat.composerAttachments.uploadingFile", defaultValue: "Uploading %1$@"), attachment.name)
        Self.spin(over: chip, label: label)
        if let progress = uploadProgress[attachment.id] {
          let bar = UIProgressView(progressViewStyle: .bar)
          bar.progress = progress
          bar.accessibilityLabel = label
          bar.isUserInteractionEnabled = false
          bar.translatesAutoresizingMaskIntoConstraints = false
          chip.addSubview(bar)
          NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 4),
            bar.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -4),
            bar.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -4),
          ])
          progressViews[attachment.id] = bar
        }
      }
      attachmentRow.addArrangedSubview(chip)
    }
    for _ in 0..<reading {
      let chip = UIView()
      chip.backgroundColor = Palette.bgRaised
      chip.layer.cornerRadius = Radius.control
      chip.layer.cornerCurve = .continuous
      chip.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        chip.widthAnchor.constraint(equalToConstant: 48), chip.heightAnchor.constraint(equalToConstant: 48),
      ])
      Self.spin(over: chip, label: String(localized: "chat.composerAttachments.uploadingFile", defaultValue: "Uploading %1$@")
        .replacingOccurrences(of: "%1$@", with: "").trimmingCharacters(in: .whitespaces))
      attachmentRow.addArrangedSubview(chip)
    }
    let shown = !attachments.isEmpty || reading > 0
    attachmentStrip.isHidden = !shown || isCollapsed
    if !isCollapsed {
      textTop.isActive = !shown
      textUnderChips.isActive = shown
    }
    onHeightChange?()
  }

  /// Dims a chip under a spinner while it uploads.
  private static func spin(over chip: UIView, label: String) {
    let shade = UIView()
    shade.backgroundColor = UIColor.black.withAlphaComponent(0.45)
    shade.isUserInteractionEnabled = false
    shade.translatesAutoresizingMaskIntoConstraints = false
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.color = .white
    spinner.startAnimating()
    spinner.translatesAutoresizingMaskIntoConstraints = false
    chip.addSubview(shade)
    shade.pin(to: chip)
    shade.addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: shade.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: shade.centerYAnchor),
    ])
    chip.accessibilityLabel = label
  }

  private func openImage(_ id: UUID) {
    let images = attachments.filter { $0.kind == .image }
    let decoded = images.compactMap { attachment in UIImage(data: attachment.data).map { (attachment.id, $0) } }
    guard let index = decoded.firstIndex(where: { $0.0 == id }) else { return }
    onOpenImages?(decoded.map(\.1), index)
  }

  /// A 48 pt thumbnail, or a file's name, with an x to take it back out.
  private func chip(for attachment: OutgoingAttachment) -> UIView {
    let chip = UIView()
    chip.translatesAutoresizingMaskIntoConstraints = false
    chip.backgroundColor = Palette.bgRaised
    chip.layer.cornerRadius = Radius.control
    chip.layer.cornerCurve = .continuous
    chip.clipsToBounds = true
    if let thumbnail = AttachmentIntake.thumbnail(for: attachment, maxPixel: 160) {
      let image = UIImageView(image: thumbnail)
      image.contentMode = .scaleAspectFill
      image.translatesAutoresizingMaskIntoConstraints = false
      chip.addSubview(image)
      image.pin(to: chip)
      chip.widthAnchor.constraint(equalToConstant: 48).isActive = true
      if AttachmentIntake.isVideo(attachment) {
        let play = UIImageView(image: UIImage(systemName: "play.fill"))
        play.tintColor = .white
        play.layer.shadowOpacity = 0.5
        play.layer.shadowRadius = 2
        play.layer.shadowOffset = .zero
        play.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(play)
        NSLayoutConstraint.activate([
          play.centerXAnchor.constraint(equalTo: chip.centerXAnchor), play.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
        ])
      }
      let id = attachment.id
      let open = UIButton(primaryAction: UIAction { [weak self] _ in self?.openImage(id) })
      open.accessibilityLabel = String(localized: "chat.nativeChatProse.attachedImage", defaultValue: "Attached image")
      open.translatesAutoresizingMaskIntoConstraints = false
      chip.addSubview(open)
      open.pin(to: chip)
    } else {
      let icon = LucideView(.fileText, size: 16, strokeWidth: 2, color: Palette.textSecondary)
      let name = TextLabel(attachment.name, size: 13, color: Palette.textPrimary)
      name.lineBreakMode = .byTruncatingMiddle
      let row = UIStackView(arrangedSubviews: [icon, name])
      row.spacing = 6
      row.alignment = .center
      row.translatesAutoresizingMaskIntoConstraints = false
      chip.addSubview(row)
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 10),
        row.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -26),
        row.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
        chip.widthAnchor.constraint(lessThanOrEqualToConstant: 200),
      ])
    }
    chip.heightAnchor.constraint(equalToConstant: 48).isActive = true
    var close = UIButton.Configuration.filled()
    close.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold))
    close.baseBackgroundColor = UIColor.black.withAlphaComponent(0.6)
    close.baseForegroundColor = .white
    close.cornerStyle = .capsule
    close.contentInsets = .init(top: 4, leading: 4, bottom: 4, trailing: 4)
    let id = attachment.id
    let remove = UIButton(configuration: close, primaryAction: UIAction { [weak self] _ in
      guard let self, !sending else { return }
      if groupPlaceholder != nil { cancelUpload(id) }
      attachments.removeAll { $0.id == id }
      onAttachmentEdit?()
      refresh()
    })
    remove.accessibilityLabel = String(localized: "common.remove", defaultValue: "Remove")
    remove.translatesAutoresizingMaskIntoConstraints = false
    chip.addSubview(remove)
    NSLayoutConstraint.activate([
      remove.topAnchor.constraint(equalTo: chip.topAnchor, constant: 3),
      remove.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -3),
    ])
    if failedGroupUploads.contains(id) {
      var warning = close
      warning.image = UIImage(systemName: "arrow.clockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16))
      warning.baseBackgroundColor = Palette.statusRed
      let retry = UIButton(configuration: warning, primaryAction: UIAction { [weak self] _ in self?.retryUpload(attachment) })
      retry.accessibilityLabel = String(localized: "bots.groups.retryAttachment", defaultValue: "Retry attachment upload")
      retry.translatesAutoresizingMaskIntoConstraints = false
      chip.addSubview(retry)
      NSLayoutConstraint.activate([
        retry.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 3),
        retry.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -3),
      ])
    }
    return chip
  }

  // MARK: Drop

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    AttachmentIntake.canAttach(session.items.map(\.itemProvider))
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    UIDropProposal(operation: .copy)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    take(session.items.map(\.itemProvider))
  }
}

/// The send button: a 30 pt circle in a 44 pt target, morphing between send, stop, loading and dictate.
final class SendButton: UIControl {
  private(set) var action: ChatComposerView.Action = .dictate
  private let circle = UIView()
  private let glyph = UIImageView()
  private let arc = CAShapeLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    circle.translatesAutoresizingMaskIntoConstraints = false
    circle.isUserInteractionEnabled = false
    circle.layer.cornerRadius = 15
    glyph.translatesAutoresizingMaskIntoConstraints = false
    glyph.contentMode = .center
    arc.fillColor = nil
    arc.lineWidth = 2.25
    arc.lineCap = .round
    arc.strokeColor = UIColor.white.cgColor
    addSubview(circle)
    circle.addSubview(glyph)
    circle.layer.addSublayer(arc)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 44),
      heightAnchor.constraint(equalToConstant: 44),
      circle.widthAnchor.constraint(equalToConstant: 30),
      circle.heightAnchor.constraint(equalToConstant: 30),
      circle.centerXAnchor.constraint(equalTo: centerXAnchor),
      circle.centerYAnchor.constraint(equalTo: centerYAnchor),
      glyph.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
      glyph.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
    ])
    let path = UIBezierPath(arcCenter: CGPoint(x: 15, y: 15), radius: 7.5, startAngle: 0, endAngle: .pi * 1.5, clockwise: true)
    arc.path = path.cgPath
    arc.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
    apply(.dictate, animated: false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func set(_ next: ChatComposerView.Action) {
    guard next != action else { return }
    apply(next, animated: window != nil)
  }

  private func apply(_ next: ChatComposerView.Action, animated: Bool) {
    action = next
    let changes = {
      switch next {
      case .send:
        self.circle.backgroundColor = Palette.surfaceBright
        self.glyph.image = Lucide.arrowUp.image(size: 16, strokeWidth: 2.6).withTintColor(Palette.bgBase, renderingMode: .alwaysOriginal)
      case .stop:
        self.circle.backgroundColor = Palette.surfaceBright
        self.glyph.image = UIImage(systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))?
          .withTintColor(Palette.bgBase, renderingMode: .alwaysOriginal)
      case .loading:
        self.circle.backgroundColor = .systemGray
        self.glyph.image = nil
      case .dictate:
        self.circle.backgroundColor = Palette.translucentFill
        self.glyph.image = Lucide.arrowUp.image(size: 16, strokeWidth: 2.4).withTintColor(Palette.textMuted, renderingMode: .alwaysOriginal)
      }
      self.arc.isHidden = next != .loading
    }
    accessibilityLabel =
      switch next {
      case .send: String(localized: "chat.composer.sendMessage", defaultValue: "Send message")
      case .stop: String(localized: "session.smartKeys.stop", defaultValue: "Stop")
      case .loading: String(localized: "session.terminalMoreKeys.sending", defaultValue: "Sending…")
      case .dictate: String(localized: "chat.composer.sendMessage", defaultValue: "Send message")
      }
    isEnabled = next == .send || next == .stop
    if next == .loading {
      let spin = CABasicAnimation(keyPath: "transform.rotation.z")
      spin.toValue = CGFloat.pi * 2
      spin.duration = 0.8
      spin.repeatCount = .infinity
      arc.add(spin, forKey: "spin")
    } else {
      arc.removeAllAnimations()
    }
    guard animated else {
      changes()
      return
    }
    // A cross-dissolve with a keyframe pop: down to 0.72 over the first 45%, back to identity after.
    UIView.transition(with: circle, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: changes)
    if !UIAccessibility.isReduceMotionEnabled {
      UIView.animateKeyframes(withDuration: 0.2, delay: 0, options: [.allowUserInteraction]) {
        UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.45) {
          self.circle.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        }
        UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.55) { self.circle.transform = .identity }
      }
    }
  }

}

/// The composer's text view: Paste takes images and files as attachments, and very long text as a file,
/// leaving ordinary text to the editor.
final class ComposerTextView: UITextView {
  var onPasteAttachments: (([NSItemProvider]) -> Void)?
  /// Return on a hardware keyboard sends; Shift-Return is a new line.
  var onHardwareReturn: (() -> Void)?

  override var keyCommands: [UIKeyCommand]? {
    // While an input method composes, Return is its own.
    guard markedTextRange == nil else { return nil }
    let send = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(hardwareReturn))
    send.wantsPriorityOverSystemBehavior = true
    let newline = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(hardwareNewline))
    newline.wantsPriorityOverSystemBehavior = true
    return [send, newline]
  }

  @objc private func hardwareReturn() {
    onHardwareReturn?()
  }

  @objc private func hardwareNewline() { insertText("\n") }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(paste(_:)) {
      let pasteboard = UIPasteboard.general
      return pasteboard.hasStrings || pasteboard.hasURLs
        || (onPasteAttachments != nil && (pasteboard.hasImages || AttachmentIntake.canAttach(pasteboard.itemProviders)))
    }
    return super.canPerformAction(action, withSender: sender)
  }

  override func paste(_ sender: Any?) {
    let pasteboard = UIPasteboard.general
    let providers = pasteboard.itemProviders
    if let onPasteAttachments, AttachmentIntake.canAttach(providers) {
      onPasteAttachments(providers)
      return
    }
    if let onPasteText, let text = pasteboard.string, AttachmentIntake.shouldPromotePastedText(text) {
      onPasteText(text)
      return
    }
    super.paste(sender)
  }

  /// Text long enough to flood the composer, which goes as a file instead.
  var onPasteText: ((String) -> Void)?
}

extension ChatComposerView: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
    -> UIContextMenuConfiguration?
  {
    guard working, sendButton.action == .send else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      let steer = UIAction(
        title: String(localized: "chat.composer.sendSteer", defaultValue: "Steer"),
        subtitle: String(localized: "chat.composer.sendSteerHint", defaultValue: "Goes into what the agent is doing now"),
        image: Lucide.cornerDownRight.image(size: 18)
      ) { _ in self?.send(queue: false) }
      let queue = UIAction(
        title: String(localized: "chat.composer.sendQueue", defaultValue: "Queue"),
        subtitle: String(localized: "chat.composer.sendQueueHint", defaultValue: "Runs after the current turn"),
        image: Lucide.listEnd.image(size: 18)
      ) { _ in self?.send(queue: true) }
      // The tap's own way last, nearest the finger, so the hold offers the other first.
      return UIMenu(children: SendWhileWorking.current == .queue ? [steer, queue] : [queue, steer])
    })
  }
}
