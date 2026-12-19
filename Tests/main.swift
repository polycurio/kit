import Foundation

exit(runAll([("Core", coreTests), ("Update", updateTests), ("Window", windowTests), ("UI", uiTests), ("Markdown", markdownTests), ("SocketLink", socketLinkTests), ("Tasks", tasksTests + graphTests), ("Content", contentTests), ("Agora", agoraTests)]))
