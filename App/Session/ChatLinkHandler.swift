import OrcaCore
import SafariServices
import UIKit

/// Transcript links follow the phone's browser preference in every chat.
@MainActor
final class ChatLinkHandler {
  private var lastOpenedURL: (url: URL, at: Date)?

  func open(_ url: URL, from presenter: UIViewController, anchor: UIView, onItem: ((String) -> Void)? = nil) {
    // One tap can arrive twice from the Markdown view.
    let now = Date()
    if let lastOpenedURL, lastOpenedURL.url == url, now.timeIntervalSince(lastOpenedURL.at) <= 1 { return }
    lastOpenedURL = (url, now)
    if url.scheme == "item", let onItem {
      let value = String(url.absoluteString.dropFirst("item:".count))
      if let number = Int(value), number > 0 { onItem(String(number)) }
      return
    }
    guard url.scheme == "http" || url.scheme == "https" else {
      UIApplication.shared.open(url)
      return
    }
    let inApp = { [weak presenter] in presenter?.present(SFSafariViewController(url: url), animated: true) }
    let safari = { UIApplication.shared.open(url) }
    switch PhoneSettings.linkOpenMode {
    case .orcaBrowser: inApp()
    case .phoneBrowser: safari()
    case .ask:
      let sheet = UIAlertController(title: url.host, message: url.absoluteString, preferredStyle: .actionSheet)
      sheet.addAction(UIAlertAction(title: String(localized: "orcaios.links.inApp", defaultValue: "Open here"), style: .default) { _ in inApp() })
      sheet.addAction(UIAlertAction(title: String(localized: "orcaios.links.safari", defaultValue: "Open in Safari"), style: .default) { _ in safari() })
      sheet.addAction(UIAlertAction(title: String(localized: "common.copy", defaultValue: "Copy"), style: .default) { _ in
        UIPasteboard.general.url = url
      })
      sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
      sheet.popoverPresentationController?.sourceView = anchor
      sheet.popoverPresentationController?.sourceRect = anchor.bounds
      presenter.present(sheet, animated: true)
    }
  }

  static func openBotItem(_ reference: String, session: HostSession, from presenter: UIViewController) {
    Task { [weak presenter] in
      do {
        if let page = try await session.api.botItem(uid: reference) {
          guard presenter?.viewIfLoaded?.window != nil else { return }
          presenter?.navigationController?.pushViewController(BotItemViewController(session: session, item: page.item), animated: true)
          return
        }
        showUnavailable(from: presenter)
      } catch {
        showUnavailable(from: presenter)
      }
    }
  }

  static func showUnavailable(from presenter: UIViewController?) {
    guard let presenter, presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
    let alert = UIAlertController(
      title: String(localized: "bots.groups.linkUnavailable", defaultValue: "Couldn’t open this link"), message: nil, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    presenter.present(alert, animated: true)
  }
}
