import Foundation

/// The posts, replies and typed activity the room can display, in history order.
public struct BotGroupTranscriptRow: Equatable, Identifiable, Sendable {
  public enum Activity: Equatable, Sendable {
    case asked(from: String, to: String)
    case told(from: String, to: String)
    case readReply(bot: String, peer: String)
    case readItems(bot: String)
    case followedUp(bot: String)
    case paused(count: Int)
  }

  public enum Content: Equatable, Sendable {
    case owner(text: String, time: Double?)
    case reply(text: String, name: String?, botId: String?, time: Double?, remote: Bool)
    case activity(Activity)
  }

  public let id: String
  public let content: Content

  public func continues(_ previous: Self?) -> Bool {
    switch (content, previous?.content) {
    case (.owner, .owner?): return true
    case let (.reply(_, name, id, _, remote), .reply(_, priorName, priorID, _, priorRemote)?):
      return remote == priorRemote && name == priorName && id != nil && id == priorID
    default: return false
    }
  }

  public static func rows(messages: [BotGroupMessage], replies: [BotGroupReply]) -> [Self] {
    let detached = Dictionary(grouping: replies, by: \.order.after)
    let detachedIDs = Set(replies.map(\.turn.operationId))
    return messages.flatMap { message in
      let body = ([message.text] + (message.images ?? []).map(\.name)).filter { !$0.isEmpty }.joined(separator: "\n")
      var rows: [Self] = []
      if message.author.kind == "owner", !body.isEmpty {
        rows.append(Self(id: "post:\(message.id)", content: .owner(text: body, time: message.createdAt)))
      } else if let activity = activity(for: message) {
        rows.append(Self(id: "post:\(message.id)", content: .activity(activity)))
      } else if !body.isEmpty {
        rows.append(Self(id: "post:\(message.id)", content: .reply(
          text: body, name: message.author.name, botId: message.author.id, time: message.createdAt, remote: false)))
      }
      rows += message.turns.filter { !detachedIDs.contains($0.operationId) }.compactMap(turnRow)
      rows += (message.remoteAsks ?? []).compactMap { ask in
        guard let text = ask.reply?.text ?? ask.error, !text.isEmpty else { return nil }
        let id = ask.environmentId.flatMap { host in ask.botId.map { "\(host):\($0)" } }
        return Self(id: "remote:\(ask.requestId)", content: .reply(text: text, name: ask.name, botId: id, time: nil, remote: true))
      }
      rows += (detached[message.sequence] ?? []).compactMap { turnRow($0.turn) }
      return rows
    }
  }

  private static func turnRow(_ turn: BotGroupMessage.Turn) -> Self? {
    var parts = [turn.reply, turn.error].compactMap { $0 }.filter { !$0.isEmpty }
    if let answer = turn.answer, !answer.isEmpty, !parts.contains(where: { $0.contains(answer) }) { parts.append(answer) }
    guard !parts.isEmpty else { return nil }
    return Self(id: "turn:\(turn.operationId)", content: .reply(
      text: parts.joined(separator: "\n\n"), name: turn.botName, botId: turn.botId, time: nil, remote: false))
  }

  private static func activity(for message: BotGroupMessage) -> Activity? {
    if let count = message.pausedAfter { return .paused(count: count) }
    guard message.author.kind == "bot" else { return nil }
    let name = message.author.name ?? message.turns.first?.botName ?? ""
    if let requester = message.requester {
      let recipient = message.turns.first?.botName ?? name
      return requester.told == true ? .told(from: requester.name, to: recipient) : .asked(from: requester.name, to: recipient)
    }
    if let peer = message.answeredBy { return .readReply(bot: name, peer: peer.name) }
    if message.fromItems == true { return .readItems(bot: name) }
    if message.fromReports == true || message.mentioned == true || message.rootRequestId.map({ $0 != message.id }) == true {
      return .followedUp(bot: name)
    }
    return nil
  }
}
