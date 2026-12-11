import Foundation

/// The posts, replies and typed activity the room can display, in history order.
public struct BotGroupTranscriptRow: Equatable, Identifiable, Sendable {
  public enum Delivery: Equatable, Sendable {
    case sending, failed
  }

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
  public let delivery: Delivery?

  fileprivate init(id: String, content: Content, delivery: Delivery? = nil) {
    self.id = id
    self.content = content
    self.delivery = delivery
  }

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

/// Local sends for one room controller. Read and pagination state stay in the authoritative history.
public struct BotGroupOutgoing {
  public struct Send: Sendable {
    public let id: UUID
    public let post: BotGroupPost
    fileprivate var delivery: BotGroupTranscriptRow.Delivery = .sending

    fileprivate var key: String { id.uuidString.lowercased() }
  }

  private var pending: Send?
  private var acknowledged: [String: BotGroupMessage] = [:]

  public init() {}

  public var isSending: Bool { pending?.delivery == .sending }

  public mutating func begin(_ post: BotGroupPost) -> Send? {
    guard !post.preview.isEmpty, !isSending else { return nil }
    let id = pending.flatMap { $0.post == post ? $0.id : nil } ?? UUID()
    let send = Send(id: id, post: post)
    pending = send
    return send
  }

  public mutating func fail(_ id: UUID) -> Bool {
    guard pending?.id == id else { return false }
    pending?.delivery = .failed
    return true
  }

  public mutating func acknowledge(_ message: BotGroupMessage) -> BotGroupPost? {
    guard let pending, pending.key == message.id else { return nil }
    self.pending = nil
    acknowledged[message.id] = message
    return pending.post
  }

  public mutating func reconcile(_ history: BotGroupHistory) -> BotGroupPost? {
    for message in history.messages { acknowledged.removeValue(forKey: message.id) }
    guard let pending, history.messages.contains(where: { $0.id == pending.key }) else { return nil }
    self.pending = nil
    return pending.post
  }

  public func rows(in history: BotGroupHistory) -> [BotGroupTranscriptRow] {
    let messages = acknowledged.isEmpty
      ? history.messages : (history.messages + Array(acknowledged.values)).sorted { $0.sequence < $1.sequence }
    var rows = BotGroupTranscriptRow.rows(messages: messages, replies: history.replies)
    if let pending {
      rows.append(BotGroupTranscriptRow(id: "post:\(pending.key)", content: .owner(text: pending.post.preview, time: nil), delivery: pending.delivery))
    }
    return rows
  }
}
