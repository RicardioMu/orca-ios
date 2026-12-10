import Foundation
import Testing

@testable import OrcaCore

@Suite struct BotGroupTests {
  private static let group: JSONValue = [
    "id": "group", "hostId": "local", "name": "Test group", "revision": 4, "createdAt": 1,
    "members": [["botId": "bot", "sessionId": "thread-session"]],
    "threads": [["id": "thread", "title": "Test thread"]],
  ]

  private static func post(_ sequence: Int, id: String? = nil, text: String = "Synthetic post") -> JSONValue {
    [
      "id": .string(id ?? "post-\(sequence)"), "groupId": "group", "threadId": "thread", "sequence": .number(Double(sequence)),
      "createdAt": 1, "author": ["kind": "owner"], "text": .string(text), "turns": [],
    ]
  }

  private static func publishedReply(_ id: String, after: Int) -> JSONValue {
    ["order": ["after": .number(Double(after)), "reply": 1],
     "turn": ["operationId": .string(id), "botName": "Sage Bot", "reply": "Synthetic reply"]]
  }

  @MainActor @Test func recoversMissedPagesAndPaginatesDetachedReplies() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "bots.groups.list":
        socket.succeed(request, ["groups": .array([Self.group])])
      case "bots.groups.read":
        let params = request["params"]
        if let range = params?["replyRange"] {
          let first = range["first"]?.intValue ?? 1
          if first > 2 {
            socket.succeed(request, ["group": Self.group, "messages": [], "hasEarlier": false, "replies": []])
          } else if range["after"] == nil {
            socket.succeed(request, [
              "group": Self.group, "messages": [], "hasEarlier": false,
              "replies": [Self.publishedReply("late", after: 2)], "nextReply": ["anchor": 2, "id": 4],
            ])
          } else {
            socket.succeed(request, [
              "group": Self.group, "messages": [], "hasEarlier": false,
              "replies": [Self.publishedReply("late", after: 2), Self.publishedReply("new", after: 4)],
            ])
          }
        } else {
          let newest = socket.serial == 1 ? 2 : 6
          let last = min(newest, (params?["beforeSequence"]?.intValue ?? (newest + 1)) - 1)
          let first = max(1, last - 1)
          socket.succeed(request, [
            "group": Self.group, "hasEarlier": .bool(first > 1), "replyCursor": socket.serial == 1 ? 0 : 7,
            "messages": .array((first...last).map { Self.post($0) }),
          ])
        }
      default: socket.succeed(request, .null)
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    let api = HostAPI(connection: connection, clientId: "test-phone")
    let room = BotGroupRoom(groupId: "group", threadId: "thread")
    let groups = try await api.botGroups()
    #expect(groups.groups.first?.id == room.groupId)
    let initial = try await api.botGroupHistory(room, retaining: nil)
    #expect(initial.messages.map(\.sequence) == [1, 2])
    host.lastSocket?.drop()
    await eventually("a new connection") { host.dialCount == 2 }
    let resumed = try await api.botGroupHistory(room, retaining: initial)
    #expect(resumed.messages.map(\.sequence) == [1, 2, 3, 4, 5, 6])
    #expect(resumed.replies.map(\.turn.operationId) == ["late", "new"])
    #expect(!resumed.hasEarlier)
    let latest = try await api.botGroupHistory(room, retaining: nil)
    let older = try await api.earlierBotGroupHistory(room, history: latest)
    #expect(older.messages.map(\.sequence) == [3, 4, 5, 6])
    #expect(older.hasEarlier)
    let reads = host.seenRequests.filter { $0["method"] == "bots.groups.read" }.compactMap { $0["params"] }
    #expect(reads.allSatisfy { $0["threadId"] == "thread" && $0["includeReplies"] == true })
    #expect(reads.contains { $0["replyRange"]?["after"] == ["anchor": 2, "id": 4] })
    await connection.close()
  }

  @Test func earlierReadAfterRevisionChangeIncludesRequestedAndPreviouslyLoadedPages() async throws {
    let previousPage = try Self.historyPage(revision: 4, first: 4, last: 5, hasEarlier: true)
    let olderPage = try Self.historyPage(revision: 5, first: 2, last: 3, hasEarlier: true)
    let recentPage = try Self.historyPage(revision: 5, first: 5, last: 6, hasEarlier: true)
    let middlePage = try Self.historyPage(revision: 5, first: 3, last: 4, hasEarlier: true)
    let oldestPage = try Self.historyPage(revision: 5, first: 1, last: 2, hasEarlier: false)
    let history = try await BotGroupHistory.recent(retaining: nil) { _, _ in previousPage }
    var cursors: [Int?] = []
    let expanded = try await history.earlier { before, _ in
      cursors.append(before)
      switch before {
      case 4: return olderPage
      case nil: return recentPage
      case 5: return middlePage
      case 3: return oldestPage
      default: throw BotGroupReadError.inconsistentPage
      }
    }
    #expect(cursors == [4, nil, 5, 3])
    #expect(expanded.group.revision == 5)
    #expect(expanded.messages.map(\.sequence) == [2, 3, 4, 5, 6])
    #expect(expanded.hasEarlier)
  }

  private static func historyPage(revision: Int, first: Int, last: Int, hasEarlier: Bool) throws -> BotGroupPage {
    var fields = Self.group.objectValue ?? [:]
    fields["revision"] = .number(Double(revision))
    return try JSONValue.object([
      "group": .object(fields), "messages": .array((first...last).map { Self.post($0) }), "hasEarlier": .bool(hasEarlier),
    ]).decode()
  }

  @Test func groupListingKeepsUsableRowsAndReportsUnreadableData() throws {
    var fields = Self.group.objectValue ?? [:]
    fields["members"] = [["botId": "usable"], ["unexpected": true]]
    fields["remoteMembers"] = [["name": "Remote", "computer": "Laptop"], ["name": "Incomplete"]]
    let partial = try BotGroupListing(["groups": [.object(fields), ["unexpected": true]]])
    #expect(partial.incomplete)
    #expect(partial.groups.count == 1)
    #expect(partial.groups.first?.members.map(\.botId) == ["usable"])
    #expect(partial.groups.first?.remoteMembers?.map(\.name) == ["Remote"])
    let empty = try BotGroupListing(["groups": []])
    #expect(!empty.incomplete && empty.groups.isEmpty)
    #expect(throws: BotGroupReadError.self) { try BotGroupListing(["groups": [["unexpected": true]]]) }
    #expect(throws: BotGroupReadError.self) { try BotGroupListing([:]) }
  }

  @Test func retriesAnUnconfirmedSendByItsOriginalIdAndUsesTextForMentions() async throws {
    let stored = LockedBox<JSONValue?>(nil)
    let host = FakeHost { request, socket in
      guard request["method"] == "bots.groups.send", let params = request["params"],
        let id = params["messageId"]?.stringValue, let text = params["text"]?.stringValue
      else { return socket.succeed(request, .null) }
      if let prior = stored.get() {
        socket.succeed(request, ["message": prior])
      } else {
        stored.set(Self.post(1, id: id, text: text))
        socket.drop()
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    let api = HostAPI(connection: connection, clientId: "test-phone")
    let room = BotGroupRoom(groupId: "group", threadId: "thread")
    let id = UUID()
    await #expect(throws: ConnectionError.interrupted) {
      try await api.sendToBotGroup(room, revision: 4, messageId: id, text: "@Sage Bot check this")
    }
    try await api.sendToBotGroup(room, revision: 5, messageId: id, text: "@Sage Bot check this")
    let sends = host.seenRequests.filter { $0["method"] == "bots.groups.send" }.compactMap { $0["params"] }
    #expect(sends.count == 2)
    #expect(sends.map { $0["revision"] } == [4, 5])
    #expect(sends.allSatisfy {
      $0["messageId"]?.stringValue == id.uuidString.lowercased() && $0["threadId"] == "thread" &&
        $0["text"] == "@Sage Bot check this" && $0["mentions"] == nil
    })
    await connection.close()
  }

  @Test func readsOnlyTheRequestedRoom() throws {
    let page: BotGroupPage = try JSONValue.object([
      "group": Self.group, "messages": [Self.post(1)], "hasEarlier": false,
    ]).decode()
    #expect(throws: BotGroupReadError.self) { try page.validate(room: BotGroupRoom(groupId: "group"), before: nil) }
    #expect(throws: BotGroupReadError.self) {
      try page.validate(room: BotGroupRoom(groupId: "group", threadId: "thread"), before: 1)
    }
  }

  @Test func scopesGroupChangesAndKeepsUnscopedReconnectInvalidations() {
    #expect(BotGroupChange(event: ["type": "botsChanged", "kinds": ["groups"], "groupIds": ["group"]])?.groupIds == ["group"])
    #expect(BotGroupChange(event: ["type": "botsChanged", "kinds": ["items"]]) == nil)
    let ready = BotGroupChange(event: ["type": "ready"])
    #expect(ready != nil && ready?.groupIds == nil)
  }

  @MainActor @Test(arguments: [false, true]) func unsupportedGroupListingKeepsStandaloneBots(advertised: Bool) async {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "status.get":
        socket.succeed(request, ["capabilities": advertised ? [.string(HostCapability.botGroups)] : []])
      case "bots.groups.list":
        socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "method_not_found"]])
      case "bots.list":
        socket.succeed(request, ["botsEnabled": true, "bots": [["id": "solo", "name": "Solo", "folderWorkspaceId": "solo-home"]]])
      case "worktree.ps":
        socket.succeed(request, ["worktrees": []])
      case "runtime.clientEvents.subscribe":
        socket.stream(request, ["type": "ready", "subscriptionId": "synthetic-events"])
      default: socket.succeed(request, [:])
      }
    }
    let offer = PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: host.publicKeyB64)
    let session = HostSession(host: PairedHost(name: "Synthetic desktop", offer: offer), clientId: "test-phone", dialer: host, logStore: nil)
    session.start()
    await eventually("the old desktop's standalone bot") { session.bots.bots.first?.id == "solo" }
    await eventually("unsupported group listing") { session.botGroupListingState == .unavailable }
    #expect(host.seenRequests.contains { $0["method"] == "bots.groups.list" } == advertised)
    #expect(host.seenRequests.filter { $0["method"] == "status.get" }.count == 1)
    #expect(session.botGroups.isEmpty)
    session.stop()
  }

  @MainActor @Test func foregroundRefreshUsesTheExistingStatusRead() async {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "status.get": socket.succeed(request, ["capabilities": [.string(HostCapability.botGroups)]])
      case "bots.groups.list": socket.succeed(request, ["groups": .array([Self.group])])
      case "worktree.ps": socket.succeed(request, ["worktrees": []])
      default: socket.succeed(request, [:])
      }
    }
    let offer = PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: host.publicKeyB64)
    let session = HostSession(host: PairedHost(name: "Synthetic desktop", offer: offer), clientId: "test-phone", dialer: host, logStore: nil)
    session.setBotGroupsForeground(false)
    session.start()
    await eventually("the normal host status") { session.status?.supports(HostCapability.botGroups) == true }
    #expect(session.botGroupListingState == .loading)
    #expect(!host.seenRequests.contains { $0["method"] == "bots.groups.list" })
    session.setBotGroupsForeground(true)
    session.nudge()
    await eventually("the foreground group list") { session.botGroupListingState == .ready(incomplete: false) }
    #expect(session.botGroups.first?.id == "group")
    #expect(host.seenRequests.filter { $0["method"] == "status.get" }.count == 1)
    session.stop()
  }
}
