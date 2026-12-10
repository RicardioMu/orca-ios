import OrcaCore
import UIKit

struct BotKey: Hashable {
  let hostId: UUID
  let botId: String
}

/// Every bot on every paired desktop, newest activity first, with the desktop it runs on.
@MainActor
enum BotDirectory {
  static func all(_ model: AppModel) -> [(key: BotKey, bot: Bot, session: HostSession)] {
    var rows: [(BotKey, Bot, HostSession, Double)] = []
    for host in model.hosts {
      guard let session = model.session(for: host.id) else { continue }
      for bot in session.bots.bots {
        let updated = session.worktree(id: bot.homeWorktreeId)?.agents.compactMap(\.updatedAt).max() ?? bot.createdAt ?? 0
        rows.append((BotKey(hostId: host.id, botId: bot.id), bot, session, updated))
      }
    }
    return rows.sorted { $0.3 > $1.3 }.map { ($0.0, $0.1, $0.2) }
  }

  static func open(_ bot: Bot, in session: HostSession, from navigation: UINavigationController?) {
    navigation?.pushViewController(SessionViewController(session: session, worktreeId: bot.homeWorktreeId), animated: true)
  }
}

/// The Bots tab (home/tabs/MobileHomeBotsTab.tsx).
final class BotsViewController: UIViewController, UICollectionViewDelegate {
  private enum RowKey: Hashable {
    case bot(BotKey)
    case group(hostId: UUID, groupId: String)
    case groupStatus(UUID)
  }

  private enum Row {
    case bot(Bot, HostSession)
    case group(BotGroup, HostSession)
    case groupStatus(String, HostSession)
  }

  private let model = AppModel.shared
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: Self.layout())
  private var dataSource: UICollectionViewDiffableDataSource<Int, RowKey>!
  private var rows: [RowKey: Row] = [:]
  private let empty = TextLabel(
    String(localized: "bots.list.noBotsYet", defaultValue: "No bots yet"), size: 15, color: Palette.textSecondary)

  /// New bot on the one desktop there is; with several, a menu asks which runs it.
  private func newBot() {
    let sessions = model.orderedHosts.compactMap { model.session(for: $0.id) }.filter {
      $0.connectionState == .connected
    }
    guard let first = sessions.first else { return }
    func present(_ session: HostSession) {
      self.present(
        NewBotViewController.sheet(session: session) { [weak self] bot in
          BotDirectory.open(bot, in: session, from: self?.navigationController)
        }, animated: true)
    }
    guard sessions.count > 1 else { return present(first) }
    let sheet = UIAlertController(
      title: String(localized: "bots.new.runsOn", defaultValue: "Runs on"), message: nil, preferredStyle: .actionSheet)
    for session in sessions {
      sheet.addAction(UIAlertAction(title: session.name, style: .default) { _ in present(session) })
    }
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = navigationItem.rightBarButtonItem
    self.present(sheet, animated: true)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = HomeTab.bots.title
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .inline
    let add = UIBarButtonItem(
      image: Lucide.plus.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction { [weak self] _ in self?.newBot() })
    add.accessibilityLabel = String(localized: "bots.new.title", defaultValue: "New bot")
    navigationItem.rightBarButtonItem = add
    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    view.addSubview(collection)
    collection.pin(to: view)
    view.addSubview(empty)
    NSLayoutConstraint.activate([
      empty.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.lg),
      empty.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Spacing.sm),
    ])
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, RowKey> { [weak self] cell, _, key in
      guard let row = self?.rows[key] else { return }
      switch row {
      case let .bot(bot, session):
        cell.contentConfiguration = BotRowConfiguration.make(bot: bot, session: session, showHost: true)
        cell.accessories = []
      case let .group(group, session):
        var content = UIListContentConfiguration.subtitleCell()
        content.text = group.name
        content.secondaryText = [session.name, group.latest.map { MarkdownPreview.plain($0.text) }]
          .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        content.secondaryTextProperties.numberOfLines = 1
        content.secondaryTextProperties.color = Palette.textMuted
        content.image = Lucide.users.image(size: 24, strokeWidth: 1.7)
        content.imageProperties.tintColor = Palette.textSecondary
        cell.contentConfiguration = content
        cell.accessories = [.disclosureIndicator()]
      case let .groupStatus(message, session):
        var content = UIListContentConfiguration.subtitleCell()
        content.text = message
        content.secondaryText = session.name
        content.textProperties.color = Palette.textSecondary
        cell.contentConfiguration = content
        cell.accessories = []
      }
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgBase
      cell.backgroundConfiguration = background
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, indexPath, key in
      collection.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: key)
    }
  }

  override func updateProperties() {
    super.updateProperties()
    let bots = BotDirectory.all(model).map { (RowKey.bot($0.key), Row.bot($0.bot, $0.session)) }
    let sessions = model.orderedHosts.compactMap { model.session(for: $0.id) }
    let listedGroups = sessions.flatMap { session in
      session.botGroups.map { (group: $0, session: session) }
    }
    let recentGroups = listedGroups.sorted {
      ($0.group.latest?.at ?? $0.group.createdAt) > ($1.group.latest?.at ?? $1.group.createdAt)
    }
    let groups = recentGroups.map { group, session in
      (RowKey.group(hostId: session.host.id, groupId: group.id), Row.group(group, session))
    }
    let groupStatus = sessions.compactMap { session -> (RowKey, Row)? in
      guard session.connectionState == .connected else { return nil }
      let message: String
      switch session.botGroupListingState {
      case .loading:
        message = String(localized: "bots.groups.loadingList", defaultValue: "Loading group chats…")
      case .failed:
        message = String(localized: "bots.groups.listFailed", defaultValue: "Couldn’t load group chats")
      case .ready(incomplete: true):
        message = String(localized: "bots.groups.listIncomplete", defaultValue: "Some group chat data couldn’t be loaded")
      case .unavailable, .ready(incomplete: false): return nil
      }
      return (.groupStatus(session.host.id), .groupStatus(message, session))
    }
    let all = groups + groupStatus + bots
    rows = Dictionary(all, uniquingKeysWith: { first, _ in first })
    var seen = Set<RowKey>()
    let keys = all.map(\.0).filter { seen.insert($0).inserted }
    var snapshot = NSDiffableDataSourceSnapshot<Int, RowKey>()
    snapshot.appendSections([0])
    snapshot.appendItems(keys)
    snapshot.reconfigureItems(keys)
    dataSource.apply(snapshot, animatingDifferences: view.window != nil)
    empty.isHidden = !keys.isEmpty
  }

  private static func layout() -> UICollectionViewLayout {
    var list = UICollectionLayoutListConfiguration(appearance: .plain)
    list.showsSeparators = false
    list.backgroundColor = Palette.bgBase
    return UICollectionViewCompositionalLayout.list(using: list)
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    Haptics.select()
    collectionView.deselectItem(at: indexPath, animated: true)
    guard let key = dataSource.itemIdentifier(for: indexPath), let row = rows[key] else { return }
    switch row {
    case let .bot(bot, session):
      BotDirectory.open(bot, in: session, from: navigationController)
    case let .group(group, session):
      navigationController?.pushViewController(BotGroupViewController(session: session, group: group), animated: true)
    case .groupStatus:
      break
    }
  }
}
