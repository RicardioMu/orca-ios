import OrcaCore
import UIKit

/// The session's tabs as iGhostVT's strip draws them: every open tab as a chip in one glass capsule, sharing
/// its width as Safari's do and scrolling once they would get too narrow, the shown one on a soft capsule;
/// a glass + beside it for a new tab. A working agent's chip spins; one waiting on you carries the
/// attention dot. Each chip closes with its ×, or from its long-press menu.
final class SessionTabStrip: UIView {
  /// What a new tab can be; built when + is tapped.
  var newTabMenu: (() -> UIMenu)?
  var onSelect: ((SessionTab) -> Void)?
  var onClose: ((SessionTab) -> Void)?

  private let capsule = UIVisualEffectView(effect: SessionTabStrip.tabGlass())
  private let addGlass = UIVisualEffectView(effect: SessionTabStrip.tabGlass())
  private let scroll = UIScrollView()
  private let chips = UIStackView()
  private let addButton = UIButton(configuration: .plain())
  private var terminalAppearance: UIUserInterfaceStyle = .unspecified

  /// Glass with a light dark tint: the chat scrolling under the strip reads muted rather than as words
  /// behind the tabs, while the glass still shows. A device renders the tint much stronger than the
  /// simulator; past a quarter it turns solid black.
  private static func tabGlass(tint: UIColor? = UIColor.black.withAlphaComponent(0.22)) -> UIGlassEffect {
    let glass = UIGlassEffect(style: .regular)
    glass.tintColor = tint
    glass.isInteractive = true
    return glass
  }

  func useTerminalAppearance(_ style: UIUserInterfaceStyle) {
    guard style != terminalAppearance else { return }
    terminalAppearance = style
    capsule.effect = style == .unspecified ? Self.tabGlass() : Self.tabGlass(tint: nil)
    addGlass.effect = style == .unspecified ? Self.tabGlass() : Self.tabGlass(tint: nil)
    for (chip, tab) in zip(chips.arrangedSubviews.compactMap { $0 as? TabChip }, tabs) { configure(chip, tab) }
  }
  private var tabs: [SessionTab] = []
  private var shownId: String?
  private var agentState: String?
  private var botHome = false
  private var widths: [NSLayoutConstraint] = []

  /// The narrowest a chip gets before the strip scrolls instead.
  private static let minimumChip: CGFloat = 112
  static let height: CGFloat = 52

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    capsule.cornerConfiguration = .capsule()
    capsule.translatesAutoresizingMaskIntoConstraints = false
    scroll.showsHorizontalScrollIndicator = false
    scroll.alwaysBounceHorizontal = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    chips.spacing = 2
    chips.alignment = .center
    chips.translatesAutoresizingMaskIntoConstraints = false
    capsule.contentView.addSubview(scroll)
    scroll.addSubview(chips)

    addButton.configuration?.image = Lucide.plus.image(size: 18, strokeWidth: 2.2)
    addButton.configuration?.baseForegroundColor = Palette.textPrimary
    addButton.configuration?.cornerStyle = .capsule
    addButton.showsMenuAsPrimaryAction = true
    addButton.menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.newTabMenu?().children ?? []) }
    ])
    addButton.accessibilityLabel = String(localized: "session.tabStrip.newTab", defaultValue: "New tab")
    addButton.translatesAutoresizingMaskIntoConstraints = false

    addGlass.cornerConfiguration = .capsule()
    addGlass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(capsule)
    addSubview(addGlass)
    addGlass.contentView.addSubview(addButton)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: Self.height),
      capsule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.md),
      capsule.trailingAnchor.constraint(equalTo: addGlass.leadingAnchor, constant: -Spacing.sm),
      capsule.centerYAnchor.constraint(equalTo: centerYAnchor),
      capsule.heightAnchor.constraint(equalToConstant: 40),
      addGlass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.md),
      addGlass.centerYAnchor.constraint(equalTo: centerYAnchor),
      addGlass.widthAnchor.constraint(equalToConstant: 40),
      addGlass.heightAnchor.constraint(equalToConstant: 40),
      addButton.leadingAnchor.constraint(equalTo: addGlass.contentView.leadingAnchor),
      addButton.trailingAnchor.constraint(equalTo: addGlass.contentView.trailingAnchor),
      addButton.topAnchor.constraint(equalTo: addGlass.contentView.topAnchor),
      addButton.bottomAnchor.constraint(equalTo: addGlass.contentView.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: capsule.contentView.leadingAnchor, constant: 4),
      scroll.trailingAnchor.constraint(equalTo: capsule.contentView.trailingAnchor, constant: -4),
      scroll.topAnchor.constraint(equalTo: capsule.contentView.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: capsule.contentView.bottomAnchor),
      chips.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      chips.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      chips.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      chips.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      chips.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(tabs: [SessionTab], shownId: String?, agentState: String?, botHome: Bool = false) {
    guard tabs != self.tabs || shownId != self.shownId || agentState != self.agentState || botHome != self.botHome
    else { return }
    let same = tabs.map(\.id) == self.tabs.map(\.id)
    self.tabs = tabs
    self.shownId = shownId
    self.agentState = agentState
    self.botHome = botHome
    if same, chips.arrangedSubviews.count == tabs.count {
      for (chip, tab) in zip(chips.arrangedSubviews.compactMap { $0 as? TabChip }, tabs) { configure(chip, tab) }
    } else {
      chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
      widths = []
      for tab in tabs {
        let chip = TabChip()
        chip.addAction(UIAction { [weak self, weak chip] _ in
          guard let self, let chip, let tab = self.tabs.first(where: { $0.id == chip.tabId }) else { return }
          UISelectionFeedbackGenerator().selectionChanged()
          self.onSelect?(tab)
        }, for: .touchUpInside)
        chip.addInteraction(UIContextMenuInteraction(delegate: self))
        chip.onClose = { [weak self, weak chip] in
          guard let self, let chip, let tab = self.tabs.first(where: { $0.id == chip.tabId }) else { return }
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          self.onClose?(tab)
        }
        chips.addArrangedSubview(chip)
        let width = chip.widthAnchor.constraint(equalToConstant: Self.minimumChip)
        width.isActive = true
        widths.append(width)
        configure(chip, tab)
      }
      setNeedsLayout()
    }
    revealShown()
  }

  private func configure(_ chip: TabChip, _ tab: SessionTab) {
    let shown = tab.id == shownId
    var agent: String?
    switch tab.kind {
    case .agentSession(_, let id): agent = id
    case .terminal: agent = tab.launchAgent
    default: agent = nil
    }
    let icon: Lucide =
      switch tab.kind {
      case .browser: .globe
      case .file, .markdown: .fileText
      default: .squareTerminal
      }
    let title =
      botHome && tab.title == "Home"
      ? String(localized: "bots.tabs.homeTitle", defaultValue: "Home")
      : tab.title.isEmpty ? String(localized: "session.header.terminalTitle", defaultValue: "Terminal") : tab.title
    // The workspace's agent state belongs to the tab on screen; the others stay quiet.
    chip.show(
      id: tab.id, title: title, mark: AgentMark.icon(for: agent), logo: AgentMark.logo(for: agent, size: 14), icon: icon, shown: shown,
      filled: shown && tabs.count > 1, state: shown ? agentState : nil, terminalAppearance: terminalAppearance)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // Equal shares of the capsule, as Safari's tabs; past the minimum the strip scrolls.
    let available = scroll.bounds.width - CGFloat(max(tabs.count - 1, 0)) * chips.spacing
    let share = tabs.isEmpty ? 0 : max(Self.minimumChip, floor(available / CGFloat(tabs.count)))
    for width in widths where abs(width.constant - share) > 0.5 { width.constant = share }
  }

  private func revealShown() {
    guard let index = tabs.firstIndex(where: { $0.id == shownId }), index < chips.arrangedSubviews.count else { return }
    layoutIfNeeded()
    let frame = chips.arrangedSubviews[index].frame
    scroll.scrollRectToVisible(frame.insetBy(dx: -8, dy: 0), animated: window != nil)
  }
}

extension SessionTabStrip: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
    -> UIContextMenuConfiguration?
  {
    guard let chip = interaction.view as? TabChip, let tab = tabs.first(where: { $0.id == chip.tabId }) else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      UIMenu(children: [
        UIAction(
          title: String(localized: "session.bulkTabClose.confirm", defaultValue: "Close tab"),
          image: Lucide.x.image(size: 18), attributes: .destructive
        ) { _ in self?.onClose?(tab) }
      ])
    })
  }
}

/// One tab: its agent's mark or its kind's icon (a spinner while its agent works), and its title. The shown
/// tab reads in the primary colour on a soft capsule; the rest are bare, secondary text.
private final class TabChip: UIControl {
  private(set) var tabId: String?
  var onClose: (() -> Void)?
  private let close = UIButton(type: .system)
  private let fill = UIView()
  private let mark = FilledIconView(size: 14)
  private let logo = UIImageView()
  private let icon = LucideView(.squareTerminal, size: 14, strokeWidth: 2.1, color: Palette.textSecondary)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let dot = UIView()
  private let title = TextLabel(size: 14, lines: 1)

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    fill.isUserInteractionEnabled = false
    fill.layer.cornerRadius = 16
    fill.layer.cornerCurve = .continuous
    fill.translatesAutoresizingMaskIntoConstraints = false
    addSubview(fill)
    spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
    spinner.hidesWhenStopped = true
    spinner.color = Palette.textSecondary
    dot.layer.cornerRadius = 3
    dot.translatesAutoresizingMaskIntoConstraints = false
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    logo.contentMode = .scaleAspectFit
    logo.translatesAutoresizingMaskIntoConstraints = false
    let row = UIStackView(arrangedSubviews: [dot, spinner, mark, logo, icon, title])
    row.spacing = 6
    row.alignment = .center
    row.isUserInteractionEnabled = false
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    // The × closes the tab in one tap, as iGhostVT's chips do; it is its own target, not the chip's.
    var closeConfig = UIButton.Configuration.plain()
    closeConfig.image = Lucide.x.image(size: 12, strokeWidth: 2.4)
    closeConfig.baseForegroundColor = Palette.textMuted
    closeConfig.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
    close.configuration = closeConfig
    close.accessibilityLabel = String(localized: "session.bulkTabClose.confirm", defaultValue: "Close tab")
    close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .primaryActionTriggered)
    close.translatesAutoresizingMaskIntoConstraints = false
    addSubview(close)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 32),
      fill.leadingAnchor.constraint(equalTo: leadingAnchor),
      fill.trailingAnchor.constraint(equalTo: trailingAnchor),
      fill.topAnchor.constraint(equalTo: topAnchor),
      fill.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -2),
      close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      close.centerYAnchor.constraint(equalTo: centerYAnchor),
      close.widthAnchor.constraint(equalToConstant: 26),
      close.heightAnchor.constraint(equalToConstant: 26),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      // Centred in the chip when there is room, as before the ×.
      { let center = row.centerXAnchor.constraint(equalTo: centerXAnchor); center.priority = .defaultHigh; return center }(),
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
      logo.widthAnchor.constraint(equalToConstant: 14),
      logo.heightAnchor.constraint(equalToConstant: 14),
    ])
    isAccessibilityElement = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(
    id: String, title text: String, mark agentMark: FilledIcon?, logo agentLogo: UIImage? = nil, icon kind: Lucide, shown: Bool,
    filled: Bool, state: String?,
    terminalAppearance: UIUserInterfaceStyle
  ) {
    tabId = id
    title.text = text
    title.font = .systemFont(ofSize: 14, weight: shown ? .semibold : .regular)
    let titleColor = shown ? Palette.textPrimary : Palette.textSecondary
    // The tab can be created before the new workspace traits propagate through the glass.
    title.textColor = terminalAppearance == .unspecified
      ? titleColor : titleColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: terminalAppearance))
    fill.backgroundColor = filled ? Palette.textPrimary.withAlphaComponent(0.12) : .clear
    let working = state == "working" || state == "monitoring"
    if working { spinner.startAnimating() } else { spinner.stopAnimating() }
    mark.icon = agentMark
    mark.isHidden = agentMark == nil || working
    logo.image = agentLogo
    logo.isHidden = agentLogo == nil || working
    icon.icon = kind
    icon.isHidden = agentMark != nil || agentLogo != nil || working
    let attention = ["permission", "waiting", "blocked", "failed"].contains(state ?? "")
    dot.isHidden = !attention
    dot.backgroundColor = AgentStatusDot.color(for: state ?? "idle")
    accessibilityLabel = text
    accessibilityTraits = shown ? [.button, .selected] : .button
    close.configuration?.baseForegroundColor = shown ? Palette.textSecondary : Palette.textMuted
  }

  override var isHighlighted: Bool {
    didSet { alpha = isHighlighted ? 0.6 : 1 }
  }
}
