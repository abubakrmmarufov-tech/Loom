import Foundation
import LoomCore

private let list = CGSize(width: 420, height: 1360)
private let middle = CGPoint(x: 210, y: 500)

extension Scenario {
    static let chatLists: [Scenario] = [
        Scenario("chatlist-live", "3,000 chats flung while typing, online, unread and preview updates land on visible rows", size: list, seed: 21,
                 state: { ["chats": .list($0.chats(3000))] },
                 step: { stage, frame in
                     stage.fling(frame, pattern: [-1, -1, 1], at: middle)
                     if frame % 2 == 0 {
                         let top = min(2900, frame / 2)
                         stage.apply("chats", (0..<12).map { _ in
                             let index = min(2999, top + stage.data.random.int(0..<60))
                             let fields: [String: Value]
                             switch stage.data.random.int(0..<4) {
                             case 0: fields = ["typing": .string(stage.data.random.chance(0.6) ? stage.data.random.pick(SeededData.names) : "")]
                             case 1: fields = ["online": .bool(stage.data.random.chance(0.5))]
                             case 2: fields = ["unread": .int(stage.data.random.int(0..<1500))]
                             default: fields = ["text": .string(stage.data.sentence(4..<20)), "typing": .string("")]
                             }
                             return .patch(key: .int(index), fields: fields, at: index)
                         }, animation: 0.2)
                     }
                     if frame % 60 == 30 { stage.set("connection", .string(frame % 120 == 30 ? "Updating…" : "Chats")) }
                 }),
        Scenario("chatlist-reorder", "New messages move chats to the top with animation, four at a time, during a slow scroll", size: list, seed: 22,
                 state: { ["chats": .list($0.chats(600))] },
                 step: { stage, frame in
                     if frame % 6 == 0 {
                         stage.apply("chats", (0..<4).map { offset in
                             let index = stage.data.random.int(0..<40)
                             return .patch(key: .int(index), fields: ["order": .int(-frame * 4 - offset), "unread": .int(frame + offset + 1), "text": .string(stage.data.sentence(4..<20))], at: index)
                         }, animation: 0.3)
                     }
                     stage.fling(frame, every: 80, speed: 60, pattern: [-1, 1], at: middle)
                 }),
        Scenario("chatlist-folders", "Swiping between four folder lists with the segment pill following the drag", size: list, seed: 23,
                 state: { ["all": .list($0.chats(400)), "people": .list($0.chats(300)), "groups": .list($0.chats(300)), "channels": .list($0.chats(300))] },
                 step: { stage, frame in
                     let cycle = frame % 60
                     let direction = [-1.0, -1, -1, 1][frame / 60 % 4]
                     if cycle <= 24 { stage.wheel(0, dx: cycle == 24 ? 0 : direction * 18, phase: cycle == 0 ? 1 : cycle == 24 ? 4 : 2, at: middle) }
                     if frame % 3 == 0 {
                         stage.apply("all", (0..<4).map { .patch(key: .int((frame + $0 * 5) % 21), fields: ["unread": .int(frame + $0 + 1)], at: (frame + $0 * 5) % 21) })
                         stage.apply("people", (0..<4).map { .patch(key: .int((frame + $0 * 5) % 21), fields: ["text": .string(stage.data.sentence(4..<20))], at: (frame + $0 * 5) % 21) })
                     }
                 }),
        Scenario("chatlist-hover-sweep", "The pointer sweeps rows with hover fills, tooltips and a live preview card over a scrolling list", size: CGSize(width: 480, height: 1360), seed: 24,
                 state: { ["chats": .list($0.chats(500))] },
                 step: { stage, frame in
                     let sweep = Double(frame % 80) / 80
                     stage.hover(at: CGPoint(x: 60 + 90 * sweep, y: 20 + 1320 * (frame / 80 % 2 == 0 ? sweep : 1 - sweep)))
                     if frame % 3 == 0 { stage.wheel(-30, phase: 0, at: CGPoint(x: 60, y: 500)) }
                 }),
        Scenario("still-spinner", "Nothing moves in a full chat list but the small spinner beside the connecting title", size: list, seed: 25,
                 state: { ["chats": .list($0.chats(3000))] },
                 step: { _, _ in }),
    ]
}
