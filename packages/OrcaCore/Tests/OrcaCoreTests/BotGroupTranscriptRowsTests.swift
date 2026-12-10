import Testing

@testable import OrcaCore

@Suite struct BotGroupTranscriptRowsTests {
  private static let owner: JSONValue = ["kind": "owner"]
  private static let avery: JSONValue = ["kind": "bot", "id": "avery", "name": "Avery"]
  private static let morgan: JSONValue = ["kind": "bot", "id": "morgan", "name": "Morgan"]

  @Test func keepsCompleteMarkdownAndGroupsBySenderIdentity() throws {
    let markdown = """
      ## Sample heading

      A **bold** word and `inline_code`.

      1. Ordered
      2. Example

      - Bullet

      > Quoted words

      ```swift
      let sample = 42
      ```

      [Site](https://example.com) and [item](item:42).
      Literal \\* and unmatched **marks.
      """
    let long = String(repeating: "This sample paragraph wraps across several lines.\n\n", count: 20)
    let messages = try [
      post(1, author: Self.owner, text: "Could you check **the sample**?"),
      post(2, author: Self.avery, text: markdown),
      post(3, author: Self.avery, text: long),
      post(4, author: Self.morgan, text: long),
      post(5, author: Self.morgan, text: "Morgan followed up"),
    ]
    let rows = BotGroupTranscriptRow.rows(messages: messages, replies: [])
    #expect(rows.map(\.id) == ["post:1", "post:2", "post:3", "post:4", "post:5"])
    #expect(rows[0].content == .owner(text: "Could you check **the sample**?", time: 1))
    #expect(rows[1].content == .reply(text: markdown, name: "Avery", botId: "avery", time: 2, remote: false))
    #expect(rows[2].content == .reply(text: long, name: "Avery", botId: "avery", time: 3, remote: false))
    #expect(rows[3].content == .reply(text: long, name: "Morgan", botId: "morgan", time: 4, remote: false))
    #expect(rows[4].content == .reply(text: "Morgan followed up", name: "Morgan", botId: "morgan", time: 5, remote: false))
    #expect(!rows[1].continues(rows[0]))
    #expect(rows[2].continues(rows[1]))
    #expect(!rows[3].continues(rows[2]))
  }

  @Test func rendersTypedEventsAndPreservesDetachedReplyOrder() throws {
    let reply: JSONValue = ["operationId": "answer", "botName": "Morgan", "botId": "morgan", "reply": "**Done**"]
    let detached: BotGroupReply = try JSONValue.object([
      "order": ["after": 1, "reply": 1], "turn": reply,
    ]).decode()
    let messages = try [
      post(1, author: Self.owner, text: "Please check", fields: ["turns": .array([reply])]),
      post(2, author: Self.avery, text: "fallback event prose", fields: [
        "requester": ["name": "Avery", "told": true],
        "turns": [["operationId": "later", "botName": "Morgan", "botId": "morgan"]],
      ]),
      post(3, author: Self.morgan, text: "not used", fields: ["answeredBy": ["name": "Avery"]]),
      post(4, author: Self.morgan, text: "not used", fields: ["rootRequestId": "1"]),
      post(5, author: Self.morgan, text: "not used", fields: ["fromItems": true]),
      post(6, author: Self.morgan, text: "not used", fields: ["pausedAfter": 4]),
    ]
    let rows = BotGroupTranscriptRow.rows(messages: messages, replies: [detached])
    #expect(rows.map(\.id) == ["post:1", "turn:answer", "post:2", "post:3", "post:4", "post:5", "post:6"])
    #expect(rows[1].content == .reply(text: "**Done**", name: "Morgan", botId: "morgan", time: nil, remote: false))
    #expect(rows[2].content == .activity(.told(from: "Avery", to: "Morgan")))
    #expect(rows[3].content == .activity(.readReply(bot: "Morgan", peer: "Avery")))
    #expect(rows[4].content == .activity(.followedUp(bot: "Morgan")))
    #expect(rows[5].content == .activity(.readItems(bot: "Morgan")))
    #expect(rows[6].content == .activity(.paused(count: 4)))
  }

  private func post(_ sequence: Int, author: JSONValue, text: String, fields: [String: JSONValue] = [:]) throws -> BotGroupMessage {
    let values: [String: JSONValue] = [
      "id": .string(String(sequence)), "groupId": "synthetic", "sequence": .number(Double(sequence)),
      "createdAt": .number(Double(sequence)), "author": author, "text": .string(text), "turns": [],
    ]
    return try JSONValue.object(values.merging(fields) { _, supplied in supplied }).decode()
  }
}
