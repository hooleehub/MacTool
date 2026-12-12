@testable import MacTool
import XCTest

final class CleanerEnvironmentTests: XCTestCase {
    func testParseBrewInfoJSONAndReverseDependencies() {
        let json = """
        {
          "formulae": [
            {
              "name": "aria2",
              "desc": "Download utility",
              "homepage": "https://aria2.github.io/",
              "outdated": false,
              "installed": [
                {
                  "version": "1.37.0",
                  "installed_on_request": true,
                  "runtime_dependencies": [
                    { "full_name": "openssl@3" }
                  ]
                }
              ]
            },
            {
              "name": "openssl@3",
              "desc": "Cryptography toolkit",
              "outdated": true,
              "installed": [
                { "version": "3.2.0", "installed_on_request": false, "runtime_dependencies": [] },
                { "version": "3.3.0", "installed_on_request": false, "runtime_dependencies": [] }
              ]
            }
          ],
          "casks": [
            {
              "token": "flutter",
              "name": ["Flutter SDK"],
              "desc": "UI toolkit",
              "homepage": "https://flutter.dev/",
              "version": "3.50.1",
              "installed": "3.50.1",
              "outdated": false
            }
          ]
        }
        """
        let (formulae, casks) = DevEnvParsers.parseBrewInfoJSON(Data(json.utf8))
        XCTAssertEqual(formulae.count, 2)
        XCTAssertEqual(casks.count, 1)

        let aria2 = formulae.first { $0.name == "aria2" }
        XCTAssertEqual(aria2?.installedOnRequest, true)
        XCTAssertEqual(aria2?.versions, ["1.37.0"])
        XCTAssertEqual(aria2?.usedBy, [])

        let openssl = formulae.first { $0.name == "openssl@3" }
        XCTAssertEqual(openssl?.installedOnRequest, false)
        XCTAssertEqual(openssl?.versions.count, 2)
        XCTAssertEqual(openssl?.outdated, true)
        XCTAssertEqual(openssl?.usedBy, ["aria2"])

        XCTAssertEqual(casks.first?.token, "flutter")
        XCTAssertEqual(casks.first?.displayName, "Flutter SDK")
    }

    func testParseBrewServices() {
        let output = """
        Name             Status  User  File
        colima           none
        ollama           started demo ~/Library/LaunchAgents/sh.brew.ollama.plist
        postgresql@16    started demo ~/Library/LaunchAgents/sh.brew.postgresql@16.plist
        """
        let services = DevEnvParsers.parseBrewServices(output)
        XCTAssertEqual(services.count, 3)
        XCTAssertFalse(services[0].isRunning)
        XCTAssertTrue(services[1].isRunning)
        XCTAssertEqual(services[1].name, "ollama")
        XCTAssertEqual(services[2].plistPath, "~/Library/LaunchAgents/sh.brew.postgresql@16.plist")
    }

    func testParseNpmAndPnpmGlobalJSON() {
        let npmJSON = """
        {
          "dependencies": {
            "@openai/codex": { "version": "0.167.0" },
            "npm": { "version": "11.19.0" }
          }
        }
        """
        let npmPkgs = DevEnvParsers.parseNpmGlobalJSON(Data(npmJSON.utf8))
        XCTAssertEqual(npmPkgs.map(\.name), ["@openai/codex", "npm"])
        XCTAssertEqual(npmPkgs.first?.version, "0.167.0")

        let pnpmJSON = """
        [
          {
            "path": "/Users/test/Library/pnpm/global/v11",
            "dependencies": {
              "typescript": { "version": "5.8.0" }
            }
          }
        ]
        """
        let pnpmPkgs = DevEnvParsers.parsePnpmGlobalJSON(Data(pnpmJSON.utf8))
        XCTAssertEqual(pnpmPkgs.count, 1)
        XCTAssertEqual(pnpmPkgs.first?.name, "typescript")
    }

    func testParseOllamaUvColimaDockerAndHumanSize() {
        XCTAssertEqual(DevEnvParsers.parseHumanSize("6.0 GB"), 6_000_000_000)
        XCTAssertEqual(DevEnvParsers.parseHumanSize("450MB"), 450_000_000)
        XCTAssertEqual(DevEnvParsers.parseHumanSize("1 GiB"), 1_073_741_824)

        let ollama = DevEnvParsers.parseOllamaList("""
        NAME                 ID              SIZE      MODIFIED
        qwen3.5-9b:latest    b01605bd0b85    6.0 GB    6 days ago
        """)
        XCTAssertEqual(ollama.count, 1)
        XCTAssertEqual(ollama[0].name, "qwen3.5-9b:latest")
        XCTAssertEqual(ollama[0].sizeBytes, 6_000_000_000)
        XCTAssertEqual(ollama[0].modified, "6 days ago")

        let uvPy = DevEnvParsers.parseUvPythonList("""
        cpython-3.15.2-macos-aarch64-none    /opt/homebrew/bin/python3.15 -> ../Cellar/python@3.15/3.15.2/bin/python3.15
        cpython-3.15.2-macos-aarch64-none    /opt/homebrew/bin/python3 -> ../Cellar/python@3.15/3.15.2/bin/python3
        cpython-3.14.7-macos-aarch64-none    /opt/homebrew/bin/python3.14
        """)
        XCTAssertEqual(uvPy.count, 2)
        XCTAssertEqual(uvPy[0].path, "/opt/homebrew/bin/python3.15")

        let uvTools = DevEnvParsers.parseUvToolList("""
        ruff v0.8.4
        - ruff
        httpie v3.2.4
        - http
        """)
        XCTAssertEqual(uvTools.map(\.name), ["ruff", "httpie"])

        let colima = DevEnvParsers.parseColimaList("""
        PROFILE    STATUS     ARCH       CPUS    MEMORY    DISK     RUNTIME    ADDRESS
        default    Stopped    aarch64    4       4GiB      40GiB    docker
        """)
        XCTAssertEqual(colima.count, 1)
        XCTAssertEqual(colima[0].name, "default")
        XCTAssertFalse(colima[0].isRunning)

        let imgs = DevEnvParsers.parseDockerImages("postgres\t16\tabc123\t412MB\n")
        XCTAssertEqual(imgs.count, 1)
        XCTAssertEqual(imgs[0].repo, "postgres")
        XCTAssertEqual(imgs[0].sizeBytes, 412_000_000)
    }

    func testParseLaunchAgentPlistDetectsOrphan() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("test-agent-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let dict: [String: Any] = [
            "Label": "com.example.missing",
            "ProgramArguments": ["/nonexistent/path/to/binary"],
            "RunAtLoad": true,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: tmp)

        let info = DevEnvParsers.parseLaunchAgentPlist(at: tmp, loadedLabels: [], isUserLevel: true)
        XCTAssertEqual(info?.label, "com.example.missing")
        XCTAssertEqual(info?.runAtLoad, true)
        XCTAssertEqual(info?.isOrphan, true)
        XCTAssertEqual(info?.isLoaded, false)
    }

    func testOrphanLeftoverDetectionAndCacheClassifier() throws {
        let tmpLib = FileManager.default.temporaryDirectory.appendingPathComponent("fake-lib-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpLib) }
        let fm = FileManager.default
        try fm.createDirectory(at: tmpLib.appendingPathComponent("Caches/com.apple.Safari"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmpLib.appendingPathComponent("Caches/com.installed.App"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmpLib.appendingPathComponent("Caches/com.removed.OldApp"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmpLib.appendingPathComponent("Application Support/com.removed.OldApp"), withIntermediateDirectories: true)

        let orphans = LeftoverMatcher.findOrphanLeftovers(
            installedBundleIDs: ["com.installed.App"],
            installedAppNames: ["App"],
            library: tmpLib
        )
        XCTAssertEqual(orphans.count, 2)
        XCTAssertTrue(orphans.allSatisfy { $0.identifier == "com.removed.OldApp" })

        XCTAssertTrue(LeftoverMatcher.isCacheOrLogPath(tmpLib.appendingPathComponent("Caches/com.removed.OldApp").path, libraryPath: tmpLib.path))
        XCTAssertFalse(LeftoverMatcher.isCacheOrLogPath(tmpLib.appendingPathComponent("Application Support/com.removed.OldApp").path, libraryPath: tmpLib.path))
    }

    func testCleanCategoryPartialSelectionCalculation() {
        var cat = CleanCategory(id: UUID(), group: .system, name: "用户缓存", path: "/tmp/caches", sizeBytes: 1000)
        cat.childrenLoaded = true
        cat.children = [
            CleanChildItem(name: "A", path: "/tmp/caches/A", sizeBytes: 300, selected: true),
            CleanChildItem(name: "B", path: "/tmp/caches/B", sizeBytes: 700, selected: false),
        ]
        XCTAssertEqual(cat.effectiveSelectedBytes, 300)
        XCTAssertTrue(cat.hasAnySelection)

        cat.children[0].selected = false
        cat.selected = true
        XCTAssertEqual(cat.effectiveSelectedBytes, 1000)
    }
}
