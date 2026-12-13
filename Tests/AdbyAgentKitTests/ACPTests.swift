import XCTest
@testable import AdbyAgentKit

final class ACPTests: XCTestCase {
    // MARK: - Wire

    func testNDJSONFraming() throws {
        let value = JSONValue.object(["jsonrpc": .string("2.0"), "method": .string("initialize")])
        let data = try NDJSON.encode(value)
        XCTAssertEqual(data.last, 0x0A)
        let line = String(decoding: data.dropLast(), as: UTF8.self)
        XCTAssertEqual(try NDJSON.decode(line), value)
        XCTAssertNil(try NDJSON.decode("   "))
        XCTAssertThrowsError(try NDJSON.decode("{not json"))
    }

    func testEnvelopeClassification() {
        let request = JSONValue.object([
            "jsonrpc": .string("2.0"),
            "id": .number(7),
            "method": .string("initialize"),
            "params": .object([:])
        ])
        guard case .request(let id, let method, _)? = ACPIncomingMessage.parse(request) else {
            return XCTFail("expected request")
        }
        XCTAssertEqual(id, .number(7))
        XCTAssertEqual(method, "initialize")

        let stringIDRequest = JSONValue.object([
            "jsonrpc": .string("2.0"),
            "id": .string("agent-1"),
            "method": .string("fs/write_text_file"),
            "params": .object([:])
        ])
        guard case .request(let stringID, _, _)? = ACPIncomingMessage.parse(stringIDRequest) else {
            return XCTFail("expected string-id request")
        }
        XCTAssertEqual(stringID, .string("agent-1"))

        let response = JSONValue.object(["jsonrpc": .string("2.0"), "id": .number(1), "result": .object([:])])
        guard case .response(let responseID, _)? = ACPIncomingMessage.parse(response) else {
            return XCTFail("expected response")
        }
        XCTAssertEqual(responseID, .number(1))

        let error = JSONValue.object([
            "jsonrpc": .string("2.0"),
            "id": .number(2),
            "error": .object(["code": .number(-32601), "message": .string("Method not found")])
        ])
        guard case .error(_, let rpcError)? = ACPIncomingMessage.parse(error) else {
            return XCTFail("expected error")
        }
        XCTAssertEqual(rpcError.code, -32601)

        let notification = JSONValue.object([
            "jsonrpc": .string("2.0"),
            "method": .string("session/update"),
            "params": .object([:])
        ])
        guard case .notification(let notificationMethod, _)? = ACPIncomingMessage.parse(notification) else {
            return XCTFail("expected notification")
        }
        XCTAssertEqual(notificationMethod, "session/update")
    }

    func testInitializeDecodesCapturedHandshake() throws {
        let result = try initializePayload.decode(ACPInitializeResult.self)
        XCTAssertEqual(result.protocolVersion, 1)
        XCTAssertTrue(result.agentCapabilities.supportsLoadSession)
        XCTAssertEqual(result.agentCapabilities.mcpCapabilities?.http, true)
        XCTAssertEqual(result.agentCapabilities.mcpCapabilities?.sse, true)
        XCTAssertEqual(result.agentCapabilities.promptCapabilities?.image, true)
        XCTAssertEqual(result.agentCapabilities.promptCapabilities?.embeddedContext, true)
        XCTAssertTrue(result.agentCapabilities.sessionCapabilities?.supportsFork ?? false)
        XCTAssertTrue(result.agentCapabilities.sessionCapabilities?.supportsList ?? false)
        XCTAssertTrue(result.agentCapabilities.sessionCapabilities?.supportsResume ?? false)
        XCTAssertEqual(result.authMethods?.first?.id, "example-agent-login")
        XCTAssertEqual(result.authMethods?.first?.terminalAuth?.command, "example-agent")
        XCTAssertEqual(result.authMethods?.first?.terminalAuth?.args, ["auth", "login"])
        XCTAssertEqual(result.agentInfo?.name, "ExampleAgent")
    }

    // MARK: - Session updates

    func testSessionUpdateDecodesUserChunkPlanCommandsAndCost() {
        func update(_ body: [String: JSONValue]) -> ACPSessionUpdate {
            ACPSessionUpdate(params: .object([
                "sessionId": .string("ses_1"),
                "update": .object(body)
            ]))!
        }

        let user = update([
            "sessionUpdate": .string("user_message_chunk"),
            "content": .object(["type": .string("text"), "text": .string("hello")])
        ])
        XCTAssertEqual(user.kind, "user_message_chunk")
        XCTAssertEqual(user.messageText, "hello")

        let plan = update([
            "sessionUpdate": .string("plan"),
            "entries": .array([
                .object(["content": .string("Build"), "priority": .string("high"),
                         "status": .string("in_progress")]),
                .object(["content": .string("Test"), "status": .string("completed")])
            ])
        ])
        XCTAssertEqual(plan.planEntries.map(\.content), ["Build", "Test"])
        XCTAssertEqual(plan.planEntries.first?.priority, "high")
        XCTAssertEqual(plan.planEntries.last?.status, "completed")

        let commands = update([
            "sessionUpdate": .string("available_commands_update"),
            "availableCommands": .array([
                .object(["name": .string("compact"), "description": .string("compact the session")]),
                .object(["name": .string("review")])
            ])
        ])
        XCTAssertEqual(commands.availableCommands.map(\.name), ["compact", "review"])

        let usage = update([
            "sessionUpdate": .string("usage_update"),
            "used": .number(1200),
            "size": .number(200_000),
            "cost": .object(["amount": .number(0.42), "currency": .string("USD")])
        ])
        XCTAssertEqual(usage.usage?.used, 1200)
        XCTAssertEqual(usage.usage?.costAmount, 0.42)
        XCTAssertEqual(usage.usage?.costCurrency, "USD")
    }

    func testToolCallUpdateDecodesDiffAndLocations() throws {
        let call = try XCTUnwrap(ACPToolCall(json: .object([
            "toolCallId": .string("call_1"),
            "title": .string("bash"),
            "kind": .string("execute"),
            "status": .string("completed"),
            "rawInput": .object(["command": .string("swift build")]),
            "locations": .array([
                .object(["path": .string("/tmp/project/A.swift"), "line": .number(12)])
            ]),
            "content": .array([
                .object(["type": .string("content"),
                         "content": .object(["type": .string("text"), "text": .string("ok")])]),
                .object(["type": .string("diff"),
                         "path": .string("/tmp/project/A.swift"),
                         "oldText": .string("let a = 1"),
                         "newText": .string("let a = 2")])
            ])
        ])))
        XCTAssertEqual(call.command, "swift build")
        XCTAssertEqual(call.locations.first?.line, 12)
        XCTAssertEqual(call.content.count, 2)
        XCTAssertEqual(call.content.first?.text, "ok")
        XCTAssertEqual(call.content.last?.kind, .diff)
        XCTAssertTrue(call.isFinished)
    }

    func testWorkspaceFileReaderAppliesWindowsAndRejectsEscape() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-acp-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("A.swift")
        try Data("one\ntwo\nthree\nfour".utf8).write(to: file)

        let reader = ACPWorkspaceFileReader(root: root)
        let window = try reader.read(ACPReadFileRequest(json: .object([
            "sessionId": .string("ses_1"),
            "path": .string(file.path),
            "line": .number(2),
            "limit": .number(2)
        ])))
        XCTAssertEqual(window.content, "two\nthree")

        XCTAssertThrowsError(try reader.read(ACPReadFileRequest(json: .object([
            "sessionId": .string("ses_1"),
            "path": .string("/etc/hosts")
        ]))))
    }

    func testLoadAndForkParseSessionWithoutRequiringIdInResponse() async throws {
        let transport = ScriptedTransport { message in
            guard let object = message.objectValue,
                  let id = object["id"],
                  let method = object["method"]?.stringValue else { return [] }
            switch method {
            case "initialize":
                return [makeResponse(id: id, result: initializePayload)]
            case "session/load":
                return [makeResponse(id: id, result: .object(["configOptions": .array([])]))]
            case "session/fork":
                return [makeResponse(id: id, result: .object(["sessionId": .string("ses_fork")]))]
            default:
                return [makeResponse(id: id, result: .object([:]))]
            }
        }
        let client = ACPAgentClient(transport: transport)
        _ = try await client.start()
        let cwd = URL(fileURLWithPath: "/tmp/project")

        let loaded = try await client.loadSession(sessionId: "ses_old", cwd: cwd)
        XCTAssertEqual(loaded.sessionId, "ses_old")

        let forked = try await client.forkSession(sessionId: "ses_old", cwd: cwd)
        XCTAssertEqual(forked.sessionId, "ses_fork")

        await client.close()
    }

    // MARK: - Client

    func testStartAndNewSessionEncodeMCPPassthrough() async throws {
        let transport = ScriptedTransport(responder: echoResponder)
        let client = ACPAgentClient(transport: transport)

        let initialized = try await client.start()
        XCTAssertEqual(initialized.protocolVersion, 1)
        XCTAssertTrue(initialized.agentCapabilities.supportsLoadSession)

        let cwd = URL(fileURLWithPath: "/tmp/adby-project")
        let session = try await client.newSession(cwd: cwd, mcpServers: [
            .stdio(name: "android", command: "adby-mcp", args: ["--stdio"], env: ["ADB_SERIAL": "emulator-5554"]),
            .http(name: "remote", url: "http://127.0.0.1:8080/mcp", headers: ["Authorization": "Bearer t"])
        ])
        XCTAssertEqual(session.sessionId, "ses_1")

        let initializeRequest = try XCTUnwrap(transport.sent.first { $0["method"]?.stringValue == "initialize" })
        let capabilities = try XCTUnwrap(initializeRequest["params"]?["clientCapabilities"])
        XCTAssertEqual(capabilities["fs"]?["writeTextFile"]?.boolValue, true)
        XCTAssertEqual(capabilities["fs"]?["readTextFile"]?.boolValue, true)
        XCTAssertEqual(capabilities["_meta"]?["terminal-auth"]?.boolValue, true)

        let newSession = try XCTUnwrap(transport.sent.first { $0["method"]?.stringValue == "session/new" })
        XCTAssertEqual(newSession["params"]?["cwd"]?.stringValue, cwd.path)
        let servers = try XCTUnwrap(newSession["params"]?["mcpServers"]?.arrayValue)
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers[0]["name"]?.stringValue, "android")
        XCTAssertEqual(servers[0]["command"]?.stringValue, "adby-mcp")
        XCTAssertEqual(servers[0]["env"]?.arrayValue?.first?["name"]?.stringValue, "ADB_SERIAL")
        XCTAssertNil(servers[0]["type"])
        XCTAssertEqual(servers[1]["type"]?.stringValue, "http")
        XCTAssertEqual(servers[1]["url"]?.stringValue, "http://127.0.0.1:8080/mcp")

        await client.close()
    }

    func testBurstIsLosslessBeforeConsumerStarts() async throws {
        let transport = ScriptedTransport(responder: echoResponder)
        let client = ACPAgentClient(transport: transport)
        _ = try await client.start()
        for i in 0..<1500 {
            transport.emit(.object([
                "jsonrpc": .string("2.0"), "method": .string("session/update"),
                "params": .object(["sessionId": .string("ses_1"), "update": .object([
                    "sessionUpdate": .string("agent_message_chunk"),
                    "content": .object(["type": .string("text"), "text": .string(String(i))])
                ])])
            ]))
        }
        _ = try await client.prompt(sessionId: "ses_1", blocks: [.text("finish")])
        await client.close()
        var received = [String]()
        for await update in client.events { if let text = update.messageText { received.append(text) } }
        XCTAssertEqual(received.count, 1500)
        XCTAssertTrue(received == (0..<1500).map(String.init))
    }

    func testRequestCancellationReleasesCaller() async throws {
        let transport = ScriptedTransport { _ in [] }
        let peer = ACPConnection(transport: transport, endpoint: ACPHostRouter())
        await peer.start()
        let task = Task { try await peer.request("session/list") }
        while transport.sent.isEmpty { await Task.yield() }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("unexpected reply")
        } catch is CancellationError { }
        await peer.close()
    }

    func testPromptAndSessionUpdateForwarding() async throws {
        let transport = ScriptedTransport(responder: echoResponder)
        let client = ACPAgentClient(transport: transport)
        _ = try await client.start()

        var iterator = client.events.makeAsyncIterator()
        transport.emit(.object([
            "jsonrpc": .string("2.0"),
            "method": .string("session/update"),
            "params": .object([
                "sessionId": .string("ses_1"),
                "update": .object([
                    "sessionUpdate": .string("agent_message_chunk"),
                    "content": .object(["type": .string("text"), "text": .string("Installing…")])
                ])
            ])
        ]))
        let next = await iterator.next()
        let update = try XCTUnwrap(next)
        XCTAssertEqual(update.sessionId, "ses_1")
        XCTAssertEqual(update.kind, "agent_message_chunk")
        XCTAssertEqual(update.messageText, "Installing…")

        let result = try await client.prompt(sessionId: "ses_1", blocks: [.text("Build & install"), .image(data: "AAA", mimeType: "image/png")])
        XCTAssertEqual(result.stopReason, "end_turn")
        let promptRequest = try XCTUnwrap(transport.sent.last { $0["method"]?.stringValue == "session/prompt" })
        XCTAssertEqual(promptRequest["params"]?["prompt"]?.arrayValue?.count, 2)
        XCTAssertEqual(promptRequest["params"]?["prompt"]?.arrayValue?.first?["type"]?.stringValue, "text")

        try await client.cancel(sessionId: "ses_1")
        XCTAssertNotNil(transport.sent.last { $0["method"]?.stringValue == "session/cancel" })

        await client.close()
    }

    func testPermissionDefaultsToRejection() async throws {
        let router = ACPHostRouter()
        let decision = try await router.handleRequest(method: "session/request_permission", params: permissionParams)
        XCTAssertEqual(decision["outcome"]?["outcome"]?.stringValue, "selected")
        XCTAssertEqual(decision["outcome"]?["optionId"]?.stringValue, "never")

        let allow = ACPHostRouter { request in
            guard let option = request.option(kind: ACPPermissionOption.allowOnce) else { return .cancelled }
            return .selected(option.optionId)
        }
        let allowed = try await allow.handleRequest(method: "session/request_permission", params: permissionParams)
        XCTAssertEqual(allowed["outcome"]?["optionId"]?.stringValue, "once")
    }

    func testWorkspaceFileWriterConfinesWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-acp-\(UUID().uuidString)")
        let module = root.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = module.appendingPathComponent("Main.kt")
        let router = ACPHostRouter(fileWriteHandler: { try ACPWorkspaceFileWriter(root: root).write($0) })
        _ = try await router.handleRequest(method: "fs/write_text_file", params: .object([
            "sessionId": .string("ses_1"),
            "path": .string(target.path),
            "content": .string("fun main() {}\n")
        ]))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "fun main() {}\n")

        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("adby-outside-\(UUID().uuidString).kt")
        do {
            _ = try await router.handleRequest(method: "fs/write_text_file", params: .object([
                "sessionId": .string("ses_1"),
                "path": .string(outside.path),
                "content": .string("nope")
            ]))
            XCTFail("write outside the workspace must fail")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        }
    }

    func testUnknownHostMethodReturnsMethodNotFound() async {
        let router = ACPHostRouter()
        do {
            _ = try await router.handleRequest(method: "terminal/create", params: .object([:]))
            XCTFail("expected method-not-found")
        } catch let error as ACPRPCError {
            XCTAssertEqual(error.code, -32601)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testRegistryCandidatesPreferProjectFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-registry-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let project = root.appendingPathComponent("project")
        let studioConfig = home.appendingPathComponent(".android/studio/agent/acp.json")
        let projectConfig = project.appendingPathComponent(".adby/acp.json")
        try FileManager.default.createDirectory(at: studioConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data(#"{"agent_servers":{"Studio":{"command":"/bin/echo","args":["acp"]}}}"#.utf8).write(to: studioConfig)
        try Data(#"{"agent_servers":{"ProjectAgent":{"command":"/bin/echo","args":["acp"]}}}"#.utf8).write(to: projectConfig)

        let candidates = ACPAgentRegistry.candidates(
            home: home.path, projectPath: project.path, environment: [:]
        )
        XCTAssertEqual(candidates.first?.path, projectConfig.path)

        let found = try XCTUnwrap(ACPAgentRegistry.discover(
            home: home.path, projectPath: project.path, environment: [:]
        ))
        XCTAssertEqual(found.url.path, projectConfig.path)
        XCTAssertEqual(found.registry.launchable.first?.name, "ProjectAgent")
    }

    // MARK: - Session configuration

    func testSessionConfigOptionsParseSelectAndGroups() throws {
        let options = ACPSessionConfigOption.parse(configOptionsPayload)
        XCTAssertEqual(options.count, 2)
        XCTAssertEqual(options[0].id, "model")
        XCTAssertEqual(options[0].category, "model")
        XCTAssertEqual(options[0].currentValue, "openai/gpt")
        XCTAssertEqual(options[0].choices.count, 2)
        XCTAssertEqual(options[0].choices[0].name, "OpenAI/GPT")
        XCTAssertEqual(options[1].id, "mode")
        XCTAssertEqual(options[1].currentValue, "build")
        XCTAssertEqual(options[1].choices.last?.value, "plan")
        XCTAssertEqual(options[1].choices.last?.description, "read only")

        let grouped: JSONValue = .array([
            .object([
                "id": .string("thought_level"),
                "name": .string("Thought Level"),
                "options": .array([
                    .object([
                        "group": .string("levels"),
                        "name": .string("Levels"),
                        "options": .array([
                            .object(["value": .string("low"), "name": .string("Low")]),
                            .object(["value": .string("high"), "name": .string("High")])
                        ])
                    ])
                ])
            ])
        ])
        let nested = ACPSessionConfigOption.parse(grouped)
        XCTAssertEqual(nested.first?.choices.map(\.value), ["low", "high"])
    }

    func testSetConfigOptionSendsSessionRequestAndRefreshes() async throws {
        let transport = ScriptedTransport(responder: echoResponder)
        let client = ACPAgentClient(transport: transport)
        _ = try await client.start()

        let options = try await client.setConfigOption(
            sessionId: "ses_1", configId: "mode", value: "plan"
        )
        XCTAssertEqual(options.count, 2)
        XCTAssertEqual(options[1].id, "mode")
        XCTAssertEqual(options[1].currentValue, "build")

        let request = try XCTUnwrap(transport.sent.last { $0["method"]?.stringValue == "session/set_config_option" })
        XCTAssertEqual(request["params"]?["sessionId"]?.stringValue, "ses_1")
        XCTAssertEqual(request["params"]?["configId"]?.stringValue, "mode")
        XCTAssertEqual(request["params"]?["value"]?.stringValue, "plan")

        await client.close()
    }

    // MARK: - Agent registry

    func testAgentRegistryParsesAndroidStudioConfig() throws {
        let registry = ACPAgentRegistry(json: .object([
            "agent_servers": .object([
                "ExampleAgent": .object([
                    "command": .string("/opt/example-agent/bin/agent"),
                    "args": .array([.string("acp")]),
                    "env": .object(["EXAMPLE_AGENT_ENV_KEY": .string("token")])
                ]),
                "android-studio-agent-v2": .object(["version": .string("2.0.0")])
            ])
        ]))
        XCTAssertEqual(registry.agents.count, 2)

        let example = try XCTUnwrap(registry.agents.first { $0.name == "ExampleAgent" })
        XCTAssertTrue(example.isLaunchable)
        XCTAssertEqual(example.command, "/opt/example-agent/bin/agent")
        XCTAssertEqual(example.args, ["acp"])
        XCTAssertEqual(example.env["EXAMPLE_AGENT_ENV_KEY"], "token")

        let managed = try XCTUnwrap(registry.agents.first { $0.name == "android-studio-agent-v2" })
        XCTAssertFalse(managed.isLaunchable)
        XCTAssertEqual(managed.version, "2.0.0")
        XCTAssertEqual(registry.launchable.map(\.name), ["ExampleAgent"])
    }

    func testAgentRegistryLoadsFromDiskAndDiscoversHomePath() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("adby-home-\(UUID().uuidString)")
        let config = home.appendingPathComponent(".android/studio/agent/acp.json")
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let body = """
        {
            "agent_servers": {
                "ExampleAgent": { "command": "/bin/echo", "args": ["acp"] },
                "other": { "version": "1.0" }
            }
        }
        """
        try Data(body.utf8).write(to: config)

        XCTAssertEqual(ACPAgentRegistry.defaultURL(home: home.path).path, config.path)
        let registry = try ACPAgentRegistry.load(from: config)
        XCTAssertEqual(registry.agents.count, 2)

        let found = try XCTUnwrap(ACPAgentRegistry.discover(home: home.path, environment: [:]))
        XCTAssertEqual(found.url.path, config.path)
        XCTAssertEqual(found.registry.launchable.first?.name, "ExampleAgent")

        try Data("{\"agent_servers\":{}}".utf8).write(to: config)
        XCTAssertThrowsError(try ACPAgentRegistry.load(from: config))
    }

    func testExplicitConfigEnvironmentOverridesDiscoveryOrder() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-acp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("custom-acp.json")
        let body = """
        {
            "agent_servers": {
                "FirstAgent": { "command": "/bin/echo", "args": ["acp"] },
                "SecondAgent": { "command": "/bin/echo", "args": ["acp"] }
            }
        }
        """
        try Data(body.utf8).write(to: config)

        let found = try XCTUnwrap(ACPAgentRegistry.discover(
            home: directory.path,
            environment: ["ADBY_ACP_CONFIG": config.path]
        ))
        XCTAssertEqual(found.url.path, config.path)
        XCTAssertEqual(found.registry.launchable.map(\.name), ["FirstAgent", "SecondAgent"])
    }

    func testSessionFallsBackToStandardModelAndModeFields() throws {
        let info = try ACPSessionInfo(json: .object([
            "sessionId": .string("ses_1"),
            "models": .object([
                "currentModelId": .string("prov/gpt"),
                "availableModels": .array([
                    .object(["modelId": .string("prov/gpt"), "name": .string("Prov/GPT")]),
                    .object(["modelId": .string("prov/gpt-high"), "name": .string("Prov/GPT (high)")])
                ])
            ]),
            "modes": .object([
                "currentModeId": .string("build"),
                "availableModes": .array([
                    .object(["id": .string("build"), "name": .string("Build")]),
                    .object(["id": .string("plan"), "name": .string("Plan")])
                ])
            ])
        ]))
        XCTAssertEqual(info.configChoices.map(\.id), ["model", "mode"])
        XCTAssertEqual(info.configChoices[0].currentValue, "prov/gpt")
        XCTAssertEqual(info.configChoices[0].choices.map(\.value), ["prov/gpt", "prov/gpt-high"])
        XCTAssertEqual(info.configChoices[1].currentValue, "build")
        XCTAssertEqual(info.configChoices[1].choices.last?.value, "plan")
    }

    func testSetSessionOptionFallsBackToProtocolMethods() async throws {
        let transport = ScriptedTransport { message in
            guard let object = message.objectValue,
                  let id = object["id"],
                  let method = object["method"]?.stringValue else { return [] }
            switch method {
            case "initialize":
                return [makeResponse(id: id, result: initializePayload)]
            case "session/set_config_option":
                return [.object([
                    "jsonrpc": .string("2.0"),
                    "id": id,
                    "error": .object([
                        "code": .number(-32601),
                        "message": .string("Method not found: session/set_config_option")
                    ])
                ])]
            default:
                return [makeResponse(id: id, result: .object([:]))]
            }
        }
        let client = ACPAgentClient(transport: transport)
        _ = try await client.start()

        let refreshed = try await client.setSessionOption(sessionId: "ses_1", configId: "mode", value: "plan")
        XCTAssertTrue(refreshed.isEmpty)
        let setMode = try XCTUnwrap(transport.sent.last { $0["method"]?.stringValue == "session/set_mode" })
        XCTAssertEqual(setMode["params"]?["modeId"]?.stringValue, "plan")

        await client.close()
    }

    func testSessionListParsesSummaryAndRequestsProjectScope() async throws {
        let transport = ScriptedTransport { message in
            guard let object = message.objectValue,
                  let id = object["id"],
                  let method = object["method"]?.stringValue else { return [] }
            switch method {
            case "initialize":
                return [makeResponse(id: id, result: initializePayload)]
            case "session/list":
                return [makeResponse(id: id, result: .object([
                    "sessions": .array([
                        .object([
                            "sessionId": .string("ses_1"),
                            "cwd": .string("/tmp/project"),
                            "title": .string("Fix the build"),
                            "updatedAt": .string("2026-11-22T10:00:00Z")
                        ]),
                        .object(["sessionId": .string("ses_2"), "cwd": .string("/tmp/project")])
                    ])
                ]))]
            default:
                return [makeResponse(id: id, result: .object([:]))]
            }
        }
        let client = ACPAgentClient(transport: transport)
        _ = try await client.start()

        let cwd = URL(fileURLWithPath: "/tmp/project")
        let raw = try await client.listSessions(cwd: cwd)
        let sessions = ACPSessionSummary.parse(raw)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions.first?.title, "Fix the build")
        XCTAssertEqual(sessions.last?.title, nil)

        let request = try XCTUnwrap(transport.sent.last { $0["method"]?.stringValue == "session/list" })
        XCTAssertEqual(request["params"]?["cwd"]?.stringValue, cwd.path)

        await client.close()
    }

    // MARK: - Live

    func testLiveSessionAdvertisesCommands() async throws {
        guard ProcessInfo.processInfo.environment["ADBY_ACP_LIVE"] == "1" else {
            throw XCTSkip("set ADBY_ACP_LIVE=1 to exercise a real ACP agent")
        }
        guard let executable = liveExecutable() else {
            throw XCTSkip("set ADBY_ACP_BIN or acp.json to run the live ACP test")
        }
        let client = try ACPAgentClient(launch: .init(
            executableURL: executable,
            workingDirectory: FileManager.default.temporaryDirectory
        ))
        _ = try await client.start()
        defer { Task { await client.close() } }

        let collector = Task { () -> [ACPAvailableCommand] in
            for await update in client.events {
                if update.kind == "available_commands_update",
                   !update.availableCommands.isEmpty {
                    return update.availableCommands
                }
            }
            return []
        }
        let session = try await client.newSession(cwd: FileManager.default.temporaryDirectory)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 8_000_000_000)
            collector.cancel()
        }
        let commands = await collector.value
        timeout.cancel()
        XCTAssertFalse(session.sessionId.isEmpty)
        XCTAssertTrue(commands.contains { $0.name == "compact" },
                      "expected the agent to advertise /compact, got \(commands.map(\.name))")
    }

    func testLiveInitializeAgainstAgent() async throws {
        guard ProcessInfo.processInfo.environment["ADBY_ACP_LIVE"] == "1" else {
            throw XCTSkip("set ADBY_ACP_LIVE=1 to exercise a real ACP agent")
        }
        guard let executable = liveExecutable() else {
            throw XCTSkip("set ADBY_ACP_BIN or acp.json to run the live ACP test")
        }
        let client = try ACPAgentClient(launch: .init(
            executableURL: executable,
            workingDirectory: FileManager.default.temporaryDirectory
        ))
        let result = try await client.start()
        XCTAssertEqual(result.protocolVersion, 1)
        XCTAssertTrue(result.agentCapabilities.supportsLoadSession)
        XCTAssertTrue(result.agentCapabilities.sessionCapabilities?.supportsResume ?? false)
        XCTAssertNotNil(result.authMethods?.first?.terminalAuth)
        await client.close()
    }

    private func liveExecutable() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["ADBY_ACP_BIN"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        guard let found = ACPAgentRegistry.discover(environment: environment),
              let command = found.registry.launchable.first?.command else { return nil }
        return URL(fileURLWithPath: (command as NSString).expandingTildeInPath)
    }
}

// MARK: - Fixtures

private let initializePayload: JSONValue = .object([
    "protocolVersion": .number(1),
    "agentCapabilities": .object([
        "loadSession": .bool(true),
        "mcpCapabilities": .object(["http": .bool(true), "sse": .bool(true)]),
        "promptCapabilities": .object([
            "embeddedContext": .bool(true),
            "image": .bool(true)
        ]),
        "sessionCapabilities": .object([
            "fork": .object([:]),
            "list": .object([:]),
            "resume": .object([:])
        ])
    ]),
    "authMethods": .array([
        .object([
            "id": .string("example-agent-login"),
            "name": .string("Login with example-agent"),
            "description": .string("Run `example-agent auth login` in the terminal"),
            "_meta": .object([
                "terminal-auth": .object([
                    "command": .string("example-agent"),
                    "args": .array([.string("auth"), .string("login")]),
                    "label": .string("ExampleAgent Login")
                ])
            ])
        ])
    ]),
    "agentInfo": .object([
        "name": .string("ExampleAgent"),
        "version": .string("2.5.1-beta.0")
    ])
])

private let permissionParams: JSONValue = .object([
    "sessionId": .string("ses_1"),
    "toolCall": .object(["toolCallId": .string("call-1"), "title": .string("read")]),
    "options": .array([
        .object(["optionId": .string("once"), "name": .string("Allow once"), "kind": .string("allow_once")]),
        .object(["optionId": .string("always"), "name": .string("Always allow"), "kind": .string("allow_always")]),
        .object(["optionId": .string("never"), "name": .string("Reject"), "kind": .string("reject_once")])
    ])
])

private let configOptionsPayload: JSONValue = .array([
    .object([
        "id": .string("model"),
        "name": .string("Model"),
        "category": .string("model"),
        "type": .string("select"),
        "currentValue": .string("openai/gpt"),
        "options": .array([
            .object(["value": .string("openai/gpt"), "name": .string("OpenAI/GPT")]),
            .object(["value": .string("openai/gpt/high"), "name": .string("OpenAI/GPT (high)")])
        ])
    ]),
    .object([
        "id": .string("mode"),
        "name": .string("Session Mode"),
        "category": .string("mode"),
        "type": .string("select"),
        "currentValue": .string("build"),
        "options": .array([
            .object(["value": .string("build"), "name": .string("Build")]),
            .object([
                "value": .string("plan"),
                "name": .string("Plan"),
                "description": .string("read only")
            ])
        ])
    ])
])

private let echoResponder: @Sendable (JSONValue) -> [JSONValue] = { message in
    guard let object = message.objectValue,
          let id = object["id"],
          let method = object["method"]?.stringValue else { return [] }
    let result: JSONValue
    switch method {
    case "initialize":
        result = initializePayload
    case "session/new", "session/load":
        result = .object([
            "sessionId": .string("ses_1"),
            "models": .object([:]),
            "modes": .object([:]),
            "configOptions": configOptionsPayload
        ])
    case "session/set_config_option":
        result = .object(["configOptions": configOptionsPayload])
    case "session/prompt":
        result = .object(["stopReason": .string("end_turn")])
    default:
        result = .object([:])
    }
    return [.object(["jsonrpc": .string("2.0"), "id": id, "result": result])]
}

private func makeResponse(id: JSONValue, result: JSONValue) -> JSONValue {
    .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
}

private final class ScriptedTransport: ACPMessageTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let stream: AsyncThrowingStream<JSONValue, Error>
    private let continuation: AsyncThrowingStream<JSONValue, Error>.Continuation
    private var recorded: [JSONValue] = []
    private let responder: @Sendable (JSONValue) -> [JSONValue]

    init(responder: @escaping @Sendable (JSONValue) -> [JSONValue]) {
        self.responder = responder
        var continuation: AsyncThrowingStream<JSONValue, Error>.Continuation!
        self.stream = AsyncThrowingStream { continuation = $0 }
        self.continuation = continuation
    }

    var sent: [JSONValue] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func emit(_ message: JSONValue) {
        continuation.yield(message)
    }

    func send(_ message: JSONValue) async throws {
        record(message)
        for response in responder(message) {
            continuation.yield(response)
        }
    }

    private func record(_ message: JSONValue) {
        lock.lock()
        recorded.append(message)
        lock.unlock()
    }

    func messages() -> AsyncThrowingStream<JSONValue, Error> {
        stream
    }

    func close() async {
        continuation.finish()
    }
}
