import Foundation
import Testing
@testable import audioctrl

private func decode(_ json: String) throws -> LockConfig {
    try JSONDecoder().decode(LockConfig.self, from: Data(json.utf8))
}

// MARK: - Decoding

@Suite("LockConfig decoding") struct LockConfigDecodingTests {
    @Test func fullDocument() throws {
        let config = try decode("""
        {"version": 1, "devices": [
          {"uid": "AA:output", "name": "Headphones", "sampleRate": 44100}
        ]}
        """)
        #expect(config.devices == [.init(uid: "AA:output", name: "Headphones", sampleRate: 44100)])
    }

    @Test func unknownFieldsAreIgnored() throws {
        let config = try decode("""
        {"version": 1, "extra": 1, "devices": [
          {"uid": "A", "name": "N", "sampleRate": 44100, "enabled": true}
        ]}
        """)
        #expect(config.devices.map(\.uid) == ["A"])
    }

    @Test func aValidConfigHasNoProblem() {
        #expect(LockConfig(devices: [.init(uid: "A", name: "N", sampleRate: 44100)]).problem == nil)
        #expect(LockConfig().problem == nil)
    }

    @Test func aNewerVersionIsAProblem() {
        #expect(LockConfig(version: 2).problem != nil)
    }

    @Test(arguments: [("", 44100.0), ("A", 0.0), ("A", -44100.0), ("A", Double.nan)])
    func invalidEntriesAreAProblem(uid: String, rate: Double) {
        #expect(LockConfig(devices: [.init(uid: uid, name: "N", sampleRate: rate)]).problem != nil)
    }

    @Test func rejectsAMissingRate() {
        #expect(throws: DecodingError.self) {
            try decode(#"{"version": 1, "devices": [{"uid": "A", "name": "N"}]}"#)
        }
    }
}

// MARK: - Editing

@Suite("LockConfig editing") struct LockConfigEditingTests {
    @Test func setLockAddsADevice() {
        var config = LockConfig()
        config.setLock(uid: "A", name: "Headphones", sampleRate: 44100)
        #expect(config.devices == [.init(uid: "A", name: "Headphones", sampleRate: 44100)])
    }

    @Test func setLockUpdatesAnExistingDeviceInPlace() {
        var config = LockConfig(devices: [
            .init(uid: "A", name: "Headphones", sampleRate: 44100),
            .init(uid: "B", name: "Speakers", sampleRate: 48000),
        ])
        config.setLock(uid: "A", name: "Headphones", sampleRate: 48000)
        #expect(config.devices.map(\.uid) == ["A", "B"])
        #expect(config.devices[0].sampleRate == 48000)
    }

    @Test func setLockKeepsTheKnownNameWhenTheDeviceIsDisconnected() {
        var config = LockConfig(devices: [.init(uid: "A", name: "Headphones", sampleRate: 44100)])
        config.setLock(uid: "A", name: "", sampleRate: 48000)
        #expect(config.devices[0].name == "Headphones")
    }

    @Test func removeLock() {
        var config = LockConfig(devices: [.init(uid: "A", name: "Headphones", sampleRate: 44100)])
        #expect(config.removeLock(uid: "A")?.name == "Headphones")
        #expect(config.devices.isEmpty)
        #expect(config.removeLock(uid: "A") == nil)
    }

    @Test func matchingPrefersAnExactUIDOverNames() {
        let config = LockConfig(devices: [
            .init(uid: "AA:output", name: "Headset", sampleRate: 44100),
            .init(uid: "AA:input", name: "Headset", sampleRate: 16000),
            .init(uid: "Headset", name: "Odd one", sampleRate: 48000),
        ])
        #expect(config.locks(matching: "AA:output").map(\.uid) == ["AA:output"])
        #expect(config.locks(matching: "Headset").map(\.uid) == ["Headset"])
        #expect(config.locks(matching: "heads").map(\.uid) == ["AA:output", "AA:input"])
        #expect(config.locks(matching: "nothing").isEmpty)
    }
}

// MARK: - Store

@Suite("LockConfigStore") struct LockConfigStoreTests {
    private func scratchFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("audioctrl-tests-\(UUID().uuidString)")
            .appendingPathComponent("config.json")
    }

    @Test func missingFileIsAnEmptyConfig() throws {
        #expect(try LockConfigStore.load(from: scratchFile()) == LockConfig())
    }

    @Test func saveCreatesTheDirectoryAndRoundTrips() throws {
        let url = scratchFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let config = LockConfig(devices: [
            .init(uid: "AA:output", name: "Écouteurs 耳机", sampleRate: 44100),
            .init(uid: "BB", name: "", sampleRate: 96000),
        ])
        try LockConfigStore.save(config, to: url)
        #expect(try LockConfigStore.load(from: url) == config)
    }

    @Test func savedFileIsReadableJSONWithWholeNumberRates() throws {
        let url = scratchFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try LockConfigStore.save(LockConfig(devices: [.init(uid: "A", name: "N", sampleRate: 44100)]), to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains(#""sampleRate" : 44100"#))
        #expect(text.contains(#""version" : 1"#))
    }

    @Test func savingAnEmptyConfigLeavesNothingBehind() throws {
        let url = scratchFile()
        let directory = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }

        try LockConfigStore.save(LockConfig(devices: [.init(uid: "A", name: "N", sampleRate: 44100)]), to: url)
        #expect(FileManager.default.fileExists(atPath: url.path))

        try LockConfigStore.save(LockConfig(), to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func savingAnEmptyConfigKeepsADirectoryThatHoldsOtherFiles() throws {
        let url = scratchFile()
        let directory = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }

        try LockConfigStore.save(LockConfig(devices: [.init(uid: "A", name: "N", sampleRate: 44100)]), to: url)
        let other = directory.appendingPathComponent("someone-elses-file")
        try Data("keep".utf8).write(to: other)

        try LockConfigStore.save(LockConfig(), to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test(arguments: ["{ not json", #"{"version": 9, "devices": []}"#])
    func unusableFileIsReportedWithItsPath(contents: String) throws {
        let url = scratchFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)

        #expect {
            try LockConfigStore.load(from: url)
        } throws: { error in
            "\(error)".contains(url.path)
        }
    }
}

// MARK: - LaunchAgent

@Suite("LaunchAgent") struct LaunchAgentTests {
    private func agent(arguments: [String] = ["/opt/homebrew/bin/audioctrl", "agent"]) -> LaunchAgent {
        LaunchAgent(
            label: "local.audioctrl.test",
            plistURL: URL(fileURLWithPath: "/nonexistent/local.audioctrl.test.plist"),
            programArguments: arguments
        )
    }

    @Test func jobStartsAtLoginAndIsRestartedOnlyAfterACrash() {
        let plist = agent().plist
        #expect(plist["Label"] as? String == "local.audioctrl.test")
        #expect(plist["ProgramArguments"] as? [String] == ["/opt/homebrew/bin/audioctrl", "agent"])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["KeepAlive"] as? [String: Bool] == ["SuccessfulExit": false])
        #expect(plist["ProcessType"] as? String != "Background")
    }

    @Test func standardJobRunsTheHiddenAgentCommandOfThisExecutable() {
        let standard = LaunchAgent.standard
        #expect(standard.label == agentLabel)
        #expect(standard.plistURL.path.hasSuffix("/Library/LaunchAgents/\(agentLabel).plist"))
        #expect(standard.programArguments.count == 2)
        #expect(standard.programArguments[0].hasPrefix("/"))
        #expect(standard.programArguments[1] == "agent")
    }

    @Test func jobSerializesAsAPropertyList() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: agent().plist, format: .xml, options: 0)
        let back = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(back?["Label"] as? String == "local.audioctrl.test")
    }

    @Test func parsesThePIDOfARunningJob() {
        let output = """
        gui/501/local.audioctrl.agent = {
        \tactive count = 1
        \tpath = /Users/me/Library/LaunchAgents/local.audioctrl.agent.plist
        \tstate = running

        \tprogram = /opt/homebrew/bin/audioctrl
        \tpid = 4242
        \timmediate reason = speculative
        }
        """
        #expect(LaunchAgent.parsePID(fromPrintOutput: output) == 4242)
    }

    @Test func loadedButNotRunningJobHasNoPID() {
        let output = """
        gui/501/local.audioctrl.agent = {
        \tactive count = 0
        \tstate = not running
        \tlast exit code = 0
        }
        """
        #expect(LaunchAgent.parsePID(fromPrintOutput: output) == nil)
    }

    /// Talks to the real launchd, so it only runs when asked for:
    /// `AUDIOCTRL_TEST_LAUNCHD=1 swift test`. It registers a throwaway job
    /// that sleeps, under its own label and outside ~/Library, and removes it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AUDIOCTRL_TEST_LAUNCHD"] != nil))
    func installsReplacesAndRemovesARealJob() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("audioctrl-launchd-\(UUID().uuidString)")
        let label = "local.audioctrl.test-\(UUID().uuidString.prefix(8))"
        let job = LaunchAgent(
            label: label,
            plistURL: directory.appendingPathComponent("\(label).plist"),
            programArguments: ["/bin/sleep", "60"]
        )
        defer {
            try? job.uninstall()
            try? FileManager.default.removeItem(at: directory)
        }

        #expect(!job.isInstalled)
        #expect(!job.isLoaded)

        try job.install()
        #expect(job.isInstalled)
        let first = job.pid
        #expect(first != nil)

        // Installing again replaces the running job with a fresh one.
        try job.install()
        let second = job.pid
        #expect(second != nil)
        #expect(second != first)

        try job.uninstall()
        #expect(!job.isInstalled)
        #expect(!job.isLoaded)
    }
}
