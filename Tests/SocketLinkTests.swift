import Foundation

private func data(_ s: String) -> Data { Data(s.utf8) }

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
    test("should describe link errors in neutral words") {
        expectEqual("\(SocketLinkError.offline)", "offline")
        expectEqual("\(SocketLinkError.timeout)", "no answer in time")
        expectEqual("\(SocketLinkError.remote("bad"))", "bad")
    },
]
