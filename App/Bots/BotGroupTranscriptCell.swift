import OrcaCore
import UIKit

/// Hosts the same message and activity views used by a Bot's own chat.
final class BotGroupTranscriptCell: UITableViewCell {
  enum Kind: String, CaseIterable {
    case owner, reply, activity

    init(_ content: BotGroupTranscriptRow.Content) {
      switch content {
      case .owner: self = .owner
      case .reply: self = .reply
      case .activity: self = .activity
      }
    }
  }

  private let avatar = BotAvatarView(size: 24)
  private let person = UIImageView(image: UIImage(systemName: "person.crop.circle.fill"))
  private let name = TextLabel(size: Typography.metaSize, weight: .semibold, color: Palette.textSecondary, lines: 0)
  private let header = UIStackView()
  private let owner: UserMessageView?
  private let reply: AnswerView?
  private let activity: ActivityRowView?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    let kind = Kind(rawValue: reuseIdentifier ?? "") ?? .activity
    owner = kind == .owner ? UserMessageView(allowsRewind: false) : nil
    reply = kind == .reply ? AnswerView(allowsFork: false) : nil
    activity = kind == .activity ? ActivityRowView() : nil
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    activity?.wrapsText = true
    if let activity {
      contentView.addSubview(activity)
      activity.pin(to: contentView)
      return
    }
    guard let message = (owner as UIView?) ?? (reply as UIView?) else { return }
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = Spacing.sm
    if kind == .owner {
      person.tintColor = Palette.textSecondary
      person.contentMode = .scaleAspectFit
      person.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        person.widthAnchor.constraint(equalToConstant: 24), person.heightAnchor.constraint(equalToConstant: 24),
      ])
      for view in [UIView(), name, person] { header.addArrangedSubview(view) }
    } else {
      for view in [avatar, name, UIView()] { header.addArrangedSubview(view) }
    }
    header.isAccessibilityElement = true
    header.accessibilityTraits = .header
    avatar.isAccessibilityElement = false
    person.isAccessibilityElement = false
    name.isAccessibilityElement = false
    header.layoutMargins = .init(top: Spacing.sm, left: Spacing.lg, bottom: 0, right: Spacing.lg)
    header.isLayoutMarginsRelativeArrangement = true
    let stack = UIStackView(arrangedSubviews: [header, message])
    stack.axis = .vertical
    contentView.addSubview(stack)
    stack.pin(to: contentView)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    _ row: BotGroupTranscriptRow, width: CGFloat, showsAuthor: Bool, bot: Bot?, scale: CGFloat, measuring: Bool = false,
    openURL: ((URL) -> Void)? = nil, openPath: ((String) -> Void)? = nil, scrollToTop: (() -> Void)? = nil
  ) {
    header.isHidden = !showsAuthor
    switch row.content {
    case let .owner(text, time):
      showName(String(localized: "bots.groups.you", defaultValue: "You"), scale: scale)
      owner?.show(
        text: text, at: time, sending: row.delivery == .sending,
        notice: row.delivery == .failed
          ? String(localized: "session.structuredSendDelivery.messageNotSent", defaultValue: "Message not sent") : nil,
        sendingStatus: row.delivery == .sending
          ? String(localized: "bots.groups.sending", defaultValue: "Sending…") : nil,
        scale: scale)
    case let .reply(text, author, _, time, _):
      let label = author ?? String(localized: "bots.groups.unknownBot", defaultValue: "Bot")
      showName(label, scale: scale)
      if let bot { avatar.show(bot) } else { avatar.show(initialOf: label) }
      reply?.measures = measuring
      reply?.onOpenURL = openURL
      reply?.onOpenPath = openPath
      reply?.onScrollToTop = scrollToTop
      reply?.show(markdown: text, id: row.id, at: time, streaming: false, width: width, scale: scale)
    case let .activity(event):
      activity?.show(icon: event.icon, text: event.label, running: false, opens: false)
    }
  }

  private func showName(_ label: String, scale: CGFloat) {
    name.font = .systemFont(ofSize: ChatProse.metaSize * scale, weight: .semibold)
    name.text = label
    header.accessibilityLabel = label
  }
}

private extension BotGroupTranscriptRow.Activity {
  var icon: Lucide {
    if case .paused = self { return .pause }
    return .cornerDownRight
  }

  var label: String {
    switch self {
    case let .asked(from, to):
      String(format: String(localized: "bots.groups.activity.asked", defaultValue: "%1$@ asked %2$@"), from, to)
    case let .told(from, to):
      String(format: String(localized: "bots.groups.activity.told", defaultValue: "%1$@ told %2$@"), from, to)
    case let .readReply(bot, peer):
      String(format: String(localized: "bots.groups.activity.readReply", defaultValue: "%1$@ read a reply from %2$@"), bot, peer)
    case let .readItems(bot):
      String(format: String(localized: "bots.groups.activity.readItems", defaultValue: "%@ read an update to its items"), bot)
    case let .followedUp(bot):
      String(format: String(localized: "bots.groups.activity.followedUp", defaultValue: "%@ followed up"), bot)
    case let .paused(count):
      String(format: String(localized: "bots.groups.activity.paused", defaultValue: "Paused after %@ handoffs. Reply to continue."), count.formatted())
    }
  }
}
