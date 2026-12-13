import Foundation

private func data(_ s: String) -> Data { Data(s.utf8) }

@MainActor private func unconnectedLink() -> SocketLink {
    SocketLink(url: URL(string: "ws://127.0.0.1:1")!, tokenFile: URL(fileURLWithPath: "/nonexistent"), tokenHeader: "x-token", hello: Data())
}

let socketLinkTests: [TestCase] = [
    test("should wait 1, 2, 5 then 10 seconds between reconnects") {
        var b = SocketLink.Backoff()
        expectEqual([b.next(), b.next(), b.next(), b.next(), b.next()], [1, 2, 5, 10, 10])
    },
    test("should start the waits again from one second when reset") {
        var b = SocketLink.Backoff()
        _ = b.next(); _ = b.next()
        b.reset()
        expectEqual(b.next(), 1)
    },
    test("should read an error reply's message") {
        expectEqual(SocketLink.errorText(data(#"{"id":"r1","type":"error","message":"unknown request"}"#)), "unknown request")
    },
    test("should give a generic text when an error reply has no message") {
        expectEqual(SocketLink.errorText(data(#"{"id":"r1","type":"error"}"#)), "error")
    },
    test("should read no error from a reply that succeeded or is not JSON") {
        expectEqual(SocketLink.errorText(data(#"{"id":"r1","type":"ok"}"#)), nil)
        expectEqual(SocketLink.errorText(data("nope")), nil)
    },
    test("should tell a change push from a reply") {
        expectEqual(SocketLink.classify(data(#"{"id":"r1","type":"x"}"#)), .reply("r1"))
        expectEqual(SocketLink.classify(data(#"{"type":"app-changed","what":"home"}"#)), .changed("home"))
    },
    test("should treat any other message, or one that is not JSON, as other") {
        expectEqual(SocketLink.classify(data(#"{"type":"status"}"#)), .other)
        expectEqual(SocketLink.classify(data("nope")), .other)
    },
    test("should hand a reply no request waits for to the unclaimed handler") {
        MainActor.assumeIsolated {
            let link = unconnectedLink()
            var unclaimed: [Data] = []
            var other = 0
            link.onUnclaimed = { unclaimed.append($0) }
            link.onMessage = { _ in other += 1 }
            let push = data(#"{"id":"R-1","type":"reminder-due"}"#)
            link.handle(push)
            expectEqual(unclaimed, [push])
            expectEqual(other, 0)
        }
    },
    test("should drop a reply no request waits for when there is no unclaimed handler") {
        MainActor.assumeIsolated {
            let link = unconnectedLink()
            var other = 0
            link.onMessage = { _ in other += 1 }
            link.handle(data(#"{"id":"R-1","type":"reminder-due"}"#))
            expectEqual(other, 0)
        }
    },
    test("should still send a message without an id to onMessage when an unclaimed handler is set") {
        MainActor.assumeIsolated {
            let link = unconnectedLink()
            var unclaimed = 0
            var other = 0
            link.onUnclaimed = { _ in unclaimed += 1 }
            link.onMessage = { _ in other += 1 }
            link.handle(data(#"{"type":"status"}"#))
            expectEqual(unclaimed, 0)
            expectEqual(other, 1)
        }
    },
    test("should describe link errors in neutral words") {
        expectEqual("\(SocketLinkError.offline)", "offline")
        expectEqual("\(SocketLinkError.timeout)", "no answer in time")
        expectEqual("\(SocketLinkError.remote("bad"))", "bad")
    },
]
