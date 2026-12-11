import OrcaCore
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// A room is tied to the paired host that listed it, including when another host has the same group ID.
final class BotGroupViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
  private let session: HostSession
  private let room: BotGroupRoom
  private var group: BotGroup
  private var history: BotGroupHistory?
  private var historyConnection: Date?
  private var lines: [BotGroupTranscriptRow] = []
  private var updates: Task<Void, Never>?
  private var readTask: Task<Void, Never>?
  private var readId: UUID?
  private var refreshQueued = false
  private var readError: String?
  private var sendError: String?
  private var outgoing = BotGroupOutgoing()
  private var showsEarlier = false
  private var followsTail = true
  private var updatingRows = false
  private var measuredWidth: CGFloat = 0
  private var measuredHeights: [String: CGFloat] = [:]
  private var sizingCells: [BotGroupTranscriptCell.Kind: BotGroupTranscriptCell] = [:]
  private var renderedBots: [Bot] = []
  private var attachmentSessionId: String?
  private var attachmentError: String?
  private var mentionToken: ComposerToken?
  private let links = ChatLinkHandler()
  private var resolvingPath = false
  #if DEBUG && targetEnvironment(simulator)
  private var preview = false
  private var previewOpensKeyboard = false

  func showPreview(messages: [BotGroupMessage], keyboard: Bool, atTop: Bool, attachments: [OutgoingAttachment]) {
    preview = true
    previewOpensKeyboard = keyboard
    loadViewIfNeeded()
    status.isHidden = true
    composer.setGroupSendState(available: true, sending: false)
    if !attachments.isEmpty {
      composer.setMentionMenu(UIMenu(children: [UIAction(title: "Avery") { [weak self] _ in self?.composer.insertMention("Avery") }]))
      composer.restore(text: "", attachments: attachments)
    }
    followsTail = !atTop
    reloadRows(BotGroupTranscriptRow.rows(messages: messages, replies: []), earlier: true, followTail: !atTop)
  }
  #endif

  private let table = UITableView(frame: .zero, style: .plain)
  private let status = TextLabel(size: 14, color: Palette.textSecondary, alignment: .center)
  private let composer = ChatComposerView(
    groupPlaceholder: String(localized: "bots.groups.messagePlaceholder", defaultValue: "Message the group…"))
  private let input = UIStackView()
  private let suggestions = ChatSuggestionPanel()
  private let toBottom = UIButton(configuration: .glass())
  private let dim = UIView()

  init(session: HostSession, group: BotGroup, threadId: String? = nil) {
    self.session = session
    self.group = group
    room = BotGroupRoom(groupId: group.id, threadId: threadId)
    super.init(nibName: nil, bundle: nil)
    hidesBottomBarWhenPushed = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = Palette.bgBase
    table.backgroundColor = Palette.bgBase
    table.dataSource = self
    table.delegate = self
    table.keyboardDismissMode = .interactive
    table.separatorStyle = .none
    table.estimatedRowHeight = 0
    table.contentInsetAdjustmentBehavior = .never
    table.alwaysBounceVertical = true
    table.register(UITableViewCell.self, forCellReuseIdentifier: "earlier")
    for kind in BotGroupTranscriptCell.Kind.allCases {
      table.register(BotGroupTranscriptCell.self, forCellReuseIdentifier: kind.rawValue)
    }
    table.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in self?.load() })
    status.numberOfLines = 0
    status.font = .preferredFont(forTextStyle: .footnote)
    status.adjustsFontForContentSizeCategory = true
    table.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(table)
    input.addArrangedSubview(status)
    input.addArrangedSubview(composer)
    input.axis = .vertical
    input.translatesAutoresizingMaskIntoConstraints = false
    dim.backgroundColor = .black
    dim.alpha = 0
    dim.isUserInteractionEnabled = false
    dim.translatesAutoresizingMaskIntoConstraints = false
    // Under the composer but over the transcript while using its full-screen editor.
    table.addSubview(dim)
    view.addSubview(input)
    view.addSubview(toBottom)
    view.addSubview(suggestions)
    toBottom.configuration?.image = UIImage(systemName: "arrow.down")
    toBottom.configuration?.cornerStyle = .capsule
    toBottom.accessibilityLabel = String(localized: "chat.scrollToBottom", defaultValue: "Scroll to bottom")
    toBottom.translatesAutoresizingMaskIntoConstraints = false
    toBottom.isHidden = true
    toBottom.addAction(UIAction { [weak self] _ in
      self?.followsTail = true
      self?.scrollToBottom(animated: !UIAccessibility.isReduceMotionEnabled)
    }, for: .primaryActionTriggered)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      table.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      table.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      input.topAnchor.constraint(greaterThanOrEqualTo: table.topAnchor),
      input.leadingAnchor.constraint(equalTo: table.leadingAnchor),
      input.trailingAnchor.constraint(equalTo: table.trailingAnchor),
      input.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      dim.topAnchor.constraint(equalTo: table.frameLayoutGuide.topAnchor),
      dim.leadingAnchor.constraint(equalTo: table.frameLayoutGuide.leadingAnchor),
      dim.trailingAnchor.constraint(equalTo: table.frameLayoutGuide.trailingAnchor),
      dim.bottomAnchor.constraint(equalTo: table.frameLayoutGuide.bottomAnchor),
      toBottom.bottomAnchor.constraint(equalTo: input.topAnchor, constant: -Spacing.sm),
      toBottom.trailingAnchor.constraint(equalTo: table.trailingAnchor, constant: -Spacing.lg),
      suggestions.leadingAnchor.constraint(equalTo: input.leadingAnchor),
      suggestions.trailingAnchor.constraint(equalTo: input.trailingAnchor),
      suggestions.bottomAnchor.constraint(equalTo: composer.topAnchor),
    ])
    view.keyboardLayoutGuide.usesBottomSafeArea = true
    composer.onSend = { [weak self] text, attachments, _ in self?.send(text, attachments: attachments) }
    composer.onError = { [weak self] error in
      self?.attachmentError = error
      self?.updateControls()
    }
    composer.onAttachmentEdit = { [weak self] in
      self?.attachmentError = nil
      self?.updateControls()
    }
    composer.onPickPhotos = { [weak self] in self?.pickPhotos() }
    composer.onTakePhoto = { [weak self] in self?.takePhoto() }
    composer.onPickFiles = { [weak self] in self?.pickFiles() }
    composer.onOpenImages = { [weak self] images, index in
      self?.present(ImageViewerController(sources: images.map { .image($0) }, index: index), animated: true)
    }
    composer.upload = { [weak self] attachment, progress in
      guard let self, let member = attachmentSessionId, let connectedAt = session.lastConnectedAt else {
        throw AttachmentError.unsupportedByHost
      }
      let path = try await session.api.uploadFile(attachment.data, name: attachment.name, sessionId: member, progress: progress)
      guard session.lastConnectedAt == connectedAt, attachmentSessionId == member else { throw ConnectionError.interrupted }
      return path
    }
    composer.fullTextHeight = { [weak self] in
      guard let self else { return 0 }
      let room = view.keyboardLayoutGuide.layoutFrame.minY - view.safeAreaInsets.top - Spacing.md
      return room - (composer.bounds.height - composer.textView.bounds.height)
    }
    composer.onFullScreen = { [weak self] progress in self?.dim.alpha = 0.22 * progress }
    composer.onHeightChange = { [weak self] in self?.view.setNeedsLayout() }
    composer.onToken = { [weak self] token in self?.updateMentionSuggestions(token) }
    suggestions.onPick = { [weak self] row in
      guard let self, let mentionToken else { return }
      composer.complete(mentionToken, with: row.insert)
    }
    NotificationCenter.default.addObserver(self, selector: #selector(chatTextChanged), name: ChatTextSettings.changed, object: nil)
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: BotGroupViewController, _) in
      controller.chatTextChanged()
    }
    if let cached = session.cachedBotGroupHistory(room) {
      history = cached
      group = cached.group
      renderedBots = session.bots.bots
      render(followTail: true)
    }
    updateControls()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = table.bounds.width
    // As in single chat, keep the viewport stable and inset the rows above the input.
    let bottom = max(0, table.frame.maxY - input.frame.minY + Spacing.sm)
    let insetChanged = abs(table.contentInset.bottom - bottom) > 0.5
    let previousOffset = table.contentOffset.y
    if insetChanged {
      table.contentInset.bottom = bottom
      table.verticalScrollIndicatorInsets.bottom = bottom
    }
    if width > 0, abs(width - measuredWidth) > 0.5 {
      measuredWidth = width
      reloadRows(followTail: true)
    } else if insetChanged || lastTableHeight != table.bounds.height {
      if followsTail {
        scrollToBottom(animated: false)
      } else if !table.isDragging, !table.isDecelerating {
        // A stationary reader keeps the same row and pixel offset unless the new end is nearer.
        table.layoutIfNeeded()
        table.contentOffset.y = min(max(previousOffset, -table.adjustedContentInset.top), bottomOffset)
      }
      updateBottomControl()
    }
    lastTableHeight = table.bounds.height
  }

  private var lastTableHeight: CGFloat = 0

  @objc private func chatTextChanged() {
    guard isViewLoaded else { return }
    reloadRows(followTail: true)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    #if DEBUG && targetEnvironment(simulator)
    if preview { return }
    #endif
    historyConnection = nil
    updateControls()
    let invalidations = session.botGroupUpdates(groupId: room.groupId)
    updates = Task { [weak self] in
      for await _ in invalidations { self?.load() }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if followsTail { scrollToBottom(animated: false) }
    #if DEBUG && targetEnvironment(simulator)
    if previewOpensKeyboard {
      previewOpensKeyboard = false
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
        self?.composer.setText("@Avery ")
      }
    }
    #endif
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    updates?.cancel()
    updates = nil
    cancelRead()
  }

  private func cancelRead() {
    readTask?.cancel()
    readTask = nil
    readId = nil
    refreshQueued = false
    table.refreshControl?.endRefreshing()
  }

  override func updateProperties() {
    super.updateProperties()
    updateControls()
  }

  private func updateControls() {
    #if DEBUG && targetEnvironment(simulator)
    if preview { return }
    #endif
    let connected = session.connectionState == .connected
    let unavailable = !session.isBotGroupRoomAvailable(room)
    if unavailable {
      cancelRead()
      if history != nil { clearHistory() }
    }
    updateAttachmentAvailability()
    composer.setGroupSendState(available: canSend, sending: outgoing.isSending)
    if unavailable {
      status.text = String(localized: "bots.groups.roomUnavailable", defaultValue: "This group chat is unavailable.")
    } else if !connected {
      status.text = String(localized: "bots.groups.offline", defaultValue: "Waiting for the desktop…")
    } else if let error = attachmentError ?? sendError ?? readError {
      status.text = error
    } else if history == nil {
      status.text = String(localized: "bots.groups.loading", defaultValue: "Loading messages…")
    } else {
      status.text = lines.isEmpty ? String(localized: "orcaios.session.terminalChatEmpty", defaultValue: "No messages yet") : nil
    }
    status.isHidden = status.text == nil

    let selectedThread = group.threads?.first { $0.id == room.threadId }
    title = selectedThread.map(threadTitle) ?? group.name
    let bots = session.bots.bots
    if bots != renderedBots {
      renderedBots = bots
      if !lines.isEmpty { reloadRows(followTail: true) }
    }
    let mentions = mentionChoices
    composer.setMentionMenu(unavailable || mentions.isEmpty ? nil : UIMenu(children: mentions.map { choice in
      UIAction(title: choice.title, subtitle: choice.detail, image: choice.icon.image(size: 16)) { [weak self] _ in
        self?.composer.insertMention(String(choice.insert.dropFirst()))
      }
    }))
    updateMentionSuggestions(mentionToken)
    var items: [UIBarButtonItem] = []
    if room.threadId == nil, let threads = group.threads, !threads.isEmpty {
      let threadsItem = UIBarButtonItem(image: Lucide.list.image(size: 20), style: .plain, target: nil, action: nil)
      threadsItem.menu = UIMenu(children: threads.map { thread in
        UIAction(title: threadTitle(thread)) { [weak self] _ in
          guard let self else { return }
          navigationController?.pushViewController(
            BotGroupViewController(session: session, group: group, threadId: thread.id), animated: true)
        }
      })
      threadsItem.accessibilityLabel = String(localized: "bots.groups.threads", defaultValue: "Threads")
      items.append(threadsItem)
    }
    navigationItem.rightBarButtonItems = items
  }

  private var canSend: Bool {
    guard let historyConnection else { return false }
    return session.canReadBotGroups && session.isBotGroupRoomAvailable(room) && session.lastConnectedAt == historyConnection
  }

  private func updateAttachmentAvailability() {
    let member = history?.attachmentSessionId
    let notice: String?
    if !canSend {
      notice = String(localized: "bots.groups.attachmentsWaitForDesktop", defaultValue: "Connect to the desktop and open the group to attach files.")
    } else if !BotGroupHistory.supportsAttachments(on: session.status) {
      notice = String(localized: "bots.groups.attachmentsHostTooOld", defaultValue: "Update the desktop to attach files in group chats.")
    } else if member == nil {
      notice = String(localized: "bots.groups.attachmentsNeedLocalBot", defaultValue: "Add a Bot from this desktop to attach files in this room.")
    } else {
      notice = nil
    }
    attachmentSessionId = notice == nil ? member : nil
    composer.setGroupAttachmentNotice(notice)
  }

  private var mentionChoices: [ChatSuggestionPanel.Row] {
    let memberIDs = Set(group.members.map(\.botId))
    let local = renderedBots.filter { memberIDs.contains($0.id) }.map { ($0.name, nil as String?) }
    let remote = (group.remoteMembers ?? []).map { ($0.name, Optional($0.computer)) }
    let members = (local + remote).sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    guard !memberIDs.isEmpty || !members.isEmpty else { return [] }
    return members.map { name, computer in
      ChatSuggestionPanel.Row(icon: .bot, title: name, detail: computer, insert: "@" + name)
    } + [ChatSuggestionPanel.Row(icon: .users, title: "@everyone", detail: nil, insert: "@everyone")]
  }

  private func updateMentionSuggestions(_ token: ComposerToken?) {
    mentionToken = token
    guard !outgoing.isSending, session.botGroupListingState != .unavailable, composer.textView.isFirstResponder,
      case let .file(query, _)? = token
    else { return suggestions.show([]) }
    suggestions.show(mentionChoices.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) })
  }

  private func threadTitle(_ thread: BotGroup.Thread) -> String {
    thread.title ?? String(localized: "bots.groups.items.thread", defaultValue: "Thread")
  }

  private func load(earlier: Bool = false) {
    guard let connectedAt = session.lastConnectedAt, session.canReadBotGroups, session.isBotGroupRoomAvailable(room) else {
      table.refreshControl?.endRefreshing()
      return
    }
    guard readTask == nil else {
      if !earlier { refreshQueued = true }
      return
    }
    let id = UUID()
    readId = id
    let previous = history
    let api = session.api
    let room = room
    readTask = Task { [weak self] in
      do {
        let next: BotGroupHistory
        if earlier, let previous {
          next = try await api.earlierBotGroupHistory(room, history: previous)
        } else {
          next = try await api.botGroupHistory(room, retaining: previous)
        }
        if let self, readId == id, session.connectionState == .connected, session.lastConnectedAt == connectedAt,
          session.isBotGroupRoomAvailable(room)
        {
          readError = nil
          history = next
          historyConnection = connectedAt
          session.rememberBotGroupHistory(next, room: room)
          group = next.group
          if let post = outgoing.reconcile(next) {
            clearSentDraft(post)
          }
          render(followTail: !earlier)
        }
      } catch {
        if let self, readId == id, session.lastConnectedAt == connectedAt {
          if let error = error as? RPCError, Self.roomUnavailable(error) { clearHistory() }
          readError = TasksViewController.message(error)
        }
      }
      guard let self, readId == id else { return }
      readTask = nil
      readId = nil
      table.refreshControl?.endRefreshing()
      updateControls()
      if refreshQueued {
        refreshQueued = false
        load()
      }
    }
  }

  private static func roomUnavailable(_ error: RPCError) -> Bool {
    if ["forbidden", "method_not_found", "not_found"].contains(error.code) { return true }
    // The desktop currently sends these missing group and thread errors as runtime_error.
    return error.code == "runtime_error" && ["Group not found.", "This thread is no longer in the group."].contains(error.message)
  }

  private func clearHistory() {
    session.forgetBotGroupHistory(room)
    history = nil
    historyConnection = nil
    outgoing = BotGroupOutgoing()
    sendError = nil
    attachmentError = nil
    attachmentSessionId = nil
    composer.restore(text: "", attachments: [])
    suggestions.show([])
    reloadRows([], earlier: false, followTail: false)
  }

  private func send(_ text: String, attachments: [OutgoingAttachment]) {
    guard let history, canSend else { return }
    if !attachments.isEmpty && attachmentSessionId == nil {
      attachmentError = String(localized: "bots.failures.groupAttachmentsUnavailable", defaultValue: "This computer can't take attachments right now. Try sending again in a moment.")
      updateControls()
      return
    }
    let post: BotGroupPost
    do {
      post = try BotGroupPost(text: text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments)
    } catch {
      attachmentError = ChatSessionModel.uploadFailure(error)
      updateControls()
      return
    }
    guard let send = outgoing.begin(post) else { return }
    followsTail = true
    sendError = nil
    attachmentError = nil
    render(followTail: true)
    updateControls()
    let api = session.api
    let room = room
    let revision = history.group.revision
    Task { [weak self] in
      do {
        let message = try await api.sendToBotGroup(room, revision: revision, messageId: send.id, text: post.text, images: post.imagePaths)
        guard let self, let accepted = outgoing.acknowledge(message) else { return }
        clearSentDraft(accepted)
      } catch {
        guard let self, outgoing.fail(send.id) else { return }
        switch error {
        case ConnectionError.interrupted, ConnectionError.timedOut:
          sendError = String(localized: "bots.groups.unconfirmed", defaultValue: "Send unconfirmed. Tap Send to retry.")
        case let error as RPCError where Self.roomUnavailable(error):
          clearHistory()
          sendError = TasksViewController.message(error)
        default:
          sendError = TasksViewController.message(error)
        }
      }
      guard let self else { return }
      render(followTail: true)
      updateControls()
      if updates != nil { load() }
    }
  }

  private func clearSentDraft(_ post: BotGroupPost) {
    sendError = nil
    let draft = try? BotGroupPost(text: composer.draftText.trimmingCharacters(in: .whitespacesAndNewlines), attachments: composer.attachments)
    if draft == post {
      composer.restore(text: "", attachments: [])
      updateMentionSuggestions(nil)
    }
  }

  private func render(followTail: Bool) {
    guard let history else { return }
    let next = outgoing.rows(in: history)
    guard next != lines || history.hasEarlier != showsEarlier else { return }
    reloadRows(next, earlier: history.hasEarlier, followTail: followTail)
  }

  private func reloadRows(_ next: [BotGroupTranscriptRow]? = nil, earlier: Bool? = nil, followTail: Bool) {
    guard !updatingRows else { return }
    updatingRows = true
    defer {
      updatingRows = false
      updateBottomControl()
    }
    let visible = table.indexPathsForVisibleRows?.sorted().first { $0.row >= (showsEarlier ? 1 : 0) }
    let anchor = visible.flatMap { path -> String? in
      let index = path.row - (showsEarlier ? 1 : 0)
      return lines.indices.contains(index) ? lines[index].id : nil
    }
    let anchorY = visible.map { table.rectForRow(at: $0).minY - table.contentOffset.y }
    if let next { lines = next }
    if let earlier { showsEarlier = earlier }
    measuredHeights.removeAll()
    table.reloadData()
    table.layoutIfNeeded()
    let first = showsEarlier ? 1 : 0
    if followTail, followsTail {
      scrollToBottom(animated: false)
    } else if let anchor, let anchorY, let index = lines.firstIndex(where: { $0.id == anchor }) {
      let y = table.rectForRow(at: IndexPath(row: first + index, section: 0)).minY - anchorY
      table.contentOffset.y = min(max(y, -table.adjustedContentInset.top), bottomOffset)
    }
  }

  private var bottomOffset: CGFloat {
    max(-table.adjustedContentInset.top, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
  }

  private func scrollToBottom(animated: Bool) {
    guard !lines.isEmpty, table.bounds.height > 0 else { return }
    guard animated || (!table.isDragging && !table.isDecelerating) else { return }
    table.layoutIfNeeded()
    let target = bottomOffset
    guard abs(table.contentOffset.y - target) > 0.5 else { return }
    table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: animated)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard !updatingRows else { return }
    if table.isDragging || table.isDecelerating { followsTail = bottomOffset - table.contentOffset.y <= 48 }
    updateBottomControl()
  }

  private func updateBottomControl() {
    toBottom.isHidden = bottomOffset - table.contentOffset.y <= 48
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    lines.count + (showsEarlier ? 1 : 0)
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    if showsEarlier, indexPath.row == 0 {
      let cell = tableView.dequeueReusableCell(withIdentifier: "earlier", for: indexPath)
      var content = UIListContentConfiguration.cell()
      content.text = String(localized: "bots.groups.loadEarlierMessages", defaultValue: "Load earlier messages")
      content.textProperties.color = Palette.accentBlue
      content.textProperties.numberOfLines = 0
      cell.selectionStyle = .default
      cell.contentConfiguration = content
      cell.backgroundColor = .clear
      return cell
    }
    let index = indexPath.row - (showsEarlier ? 1 : 0)
    let row = lines[index]
    let kind = BotGroupTranscriptCell.Kind(row.content)
    let cell = tableView.dequeueReusableCell(withIdentifier: kind.rawValue, for: indexPath) as! BotGroupTranscriptCell
    configure(cell, row: row, index: index, measuring: false)
    return cell
  }

  func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
    if showsEarlier, indexPath.row == 0 { return UITableView.automaticDimension }
    let index = indexPath.row - (showsEarlier ? 1 : 0)
    let row = lines[index]
    guard table.bounds.width > 0 else { return 44 }
    if let height = measuredHeights[row.id] { return height }
    let kind = BotGroupTranscriptCell.Kind(row.content)
    let sizing = sizingCells[kind] ?? BotGroupTranscriptCell(style: .default, reuseIdentifier: kind.rawValue)
    sizingCells[kind] = sizing
    configure(sizing, row: row, index: index, measuring: true)
    let width = table.bounds.width
    let height = ceil(sizing.contentView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
    measuredHeights[row.id] = max(1, height)
    return max(1, height)
  }

  private func configure(_ cell: BotGroupTranscriptCell, row: BotGroupTranscriptRow, index: Int, measuring: Bool) {
    var bot: Bot?
    var remote = false
    if case let .reply(_, _, botID, _, fromRemote) = row.content {
      remote = fromRemote
      if !remote, let botID { bot = renderedBots.first { $0.id == botID } }
    }
    let senderWorktree = bot?.homeWorktreeId
    let previous = index > 0 ? lines[index - 1] : nil
    let scale = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traitCollection) / 17
    cell.configure(
      row, width: table.bounds.width, showsAuthor: !row.continues(previous), bot: bot, scale: scale, measuring: measuring,
      openURL: measuring ? nil : { [weak self, weak cell] url in
        guard let self else { return }
        links.open(url, from: self, anchor: cell ?? view, onItem: { [weak self] reference in
          guard let self else { return }
          if remote || session.connectionState != .connected { ChatLinkHandler.showUnavailable(from: self) }
          else { ChatLinkHandler.openBotItem(reference, session: session, from: self) }
        })
      }, openPath: measuring ? nil : { [weak self] path in
        guard let self else { return }
        if remote { ChatLinkHandler.showUnavailable(from: self) }
        else { openPath(path, from: senderWorktree) }
      }, scrollToTop: measuring ? nil : { [weak self] in
        guard let self, let current = lines.firstIndex(where: { $0.id == row.id }) else { return }
        followsTail = false
        table.scrollToRow(at: IndexPath(row: current + (showsEarlier ? 1 : 0), section: 0), at: .top, animated: !UIAccessibility.isReduceMotionEnabled)
      })
  }

  private func openPath(_ path: String, from sender: String?) {
    guard !resolvingPath, session.connectionState == .connected else { return }
    let worktree = sender ?? group.folderWorkspaceId.map { "folder:\($0)" }
    guard let worktree else { return ChatLinkHandler.showUnavailable(from: self) }
    resolvingPath = true
    let session = session
    Task { [weak self] in
      let found = try? await session.api.resolvePath(worktreeId: worktree, pathText: path)
      guard let self else { return }
      resolvingPath = false
      guard viewIfLoaded?.window != nil else { return }
      switch found {
      case let .worktree(id, relative, false):
        navigationController?.pushViewController(FilePreviewViewController(session: session, worktreeId: id, path: relative), animated: true)
      case let .worktree(id, _, true):
        navigationController?.pushViewController(FileExplorerViewController(session: session, worktreeId: id), animated: true)
      case .absolute(let grant):
        navigationController?.pushViewController(
          FilePreviewViewController(session: session, worktreeId: worktree, path: grant.absolutePath, artifact: grant), animated: true)
      case nil: ChatLinkHandler.showUnavailable(from: self)
      }
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if showsEarlier, indexPath.row == 0 { load(earlier: true) }
  }
}

extension BotGroupViewController: PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate,
  UIDocumentPickerDelegate
{
  private func pickPhotos() {
    var configuration = ChatPhotoPanel.configuration()
    configuration.filter = .images
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    present(picker, animated: true)
  }

  private func takePhoto() {
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = self
    present(picker, animated: true)
  }

  private func pickFiles() {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
    picker.allowsMultipleSelection = true
    picker.delegate = self
    present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard !results.isEmpty else { return }
    let providers = results.map(\.itemProvider)
    composer.adding(expectedCount: providers.count) { await AttachmentIntake.load(providers) }
  }

  func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    picker.dismiss(animated: true)
    guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9),
      let attachment = AttachmentIntake.image(data, name: "Photo.jpg") else {
      composer.onError?(ChatComposerView.unreadableAttachment)
      return
    }
    composer.add([attachment])
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard !urls.isEmpty else { return }
    composer.adding(expectedCount: urls.count) {
      await Task.detached { urls.compactMap { AttachmentIntake.attachment(fromFile: $0) } }.value
    }
  }
}
