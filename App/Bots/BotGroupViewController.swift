import OrcaCore
import UIKit

/// A room is tied to the paired host that listed it, including when another host has the same group ID.
final class BotGroupViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
  private struct Line: Equatable {
    let id: String
    let author: String
    let body: String
  }

  private let session: HostSession
  private let room: BotGroupRoom
  private var group: BotGroup
  private var history: BotGroupHistory?
  private var lines: [Line] = []
  private var updates: Task<Void, Never>?
  private var readTask: Task<Void, Never>?
  private var readId: UUID?
  private var refreshQueued = false
  private var readError: String?
  private var sendError: String?
  private var pending: (id: UUID, text: String)?
  private var sending = false
  private var showsEarlier = false

  private let table = UITableView(frame: .zero, style: .plain)
  private let status = TextLabel(size: 14, color: Palette.textSecondary, alignment: .center)
  private let composer = BotMessageComposer(
    prompt: String(localized: "bots.groups.messagePlaceholder", defaultValue: "Message the group…"),
    fieldLabel: String(localized: "bots.groups.message", defaultValue: "Message"),
    sendLabel: String(localized: "session.queuedMessageCardRow.send", defaultValue: "Send"))

  init(session: HostSession, group: BotGroup, threadId: String? = nil) {
    self.session = session
    self.group = group
    room = BotGroupRoom(groupId: group.id, threadId: threadId)
    super.init(nibName: nil, bundle: nil)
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
    table.register(UITableViewCell.self, forCellReuseIdentifier: "line")
    table.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in self?.load() })
    status.numberOfLines = 0
    status.font = .preferredFont(forTextStyle: .footnote)
    status.adjustsFontForContentSizeCategory = true
    let stack = UIStackView(arrangedSubviews: [table, status, composer])
    stack.axis = .vertical
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
    ])
    composer.onSend = { [weak self] text in self?.send(text) }
    updateControls()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    let invalidations = session.botGroupUpdates(groupId: room.groupId)
    updates = Task { [weak self] in
      for await _ in invalidations { self?.load() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    updates?.cancel()
    updates = nil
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
    let connected = session.connectionState == .connected
    let unavailable = session.botGroupListingState == .unavailable || session.connectionState == .authFailed
    if unavailable, history != nil { clearHistory() }
    composer.isEnabled = session.canReadBotGroups && history != nil
    composer.isSending = sending
    if unavailable {
      status.text = String(localized: "bots.groups.roomUnavailable", defaultValue: "This group chat is unavailable.")
    } else if !connected {
      status.text = String(localized: "bots.groups.offline", defaultValue: "Waiting for the desktop…")
    } else if let error = sendError ?? readError {
      status.text = error
    } else if history == nil {
      status.text = String(localized: "bots.groups.loading", defaultValue: "Loading messages…")
    } else {
      status.text = lines.isEmpty ? String(localized: "orcaios.session.terminalChatEmpty", defaultValue: "No messages yet") : nil
    }
    status.isHidden = status.text == nil

    let selectedThread = group.threads?.first { $0.id == room.threadId }
    title = selectedThread.map(threadTitle) ?? group.name
    let memberIDs = Set(group.members.map(\.botId))
    let local = session.bots.bots.filter { memberIDs.contains($0.id) }.map { ($0.name, nil as String?) }
    let remote = (group.remoteMembers ?? []).map { ($0.name, Optional($0.computer)) }
    let mentions = (local + remote).sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map {
      name, computer in
      UIAction(title: name, subtitle: computer) { [weak self] _ in self?.composer.insertMention(name) }
    }
    let mention = UIBarButtonItem(image: Lucide.atSign.image(size: 20), style: .plain, target: nil, action: nil)
    mention.menu = UIMenu(children: mentions + [UIAction(title: "@everyone") { [weak self] _ in
      self?.composer.insertMention("everyone")
    }])
    mention.accessibilityLabel = String(localized: "bots.groups.mention", defaultValue: "Mention a bot")
    mention.isEnabled = composer.isEnabled && !sending && (!mentions.isEmpty || memberIDs.isEmpty)
    var items = [mention]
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

  private func threadTitle(_ thread: BotGroup.Thread) -> String {
    thread.title ?? String(localized: "bots.groups.items.thread", defaultValue: "Thread")
  }

  private func load(earlier: Bool = false) {
    guard let connectedAt = session.lastConnectedAt, session.canReadBotGroups else {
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
          session.botGroupListingState != .unavailable
        {
          readError = nil
          history = next
          group = next.group
          if let pending, next.messages.contains(where: { $0.id == pending.id.uuidString.lowercased() }) {
            acknowledge(pending.text)
          }
          render(next, followTail: !earlier)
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
    history = nil
    pending = nil
    sendError = nil
    composer.clear()
    lines = []
    showsEarlier = false
    table.reloadData()
  }

  private func send(_ text: String) {
    guard !sending, let history, session.canReadBotGroups else { return }
    let id = pending.flatMap { $0.text == text ? $0.id : nil } ?? UUID()
    pending = (id, text)
    sending = true
    sendError = nil
    updateControls()
    let api = session.api
    let room = room
    let revision = history.group.revision
    Task { [weak self] in
      do {
        try await api.sendToBotGroup(room, revision: revision, messageId: id, text: text)
        self?.acknowledge(text)
      } catch ConnectionError.interrupted {
        self?.noteUnconfirmed(id)
      } catch ConnectionError.timedOut {
        self?.noteUnconfirmed(id)
      } catch {
        if self?.pending?.id == id { self?.sendError = TasksViewController.message(error) }
      }
      guard let self else { return }
      sending = false
      updateControls()
      if updates != nil { load() }
    }
  }

  private func noteUnconfirmed(_ id: UUID) {
    guard pending?.id == id else { return }
    sendError = String(localized: "bots.groups.unconfirmed", defaultValue: "Send unconfirmed. Tap Send to retry.")
  }

  private func acknowledge(_ text: String) {
    pending = nil
    sendError = nil
    if composer.text == text { composer.clear() }
  }

  private func render(_ history: BotGroupHistory, followTail: Bool) {
    let detached = Dictionary(grouping: history.replies, by: \.order.after)
    let detachedIDs = Set(history.replies.map(\.turn.operationId))
    let you = String(localized: "bots.groups.you", defaultValue: "You")
    let next = history.messages.flatMap { message in
      let body = ([message.text] + (message.images ?? []).map(\.name)).filter { !$0.isEmpty }.joined(separator: "\n")
      var rows: [Line] = []
      if !body.isEmpty {
        let author = message.author.kind == "owner" ? you : message.author.name ?? group.name
        rows.append(Line(id: "post:\(message.id)", author: author, body: body))
      }
      rows += message.turns.filter { !detachedIDs.contains($0.operationId) }.compactMap(turnLine)
      rows += (message.remoteAsks ?? []).compactMap { ask in
        guard let body = ask.reply?.text ?? ask.error, !body.isEmpty else { return nil }
        return Line(id: "remote:\(ask.requestId)", author: ask.name, body: body)
      }
      rows += (detached[message.sequence] ?? []).compactMap { turnLine($0.turn) }
      return rows
    }
    guard next != lines || history.hasEarlier != showsEarlier else { return }
    let visible = table.indexPathsForVisibleRows?.sorted().first { $0.row >= (showsEarlier ? 1 : 0) }
    let anchor = visible.flatMap { path -> String? in
      let index = path.row - (showsEarlier ? 1 : 0)
      return lines.indices.contains(index) ? lines[index].id : nil
    }
    let anchorY = visible.map { table.rectForRow(at: $0).minY - table.contentOffset.y }
    let wasAtEnd = lines.isEmpty || table.contentSize.height - table.bounds.maxY <= 48
    let lastId = lines.last?.id
    lines = next
    showsEarlier = history.hasEarlier
    table.reloadData()
    table.layoutIfNeeded()
    let first = showsEarlier ? 1 : 0
    if followTail, wasAtEnd, let last = next.last, last.id != lastId {
      table.scrollToRow(at: IndexPath(row: first + next.count - 1, section: 0), at: .bottom, animated: false)
    } else if let anchor, let anchorY, let index = next.firstIndex(where: { $0.id == anchor }) {
      let y = table.rectForRow(at: IndexPath(row: first + index, section: 0)).minY - anchorY
      let paddedTop = -table.adjustedContentInset.top
      let paddedBottom = table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom
      table.contentOffset.y = min(max(y, paddedTop), max(paddedTop, paddedBottom))
    }
  }

  private func turnLine(_ turn: BotGroupMessage.Turn) -> Line? {
    var parts = [turn.reply, turn.error].compactMap { $0 }.filter { !$0.isEmpty }
    if let answer = turn.answer, !answer.isEmpty, !parts.contains(where: { $0.contains(answer) }) {
      parts.append(answer)
    }
    guard !parts.isEmpty else { return nil }
    return Line(id: "turn:\(turn.operationId)", author: turn.botName, body: parts.joined(separator: "\n\n"))
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    lines.count + (showsEarlier ? 1 : 0)
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "line", for: indexPath)
    var content = UIListContentConfiguration.subtitleCell()
    if showsEarlier, indexPath.row == 0 {
      content.text = String(localized: "bots.groups.loadEarlierMessages", defaultValue: "Load earlier messages")
      content.textProperties.color = Palette.accentBlue
      cell.selectionStyle = .default
    } else {
      let line = lines[indexPath.row - (showsEarlier ? 1 : 0)]
      content.text = line.author
      content.textProperties.font = .preferredFont(forTextStyle: .footnote)
      content.textProperties.color = Palette.textSecondary
      content.secondaryText = line.body
      content.secondaryTextProperties.font = .preferredFont(forTextStyle: .body)
      content.secondaryTextProperties.color = Palette.textPrimary
      content.secondaryTextProperties.numberOfLines = 0
      cell.selectionStyle = .none
    }
    cell.contentConfiguration = content
    cell.backgroundColor = Palette.bgBase
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if showsEarlier, indexPath.row == 0 { load(earlier: true) }
  }
}
