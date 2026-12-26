import Foundation

/// Finds how a project checks itself and gives a clean copy the tools and dependencies it needs.
/// Nothing is installed and no project file runs while detecting.
public enum TaskTests {
    /// SwiftPM's own sandbox cannot nest inside ours, and its native builder works under the outer policy.
    public static let swift = "swift test -j 2 --disable-automatic-resolution --build-system native --disable-sandbox"

    static let markers = ["package.json", "Package.swift", "scripts/test.sh", "test.sh", "gradlew",
                          "pom.xml", "pytest.ini", "pyproject.toml", "Cargo.toml", "go.mod", "Makefile"]

    /// Only paths and contents from the same commit, never a mixture with the working directory.
    static func commands(names: Set<String>, package: String?, makefile: String?) -> [String] {
        var commands: [String] = []
        if let package { commands += packageScripts(package) }
        if names.contains("Package.swift") { commands.append(swift) }
        if names.contains("scripts/test.sh") { commands.append("sh scripts/test.sh") }
        if names.contains("test.sh") { commands.append("sh test.sh") }
        if names.contains("gradlew") { commands.append("sh gradlew test --offline --max-workers=2") }
        if names.contains("pom.xml") { commands.append("mvn -o test") }
        if names.contains("pytest.ini") || names.contains("pyproject.toml") { commands.append("python3 -m pytest") }
        if names.contains("Cargo.toml") { commands.append("cargo test --offline -j 2") }
        if names.contains("go.mod") { commands.append("go test -p 2 ./...") }
        if let makefile,
           makefile.split(separator: "\n").contains(where: { $0.hasPrefix("test:") }) { commands.append("make -j 2 test") }
        return commands
    }

    /// `npm run` also works for pnpm and yarn projects: it only starts a script with the local binaries on PATH.
    private static func packageScripts(_ contents: String) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(contents.utf8)) as? [String: Any],
              let scripts = object["scripts"] as? [String: String] else { return [] }
        let real = scripts.filter { !$0.value.contains("no test specified") }
        return ["test", "test:unit", "typecheck", "type-check", "tsc", "lint", "build"].filter { real[$0] != nil }
            .map { $0 == "test" ? "npm test" : "npm run " + $0 }
    }

    // MARK: - Tools

    /// Apps do not get the shell's PATH, and many Macs have Node only inside nvm.
    static func searchPath(for source: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let fm = FileManager.default
        var folders: [String] = []
        for name in [".venv", "venv"] where fm.isExecutableFile(atPath: "\(source)/\(name)/bin/python3") { folders.append("\(source)/\(name)/bin") }
        if let node = nodeFolder(for: source, home: home) { folders.append(node) }
        folders += ["\(home.path)/.local/bin", "\(home.path)/.bun/bin", "\(home.path)/.cargo/bin",
                    "/opt/homebrew/bin", "/usr/local/bin", "/usr/local/go/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return folders.joined(separator: ":")
    }

    /// The version in .nvmrc, then nvm's default, then the newest one installed.
    static func nodeFolder(for source: String, home: URL) -> String? {
        let root = home.path + "/.nvm/versions/node"
        let fm = FileManager.default
        let versions = ((try? fm.contentsOfDirectory(atPath: root)) ?? [])
            .filter { LocalTools.nodeVersion($0) != nil && fm.isExecutableFile(atPath: "\(root)/\($0)/bin/node") }
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
        for file in [source + "/.nvmrc", source + "/.node-version", home.path + "/.nvm/alias/default"] {
            guard let data = LocalTools.read(file, limit: 128),
                  let wanted = LocalTools.nodeVersion(String(decoding: data, as: UTF8.self)) else { continue }
            if let match = versions.first(where: { $0 == "v" + wanted || $0.hasPrefix("v" + wanted + ".") }) { return "\(root)/\(match)/bin" }
        }
        return versions.first.map { "\(root)/\($0)/bin" }
    }

    // MARK: - Dependencies

    /// Links the project's installed packages into a clean copy. The sandbox keeps the originals read-only, and caches
    /// that tools put beside packages land in the copy. Packages of the same workspace point at the copy's own code.
    static func linkDependencies(from source: String, to copy: URL, files: [String]) {
        let fm = FileManager.default
        let folders = Set(files.filter { $0 == "package.json" || $0.hasSuffix("/package.json") }.map { ($0 as NSString).deletingLastPathComponent })
        for folder in folders.sorted().prefix(200) {
            let original = [source, folder].filter { !$0.isEmpty }.joined(separator: "/") + "/node_modules"
            let target = copy.appendingPathComponent(folder).appendingPathComponent("node_modules")
            guard fm.fileExists(atPath: original), !fm.fileExists(atPath: target.path) else { continue }
            link(original, target, source: source, copy: copy, scoped: false)
        }
    }

    private static let caches: Set<String> = [".cache", ".vite", ".vite-temp", ".vitest", ".tmp"]

    private static func link(_ original: String, _ target: URL, source: String, copy: URL, scoped: Bool) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: original),
              (try? fm.createDirectory(at: target, withIntermediateDirectories: true)) != nil else { return }
        let base = URL(fileURLWithPath: source).resolvingSymlinksInPath().path + "/"
        for name in items where scoped || !caches.contains(name) {
            let path = original + "/" + name, destination = target.appendingPathComponent(name)
            if !scoped, name.hasPrefix("@") { link(path, destination, source: source, copy: copy, scoped: true); continue }
            var real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if real.hasPrefix(base), !real.contains("/node_modules/") {
                let own = copy.appendingPathComponent(String(real.dropFirst(base.count))).path
                if fm.fileExists(atPath: own) { real = own }
            }
            try? fm.createSymbolicLink(atPath: destination.path, withDestinationPath: real)
        }
    }
}
