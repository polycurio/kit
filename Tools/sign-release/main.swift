import Foundation

// sign-release <zip> <version> <build> <download url> <minimum macOS> [notes file]
// Reads the release key (base64 raw Ed25519) from POLYCURIO_UPDATE_KEY and prints update.json. Refuses a key whose
// public half is not the polycurio release key built into every app, since the apps would refuse its updates.
let a = CommandLine.arguments
func fail(_ s: String, _ code: Int32) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(code) }
guard a.count >= 6, let build = Int(a[3]), let url = URL(string: a[4]) else {
    fail("usage: sign-release <zip> <version> <build> <url> <minimum macOS> [notes file]", 2)
}
guard let key = ProcessInfo.processInfo.environment["POLYCURIO_UPDATE_KEY"], !key.isEmpty else {
    fail("POLYCURIO_UPDATE_KEY is not set", 2)
}
do {
    let zip = try Data(contentsOf: URL(fileURLWithPath: a[1]))
    let notes = a.count > 6 ? (try String(contentsOfFile: a[6], encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines) : ""
    let m = try signedManifest(zip: zip, version: a[2], build: build, url: url, notes: notes, minimumSystem: a[5], privateKey: key)
    if let p = verifyUpdate(zip, manifest: m) { fail("the key does not match the built-in release key (\(p))", 1) }
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    FileHandle.standardOutput.write(try e.encode(m) + Data("\n".utf8))
} catch {
    fail("sign-release: \(error)", 1)
}
