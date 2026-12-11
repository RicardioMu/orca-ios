import Foundation

/// The desktop labels its own records `local`. The paired connection supplies their real host identity.
public struct BotGroup: Decodable, Sendable, Equatable, Identifiable {
  public struct Member: Decodable, Sendable, Equatable {
    public let botId: String
    let sessionId: String?
  }

  public struct RemoteMember: Decodable, Sendable, Equatable {
    public let name: String
    public let computer: String
  }

  public struct Thread: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String?
  }

  public struct Latest: Decodable, Sendable, Equatable {
    public let text: String
    public let at: Double
  }

  public let id: String
  public let name: String
  public let folderWorkspaceId: String?
  let hostId: String
  public let revision: Int
  public let createdAt: Double
  public let members: [Member]
  public let remoteMembers: [RemoteMember]?
  public let threads: [Thread]?
  public let latest: Latest?
}

public enum BotGroupListingState: Equatable, Sendable {
  case loading
  case unavailable
  case ready(incomplete: Bool)
  case failed
}

struct BotGroupListing {
  let groups: [BotGroup]
  let incomplete: Bool

  init(_ value: JSONValue) throws {
    guard let rows = value["groups"]?.arrayValue else { throw BotGroupReadError.inconsistentPage }
    var groups: [BotGroup] = []
    var skipped = false
    for row in rows {
      var fields = row.objectValue ?? [:]
      // A malformed optional remote roster or thread entry must not hide a usable group.
      for key in ["members", "remoteMembers", "threads"] {
        if let entries = fields[key]?.arrayValue {
          let usable = entries.filter { entry in
            switch key {
            case "members": return (try? entry.decode(BotGroup.Member.self)) != nil
            case "remoteMembers": return (try? entry.decode(BotGroup.RemoteMember.self)) != nil
            default: return (try? entry.decode(BotGroup.Thread.self)) != nil
            }
          }
          if usable.count != entries.count { skipped = true }
          fields[key] = .array(usable)
        } else if key != "members", let entry = fields[key], !entry.isNull {
          skipped = true
          fields[key] = nil
        }
      }
      guard let group = try? JSONValue.object(fields).decode(BotGroup.self), group.hostId == "local", !group.id.isEmpty else {
        skipped = true
        continue
      }
      groups.append(group)
    }
    guard !groups.isEmpty || rows.isEmpty else { throw BotGroupReadError.inconsistentPage }
    self.groups = groups
    incomplete = skipped
  }
}

public struct BotGroupRoom: Sendable, Equatable {
  public let groupId: String
  public let threadId: String?

  public init(groupId: String, threadId: String? = nil) {
    self.groupId = groupId
    self.threadId = threadId
  }

  var params: [String: JSONValue] {
    var params: [String: JSONValue] = ["groupId": .string(groupId)]
    if let threadId { params["threadId"] = .string(threadId) }
    return params
  }

  func contains(_ message: BotGroupMessage) -> Bool {
    message.groupId == groupId && message.threadId == threadId
  }
}

public struct BotGroupMessage: Decodable, Sendable, Equatable, Identifiable {
  public struct Author: Decodable, Sendable, Equatable {
    public let kind: String
    public let name: String?
    public let id: String?
  }

  public struct Turn: Decodable, Sendable, Equatable {
    public let operationId: String
    public let botName: String
    public let botId: String?
    public let reply: String?
    public let answer: String?
    public let error: String?
  }

  public struct Peer: Decodable, Sendable, Equatable {
    public let name: String
    public let told: Bool?
  }

  public struct RemoteAsk: Decodable, Sendable, Equatable {
    public struct Reply: Decodable, Sendable, Equatable {
      public let text: String?
    }

    public let requestId: String
    public let name: String
    public let environmentId: String?
    public let botId: String?
    public let error: String?
    public let reply: Reply?
  }

  public struct Image: Decodable, Sendable, Equatable {
    public let name: String
  }

  public let id: String
  let groupId: String
  let threadId: String?
  public let sequence: Int
  public let createdAt: Double?
  public let author: Author
  public let text: String
  public let turns: [Turn]
  public let remoteAsks: [RemoteAsk]?
  public let images: [Image]?
  public let requester: Peer?
  public let answeredBy: Peer?
  public let fromItems: Bool?
  public let fromReports: Bool?
  public let mentioned: Bool?
  public let pausedAfter: Int?
  public let rootRequestId: String?
}

public struct BotGroupReply: Decodable, Sendable, Equatable {
  public struct Order: Decodable, Sendable, Equatable {
    public let after: Int
    public let reply: Int
    public let tie: Int?
  }

  public let order: Order
  public let turn: BotGroupMessage.Turn
}

struct BotGroupReplyPosition: Codable, Sendable, Equatable {
  let anchor: Int
  let id: Int

  func follows(_ previous: Self) -> Bool {
    (anchor, id) > (previous.anchor, previous.id)
  }
}

struct BotGroupReplyRange: Encodable, Sendable {
  let first: Int
  let last: Int
  let throughId: Int
  var after: BotGroupReplyPosition? = nil
}

struct BotGroupPage: Decodable, Sendable {
  let group: BotGroup
  let messages: [BotGroupMessage]
  let hasEarlier: Bool
  let replyCursor: Int?
  let replies: [BotGroupReply]?
  let nextReply: BotGroupReplyPosition?

  func validate(room: BotGroupRoom, before: Int?) throws {
    guard group.id == room.groupId, group.hostId == "local",
      messages.allSatisfy({ room.contains($0) && $0.sequence < (before ?? .max) }),
      !hasEarlier || !messages.isEmpty
    else { throw BotGroupReadError.inconsistentPage }
  }
}

enum BotGroupReadError: Error {
  case inconsistentPage
}

public struct BotGroupHistory: Sendable {
  public let group: BotGroup
  public let messages: [BotGroupMessage]
  public let replies: [BotGroupReply]
  public let hasEarlier: Bool

  /// A room read supplies that room's own sessions, including when it is a thread.
  public var attachmentSessionId: String? {
    group.members.lazy.compactMap(\.sessionId).first { $0.hasPrefix("bot-group-member-") && $0 != "bot-group-member-" }
  }

  public static func supportsAttachments(on host: HostStatus?) -> Bool {
    host?.supports(HostCapability.botGroupAttachments) == true && host?.supports(HostCapability.phoneAttachments) == true
  }

  typealias Read = (Int?, BotGroupReplyRange?) async throws -> BotGroupPage

  /// Re-read the visible window from the newest page back. This also bridges a reconnect with
  /// more than one page of new posts and refreshes older posts whose replies arrived in the gap.
  static func recent(retaining previous: Self?, read: Read) async throws -> Self {
    try await recent(retainingThrough: previous?.messages.first?.sequence, read: read)
  }

  private static func recent(retainingThrough retainedFirst: Int?, read: Read) async throws -> Self {
    let firstPage = try await read(nil, nil)
    var page = firstPage
    var byId = Dictionary(firstPage.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var skippedEarlier = false
    while let retainedFirst, let before = page.messages.map(\.sequence).min(), before > retainedFirst, page.hasEarlier {
      try Task.checkCancellation()
      page = try await read(before, nil)
      guard page.group.revision == firstPage.group.revision else { throw BotGroupReadError.inconsistentPage }
      for message in page.messages where byId[message.id] == nil {
        if message.sequence < retainedFirst {
          skippedEarlier = true
        } else {
          byId[message.id] = message
        }
      }
    }
    let messages = byId.values.sorted { $0.sequence < $1.sequence }
    return Self(
      group: firstPage.group, messages: messages,
      replies: try await readReplies(firstPage, messages: messages, read: read), hasEarlier: page.hasEarlier || skippedEarlier)
  }

  func earlier(read: Read) async throws -> Self {
    guard hasEarlier, let before = messages.first?.sequence else { return self }
    let page = try await read(before, nil)
    guard page.group.revision == group.revision else {
      // A roster change can rewrite old turns. Reload through the requested older page as well.
      let boundary = page.messages.map(\.sequence).min() ?? before
      return try await Self.recent(retainingThrough: boundary, read: read)
    }
    let known = Set(messages.map(\.id))
    let loaded = page.messages.filter { !known.contains($0.id) }.sorted { $0.sequence < $1.sequence } + messages
    return Self(
      group: page.group, messages: loaded,
      replies: try await Self.readReplies(page, messages: loaded, read: read), hasEarlier: page.hasEarlier)
  }

  private static func readReplies(_ page: BotGroupPage, messages: [BotGroupMessage], read: Read) async throws -> [BotGroupReply] {
    guard let first = messages.first?.sequence, first > 0, let last = messages.last?.sequence,
      let throughId = page.replyCursor, throughId > 0
    else { return page.replies ?? [] }
    var range = BotGroupReplyRange(first: first, last: last, throughId: throughId)
    var replies: [String: BotGroupReply] = [:]
    while true {
      try Task.checkCancellation()
      let batch = try await read(nil, range)
      guard batch.group.revision == page.group.revision else { throw BotGroupReadError.inconsistentPage }
      for reply in batch.replies ?? [] where (first...last).contains(reply.order.after) {
        replies[reply.turn.operationId] = reply
      }
      guard let next = batch.nextReply else { break }
      if let after = range.after, !next.follows(after) { throw BotGroupReadError.inconsistentPage }
      range.after = next
    }
    return replies.values.sorted {
      ($0.order.after, $0.order.reply, $0.order.tie ?? 0) < ($1.order.after, $1.order.reply, $1.order.tie ?? 0)
    }
  }
}

/// Events are invalidations from one connection. Older hosts send events without a scope.
struct BotGroupChange {
  let groupIds: Set<String>?

  init?(event: JSONValue) {
    if event["type"] == "ready" {
      groupIds = nil
      return
    }
    guard event["type"] == "botsChanged" else { return nil }
    let known: Set<String> = ["bot", "chats", "status", "workers", "automations", "threads", "lookAround", "access", "settings", "items"]
    let kinds = Set(event["kinds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    guard kinds.isEmpty || !kinds.isSubset(of: known) else { return nil }
    let ids = Set((event["groupIds"] ?? event["receivedGroupIds"])?.arrayValue?.compactMap(\.stringValue) ?? [])
    groupIds = ids.isEmpty ? nil : ids
  }
}

extension HostAPI {
  func botGroups() async throws -> BotGroupListing {
    let result = try await connection.request("bots.groups.list", [:])
    return try BotGroupListing(result)
  }

  public func botGroupHistory(_ room: BotGroupRoom, retaining history: BotGroupHistory?) async throws -> BotGroupHistory {
    try await BotGroupHistory.recent(retaining: history) { before, range in
      try await botGroupPage(room, before: before, range: range)
    }
  }

  public func earlierBotGroupHistory(_ room: BotGroupRoom, history: BotGroupHistory) async throws -> BotGroupHistory {
    try await history.earlier { before, range in
      try await botGroupPage(room, before: before, range: range)
    }
  }

  private func botGroupPage(_ room: BotGroupRoom, before: Int?, range: BotGroupReplyRange?) async throws -> BotGroupPage {
    var params = room.params
    params["includeReplies"] = true
    if let before { params["beforeSequence"] = .number(Double(before)) }
    if let range { params["replyRange"] = try JSONValue.encoding(range) }
    let page: BotGroupPage = try await connection.request("bots.groups.read", .object(params)).decode()
    try page.validate(room: room, before: before)
    return page
  }

  public func sendToBotGroup(
    _ room: BotGroupRoom, revision: Int, messageId: UUID, text: String, images: [String] = []
  ) async throws -> BotGroupMessage {
    struct Result: Decodable { let message: BotGroupMessage }
    var params = room.params
    params["revision"] = .number(Double(revision))
    params["messageId"] = .string(messageId.uuidString.lowercased())
    // The desktop parses @Name and @everyone out of the post's text against its current roster.
    params["text"] = .string(text)
    if !images.isEmpty { params["images"] = .array(images.map(JSONValue.string)) }
    let result: Result = try await connection.request("bots.groups.send", .object(params)).decode()
    guard room.contains(result.message), result.message.id == messageId.uuidString.lowercased(),
      result.message.author.kind == "owner"
    else {
      throw BotGroupReadError.inconsistentPage
    }
    return result.message
  }
}
