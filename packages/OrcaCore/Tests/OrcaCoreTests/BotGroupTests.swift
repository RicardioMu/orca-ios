import Foundation
import Testing

@testable import OrcaCore

@Suite struct BotGroupTests {
  private static let group: JSONValue = [
    "id": "group", "hostId": "local", "name": "Test group", "revision": 4, "createdAt": 1,
    "members": [["botId": "bot", "sessionId": "thread-session"]],
    "threads": [["id": "thread", "title": "Test thread"]],
  ]

  private static func post(
    _ sequence: Int, id: String? = nil, text: String = "Synthetic post", thread: String? = "thread", groupId: String = "group"
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "id": .string(id ?? "post-\(sequence)"), "groupId": .string(groupId), "sequence": .number(Double(sequence)),
      "createdAt": 1, "author": ["kind": "owner"], "text": .string(text), "turns": [],
    ]
    if let thread { fields["threadId"] = .string(thread) }
    return .object(fields)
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
    let history = try await BotGroupHistory.recent(retaining: nil) { _, _ in
      try JSONValue.object(["group": Self.group, "messages": [], "hasEarlier": false]).decode()
    }
    var outgoing = BotGroupOutgoing()
    let post = try BotGroupPost(text: "@Sage Bot check this", attachments: [])
    let initialSend = outgoing.begin(post)
    let id = try #require(initialSend).id
    await #expect(throws: ConnectionError.interrupted) {
      _ = try await api.sendToBotGroup(room, revision: 4, messageId: id, text: "@Sage Bot check this")
    }
    let failed = outgoing.fail(id)
    #expect(failed && outgoing.rows(in: history).last?.delivery == .failed)
    let retryAttempt = outgoing.begin(post)
    let retry = try #require(retryAttempt)
    #expect(retry.id == id && outgoing.rows(in: history).last?.delivery == .sending)
    let receipt = try await api.sendToBotGroup(room, revision: 5, messageId: retry.id, text: retry.post.text)
    let acknowledged = outgoing.acknowledge(receipt)
    #expect(acknowledged == post && outgoing.rows(in: history).count == 1)
    #expect(outgoing.rows(in: history).last?.content == .owner(text: post.text, time: 1))
    let sends = host.seenRequests.filter { $0["method"] == "bots.groups.send" }.compactMap { $0["params"] }
    #expect(sends.count == 2)
    #expect(sends.map { $0["revision"] } == [4, 5])
    #expect(sends.allSatisfy {
      $0["messageId"]?.stringValue == id.uuidString.lowercased() && $0["threadId"] == "thread" &&
        $0["text"] == "@Sage Bot check this" && $0["mentions"] == nil
    })
    await connection.close()
  }

  @MainActor @Test(arguments: [false, true]) func projectsSendWhileTheReceiptAndRecentReadAreDelayed(inThread: Bool) async throws {
    let thread = inThread ? "thread" : nil
    let text = inThread ? "@Sage Bot check this" : "Synthetic owner message"
    let prior = inThread ? [Self.post(1)] : []
    let sent = LockedBox<JSONValue?>(nil)
    let staleRead = LockedBox<JSONValue?>(nil)
    let page = LockedBox<[JSONValue]>(prior)
    let holdsRead = LockedBox(false)
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "bots.groups.send": sent.set(request)
      case "bots.groups.read":
        if holdsRead.get() { staleRead.set(request) }
        else { socket.succeed(request, ["group": Self.group, "messages": .array(page.get()), "hasEarlier": false]) }
      default: socket.succeed(request, .null)
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    let api = HostAPI(connection: connection, clientId: "test-phone")
    let room = BotGroupRoom(groupId: "group", threadId: thread)
    let initial = try await api.botGroupHistory(room, retaining: nil)
    var outgoing = BotGroupOutgoing()
    let post = try BotGroupPost(text: text, attachments: [])
    let sendAttempt = outgoing.begin(post)
    let send = try #require(sendAttempt)
    let key = send.id.uuidString.lowercased()
    let sendTask = Task { try await api.sendToBotGroup(room, revision: 4, messageId: send.id, text: send.post.text) }
    await eventually("a send awaiting its receipt") { sent.get() != nil }
    let pending = try #require(outgoing.rows(in: initial).last)
    #expect(pending.id == "post:\(key)" && pending.delivery == .sending)
    #expect(pending.content == .owner(text: text, time: nil))
    let request = try #require(sent.get())
    #expect(request["params"]?["threadId"]?.stringValue == thread)

    holdsRead.set(true)
    let readTask = Task { try await api.botGroupHistory(room, retaining: initial) }
    await eventually("a recent read awaiting a stale page") { staleRead.get() != nil }
    let message = Self.post(2, id: key, text: text, thread: thread)
    let socket = try #require(host.lastSocket)
    socket.succeed(request, ["message": message])
    let receipt = try await sendTask.value
    #expect(receipt.sequence == 2)
    let accepted = outgoing.acknowledge(receipt)
    #expect(accepted == post && !outgoing.isSending)
    #expect(outgoing.rows(in: initial).last?.id == pending.id)
    #expect(outgoing.rows(in: initial).last?.delivery == nil)

    socket.succeed(try #require(staleRead.get()), ["group": Self.group, "messages": .array(prior), "hasEarlier": false])
    let stale = try await readTask.value
    let staleAcknowledged = outgoing.reconcile(stale)
    #expect(staleAcknowledged == nil && outgoing.rows(in: stale).last?.id == pending.id)

    var published = try #require(message.objectValue)
    published["turns"] = [["operationId": "turn", "botName": "Sage Bot", "reply": "Synthetic reply"]]
    page.set(prior + [.object(published)])
    holdsRead.set(false)
    let latest = try await api.botGroupHistory(room, retaining: stale)
    let readAcknowledged = outgoing.reconcile(latest)
    #expect(readAcknowledged == nil)
    let projected = outgoing.rows(in: latest)
    #expect(projected.filter { $0.id == pending.id }.count == 1)
    #expect(projected.last?.id == "turn:turn")
    await connection.close()
  }

  @Test func readCanConfirmFirstAndTheLateReceiptCannotSettleAnotherSend() async throws {
    var outgoing = BotGroupOutgoing()
    let first = try BotGroupPost(text: "first", attachments: [])
    let sendAttempt = outgoing.begin(first)
    let send = try #require(sendAttempt)
    let stored = Self.post(1, id: send.id.uuidString.lowercased(), text: first.text)
    let history = try await BotGroupHistory.recent(retaining: nil) { _, _ in
      try JSONValue.object(["group": Self.group, "messages": [stored], "hasEarlier": false]).decode()
    }
    let accepted = outgoing.reconcile(history)
    #expect(accepted == first)
    let next = try BotGroupPost(text: "second", attachments: [])
    let secondAttempt = outgoing.begin(next)
    let second = try #require(secondAttempt)
    let lateReceipt = outgoing.acknowledge(try stored.decode())
    let lateFailure = outgoing.fail(send.id)
    #expect(lateReceipt == nil && !lateFailure && outgoing.isSending)
    let rows = outgoing.rows(in: history)
    #expect(rows.count == 2)
    #expect(rows.last?.id == "post:\(second.id.uuidString.lowercased())")
  }

  @Test(arguments: [false, true]) func uploadsGroupAttachmentsToTheSelectedRoomAndRetriesTheSamePost(inThread: Bool) async throws {
    let groupSession = "bot-group-member-main"
    let threadSession = "bot-group-member-thread"
    let selected = inThread ? threadSession : groupSession
    let thread = inThread ? "thread" : nil
    let room = BotGroupRoom(groupId: "group", threadId: thread)
    let root = "/store/agent-session-attachments/"
    let imageName = "Synthetic.png"
    let fileName = "Field Notes @ Lab's.pdf"
    let imagePath = root + "image/" + imageName
    let filePath = root + "file/" + fileName
    let stored = LockedBox<JSONValue?>(nil)
    let host = FakeHost { request, socket in
      let params = request["params"]
      switch request["method"]?.stringValue {
      case "bots.groups.read":
        var group = Self.group.objectValue ?? [:]
        let member = params?["threadId"] == "thread" ? threadSession : groupSession
        group["members"] = [["botId": "bot", "sessionId": .string(member)]]
        socket.succeed(request, ["group": .object(group), "messages": [], "hasEarlier": false])
      case "agentSessionAttachment.uploadStart":
        socket.succeed(request, ["uploadId": params?["name"] == .string(imageName) ? "image" : "file"])
      case "agentSessionAttachment.uploadCommit":
        socket.succeed(request, ["path": .string(params?["uploadId"] == "image" ? imagePath : filePath)])
      case "bots.groups.send":
        if let prior = stored.get() {
          socket.succeed(request, ["message": prior])
        } else {
          var message = Self.post(1, id: params?["messageId"]?.stringValue, text: params?["text"]?.stringValue ?? "", thread: thread).objectValue ?? [:]
          if params?["images"] != nil { message["images"] = [["name": .string(imageName), "path": .string(imagePath)]] }
          stored.set(.object(message))
          socket.drop()
        }
      default: socket.succeed(request, .null)
      }
    }
    let api = await AttachmentTests.api(host)
    let history = try await api.botGroupHistory(room, retaining: nil)
    let member = try #require(history.attachmentSessionId)
    #expect(member == selected)
    var image = OutgoingAttachment(kind: .image, name: imageName, data: Data([1, 2, 3]))
    var file = OutgoingAttachment(kind: .file, name: fileName, data: Data("synthetic".utf8))
    image.uploadedPath = try await api.uploadFile(image.data, name: image.name, sessionId: member)
    file.uploadedPath = try await api.uploadFile(file.data, name: file.name, sessionId: member)
    let post = try BotGroupPost(text: inThread ? "@Sage Bot please review" : "", attachments: inThread ? [file, image] : [file])
    let reference = "@\"\(filePath)\""
    #expect(post.text == (inThread ? "@Sage Bot please review\n" + reference : reference))
    #expect(post.imagePaths == (inThread ? [imagePath] : []))
    var outgoing = BotGroupOutgoing()
    let firstAttempt = outgoing.begin(post)
    let first = try #require(firstAttempt)
    await #expect(throws: ConnectionError.interrupted) {
      _ = try await api.sendToBotGroup(room, revision: 4, messageId: first.id, text: post.text, images: post.imagePaths)
    }
    let failed = outgoing.fail(first.id)
    #expect(failed)
    let retryAttempt = outgoing.begin(post)
    let retry = try #require(retryAttempt)
    #expect(retry.id == first.id)
    let accepted = try await api.sendToBotGroup(room, revision: 4, messageId: retry.id, text: post.text, images: post.imagePaths)
    #expect(accepted.images?.map(\.name) ?? [] == (inThread ? [imageName] : []))
    let requests = host.seenRequests
    let starts = requests.filter { $0["method"] == "agentSessionAttachment.uploadStart" }
    #expect(starts.count == 2 && starts.allSatisfy { $0["params"]?["sessionId"] == .string(selected) })
    #expect(!requests.contains { $0["method"] == "clipboard.startImageUpload" })
    let sends = requests.filter { $0["method"] == "bots.groups.send" }.compactMap { $0["params"] }
    #expect(sends.count == 2 && sends.first == sends.last)
    #expect(sends.first?["threadId"]?.stringValue == thread)
    #expect(sends.first?["images"]?.arrayValue == (inThread ? [.string(imagePath)] : nil))
    await api.connection.close()
  }

  @Test func attachmentAdmissionRequiresBothCapabilitiesAndACurrentLocalRoomMember() async throws {
    let groupCapability = JSONValue.string(HostCapability.botGroupAttachments)
    let phoneCapability = JSONValue.string(HostCapability.phoneAttachments)
    #expect(!BotGroupHistory.supportsAttachments(on: nil))
    #expect(!BotGroupHistory.supportsAttachments(on: HostStatus(["capabilities": [phoneCapability]])))
    #expect(!BotGroupHistory.supportsAttachments(on: HostStatus(["capabilities": [groupCapability]])))
    #expect(BotGroupHistory.supportsAttachments(on: HostStatus(["capabilities": [groupCapability, phoneCapability]])))
    var remoteOnly = Self.group.objectValue ?? [:]
    remoteOnly["members"] = [["botId": "invalid", "sessionId": "standalone-chat"]]
    remoteOnly["remoteMembers"] = [["name": "Remote", "computer": "Other host"]]
    let page: BotGroupPage = try JSONValue.object(["group": .object(remoteOnly), "messages": [], "hasEarlier": false]).decode()
    let history = try await BotGroupHistory.recent(retaining: nil) { _, _ in page }
    #expect(history.attachmentSessionId == nil)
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

  @MainActor @Test func reopensCachedRoomsByHostAndThreadAndEvictsDeletedHistory() async throws {
    let main = BotGroupRoom(groupId: "group")
    let thread = BotGroupRoom(groupId: "group", threadId: "thread")
    let sameName = BotGroupRoom(groupId: "same-name")
    var siblingFields = try #require(Self.group.objectValue)
    siblingFields["id"] = "same-name"
    let sibling = JSONValue.object(siblingFields)
    let listing = LockedBox<[JSONValue]>([Self.group, sibling])
    let holdRead = LockedBox(false)
    let heldRead = LockedBox<JSONValue?>(nil)
    let heldReconnectStatus = LockedBox<JSONValue?>(nil)
    let capabilities: JSONValue = ["capabilities": [.string(HostCapability.botGroups)]]
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "status.get":
        if socket.serial > 1 { heldReconnectStatus.set(request) }
        else { socket.succeed(request, capabilities) }
      case "bots.groups.list": socket.succeed(request, ["groups": .array(listing.get())])
      case "bots.groups.read":
        if holdRead.get() { return heldRead.set(request) }
        let thread = request["params"]?["threadId"]?.stringValue
        let groupId = request["params"]?["groupId"]?.stringValue ?? "group"
        let message = Self.post(1, text: thread ?? groupId, thread: thread, groupId: groupId)
        socket.succeed(request, ["group": groupId == "group" ? Self.group : sibling, "messages": [message], "hasEarlier": false])
      default: socket.succeed(request, [:])
      }
    }
    let offer = PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: host.publicKeyB64)
    let session = HostSession(host: PairedHost(name: "Synthetic desktop", offer: offer), clientId: "test-phone", dialer: host, logStore: nil)
    #expect(session.cachedBotGroupHistory(main) == nil)
    #expect(session.cachedBotGroupHistory(thread) == nil)
    session.start()
    await eventually("the complete group list") { session.botGroupListingState == .ready(incomplete: false) }
    let mainHistory = try await session.api.botGroupHistory(main, retaining: nil)
    let threadHistory = try await session.api.botGroupHistory(thread, retaining: nil)
    let siblingHistory = try await session.api.botGroupHistory(sameName, retaining: nil)
    session.rememberBotGroupHistory(mainHistory, room: main)
    session.rememberBotGroupHistory(threadHistory, room: thread)
    session.rememberBotGroupHistory(siblingHistory, room: sameName)
    session.rememberBotGroupHistory(threadHistory, room: main)
    #expect(session.cachedBotGroupHistory(main)?.messages.first?.text == "group")
    #expect(session.cachedBotGroupHistory(thread)?.messages.first?.text == "thread")
    #expect(session.cachedBotGroupHistory(sameName)?.messages.first?.text == "same-name")
    let otherHost = HostSession(host: PairedHost(name: "Other desktop", offer: offer), clientId: "test-phone", dialer: host, logStore: nil)
    #expect(otherHost.cachedBotGroupHistory(main) == nil)
    #expect(host.seenRequests.filter { $0["method"] == "bots.groups.read" }.count == 3)

    holdRead.set(true)
    let refresh = Task { try await session.api.botGroupHistory(thread, retaining: threadHistory) }
    await eventually("the reopened thread's delayed refresh") { heldRead.get() != nil }
    #expect(session.cachedBotGroupHistory(thread)?.messages.map(\.text) == ["thread"])
    let request = try #require(heldRead.get())
    let socket = try #require(host.lastSocket)
    socket.succeed(request, ["group": Self.group, "messages": [Self.post(1, text: "thread"), Self.post(2, text: "missed reply")], "hasEarlier": false])
    let refreshed = try await refresh.value
    session.rememberBotGroupHistory(refreshed, room: thread)
    #expect(session.cachedBotGroupHistory(thread)?.messages.map(\.text) == ["thread", "missed reply"])

    holdRead.set(false)
    socket.drop()
    await eventually("a disconnected room") { session.connectionState != .connected }
    #expect(session.cachedBotGroupHistory(thread)?.messages.last?.text == "missed reply")
    await eventually("the next connection awaiting capability checks") { heldReconnectStatus.get() != nil }
    #expect(!session.canReadBotGroups)
    #expect(session.cachedBotGroupHistory(thread)?.messages.last?.text == "missed reply")
    let newSocket = try #require(host.lastSocket)
    newSocket.succeed(try #require(heldReconnectStatus.get()), capabilities)
    await eventually("the reconnected host is ready for room reads") { session.canReadBotGroups }

    var group = try #require(Self.group.objectValue)
    group["threads"] = [["unexpected": true]]
    listing.set([.object(group), sibling])
    session.nudge()
    await eventually("an incomplete group list") { session.botGroupListingState == .ready(incomplete: true) }
    #expect(session.cachedBotGroupHistory(thread) != nil)

    group["threads"] = []
    listing.set([.object(group), sibling])
    session.nudge()
    await eventually("the thread removal") { !session.isBotGroupRoomAvailable(thread) }
    #expect(session.cachedBotGroupHistory(thread) == nil)
    #expect(session.cachedBotGroupHistory(main) != nil)
    listing.set([sibling])
    session.nudge()
    await eventually("the group removal") { !session.isBotGroupRoomAvailable(main) }
    #expect(session.cachedBotGroupHistory(main) == nil)
    #expect(session.cachedBotGroupHistory(sameName) != nil)
    session.stop()
    #expect(session.cachedBotGroupHistory(sameName) == nil)
    let replacement = HostSession(host: PairedHost(name: "Synthetic desktop", offer: offer), clientId: "other-account", dialer: host, logStore: nil)
    #expect(replacement.cachedBotGroupHistory(main) == nil)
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
