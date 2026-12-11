#if DEBUG && targetEnvironment(simulator)
import OrcaCore
import UIKit

/// A network-free room for checking the transcript and composer in a simulator.
@MainActor
enum BotGroupPreview {
  static func make() -> BotGroupViewController? {
    let arguments = ProcessInfo.processInfo.arguments
    guard let group = try? fixtures.decode(BotGroup.self), let posts = try? Self.posts.decode([BotGroupMessage].self) else { return nil }
    let offer = PairingOffer(endpoint: "ws://preview.invalid", deviceToken: "preview", publicKeyB64: "")
    let session = HostSession(host: PairedHost(name: "Preview", offer: offer), clientId: "preview", logStore: nil)
    let controller = BotGroupViewController(session: session, group: group)
    controller.title = group.name
    controller.showPreview(
      messages: posts, keyboard: arguments.contains("--preview-group-keyboard"),
      atTop: arguments.contains("--preview-group-top"),
      attachments: arguments.contains("--preview-group-attachments") ? Self.attachments() : [])
    return controller
  }

  private static func attachments() -> [OutgoingAttachment] {
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
      UIColor.systemBlue.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
      UIColor.white.setFill()
      context.cgContext.fillEllipse(in: CGRect(x: 17, y: 17, width: 30, height: 30))
    }.pngData() ?? Data()
    return [
      OutgoingAttachment(kind: .image, name: "Synthetic.png", data: picture, uploadedPath: "/preview/Synthetic.png"),
      OutgoingAttachment(kind: .file, name: "Field Notes @ Lab.txt", data: Data("Synthetic file".utf8), uploadedPath: "/preview/Field Notes @ Lab.txt"),
    ]
  }

  private static let fixtures: JSONValue = [
    "id": "preview-room", "hostId": "local", "revision": 1, "name": "Field Notes",
    "createdAt": 1, "members": [["botId": "avery"], ["botId": "morgan"]],
  ]

  private static var posts: JSONValue {
    let avery: JSONValue = ["kind": "bot", "id": "avery", "name": "Avery"]
    let morgan: JSONValue = ["kind": "bot", "id": "morgan", "name": "Morgan"]
    return [
      post(1, author: ["kind": "owner"], text: "@Avery Can you summarize the **sample review**?"),
      post(2, author: avery, text: "Avery told Morgan", fields: [
        "requester": ["name": "Avery", "told": true],
        "turns": [["operationId": "followup", "botName": "Morgan", "botId": "morgan"]],
      ]),
      post(3, author: avery, text: """
        ## Sample review

        The **main finding** belongs near the top. Use `sample_count` to double-check it.

        - Confirm the input.
        - Check the report.

        > The report uses synthetic data.

        ```text
        sample_count = 42
        expected_count = 42
        ```

        See [the example](https://example.com) and [the sample item](item:42).
        """),
      post(4, author: avery, text: "Plain-text update. The sample is ready. Unclosed **markup stays readable."),
      post(5, author: morgan, text: "## Follow-up\n\n" + String(repeating:
        "This longer paragraph tests reading across several lines on a narrow phone, with no interruption from the composer.\n\n", count: 6)),
      post(6, author: ["kind": "owner"], text: "Thanks. I’ll check the output."),
    ]
  }

  private static func post(_ sequence: Int, author: JSONValue, text: String, fields: [String: JSONValue] = [:]) -> JSONValue {
    let values: [String: JSONValue] = [
      "id": .string("preview-\(sequence)"), "groupId": "preview-room", "sequence": .number(Double(sequence)),
      "author": author, "text": .string(text), "createdAt": .number(1_787_000_000_000 + Double(sequence) * 60_000), "turns": [],
    ]
    return .object(values.merging(fields) { _, supplied in supplied })
  }
}
#endif
