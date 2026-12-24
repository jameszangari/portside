import AppKit
import Combine
import XCTest
@testable import portside

/// The Raycast-style tools: favorites and aliases, typed text, questions
/// before a destructive command, conversions, layouts, scripts, templates.
@MainActor
final class CommandCenterToolsTests: XCTestCase {
    private func item(_ name: String, title: String) -> CommandCenterItem {
        CommandCenterItem(id: CommandID("test.\(name)")!, title: title)
    }

    private func ranked(_ query: String, _ items: [CommandCenterItem]) -> [String] {
        var state = CommandCenterState()
        _ = state.send(.open(items))
        _ = state.send(.query(query))
        _ = state.send(.key(.down))
        return state.results.map(\.title)
    }

    // MARK: Favorites, aliases, hidden

    func testPersonalChoicesPinRenameAndHideRows() {
        let store = CommandCenterPersonalStore(url: nil)
        let items = [item("a", title: "Alpha"), item("b", title: "Beta"), item("c", title: "Gamma")]
        store.toggleFavorite(items[2].id)
        store.toggleFavorite(items[1].id)
        store.setAlias("  zz top \nsecond", for: items[0].id)
        XCTAssertEqual(store.value.aliases[items[0].id.rawValue], "zz top")
        XCTAssertEqual(CommandCenterRanker.defaultOrder(store.value.applied(to: items)).map(\.title), ["Gamma", "Beta", "Alpha"])
        store.moveFavorite(items[1].id, by: -1)
        XCTAssertEqual(CommandCenterRanker.defaultOrder(store.value.applied(to: items)).map(\.title), ["Beta", "Gamma", "Alpha"])
        XCTAssertEqual(ranked("zz top", store.value.applied(to: items)).first, "Alpha")
        store.setHidden(true, for: items[0].id)
        XCTAssertEqual(store.value.applied(to: items).map(\.title), ["Beta", "Gamma"])
        store.setAlias("", for: items[0].id)
        XCTAssertTrue(store.value.aliases.isEmpty)
    }

    func testPersonalChoicesSurviveARestartAndABadFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("personal-\(UUID().uuidString)/p.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let id = item("a", title: "Alpha").id
        let store = CommandCenterPersonalStore(url: url)
        store.toggleFavorite(id)
        store.setAlias("al", for: id)
        store.setWebSearch(.kagi)
        XCTAssertEqual(CommandCenterPersonalStore(url: url).value, store.value)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try Data(#"{"favorites": 4, "aliases": {"nonsense": "x"}, "webSearch": "bing"}"#.utf8).write(to: url)
        let next = CommandCenterPersonalStore(url: url).value
        XCTAssertTrue(next.favorites.isEmpty && next.aliases.isEmpty)
        XCTAssertEqual(next.webSearch, .bing)
        XCTAssertFalse(next.returnPastes, "pasting is only ever chosen")
    }

    func testARefusedResultShortcutIsNamedAndTheRestStillWork() {
        final class Token {}
        let good = HotkeyChord(keyCode: 0, modifiers: HotkeyChord.commandCenterDefault.modifiers)
        let bad = HotkeyChord(keyCode: 1, modifiers: HotkeyChord.commandCenterDefault.modifiers)
        var pressed: [CommandCenterResultID] = []
        var actions: [() -> Void] = []
        let hotkeys = CommandCenterItemHotkeys(registrar: { chord, action in
            guard chord == good else { return nil }
            actions.append(action)
            return Token()
        }, onPress: { pressed.append($0) })
        hotkeys.update(["command:test.a": good, "command:test.b": bad])
        XCTAssertEqual(hotkeys.refused, ["command:test.b"])
        actions.first?()
        XCTAssertEqual(pressed.map(\.rawValue), ["command:test.a"])
    }

    // MARK: Look and hover

    func testThePanelTakesTheDocksOrMenuBarsLook() {
        var dock = DockLook(cornerRadius: 40)
        dock.background.style = .solid
        dock.background.solid.opacity = 1
        var bar = MenuBarLook()
        bar.background.style = .solid
        bar.background.solid.opacity = 1
        bar.cornerRadius = 12
        XCTAssertEqual(CommandCenterStyle.dock.look(dock: dock, menuBar: bar)?.background, dock.background)
        XCTAssertEqual(CommandCenterStyle.dock.look(dock: dock, menuBar: bar)?.cornerRadius, CommandCenterStyle.largestCorner)
        XCTAssertNil(CommandCenterStyle.menuBar.look(dock: dock, menuBar: bar), "no shape, no background to share")
        bar.shape = .full
        XCTAssertEqual(CommandCenterStyle.menuBar.look(dock: dock, menuBar: bar)?.background, bar.background)
        XCTAssertEqual(CommandCenterStyle.menuBar.look(dock: dock, menuBar: bar)?.cornerRadius, 12)
        bar.background.solid.opacity = 0.45
        bar.background.solid.blur = false
        XCTAssertEqual(CommandCenterStyle.menuBar.look(dock: dock, menuBar: bar)?.background.solid.blur, true, "text behind must not show through")
        XCTAssertNil(CommandCenterStyle.system.look(dock: dock, menuBar: bar))
        XCTAssertEqual(CommandCenterPersonal().style, .dock)
    }

    func testARestingPointerNeverHighlightsAndTypingClearsIt() {
        var point = NSPoint(x: 5, y: 5)
        let hover = CommandCenterHover(pointer: { point })
        hover.settle()
        hover.over("a")
        XCTAssertNil(hover.target, "the row appeared under the pointer")
        point.x = 6
        hover.over("a")
        XCTAssertEqual(hover.target, "a")
        hover.over("b")
        hover.left("a")
        XCTAssertEqual(hover.target, "b", "leaving late does not clear the next row")
        hover.settle()
        XCTAssertNil(hover.target)
    }

    // MARK: Typed text

    func testTextAfterANameIsPassedAndAskedForWhenMissing() throws {
        var link = item("wiki", title: "Wikipedia")
        link.invocation.input = .string("id")
        link.argument = CommandCenterArgument(title: "Look up {text}", prompt: "Type what to look up.")
        link.alias = "w"
        XCTAssertEqual(link.displayTitle(for: "wikipedia swift bird"), "Look up swift bird")
        XCTAssertEqual(link.resolvedInvocation(for: "w swift").input, .string("id\nswift"))
        XCTAssertNil(link.argumentText(in: "wikipediaswift"))
        let split = CommandCenterArgument.split("id\na\nb")
        XCTAssertEqual(split.value, "id")
        XCTAssertEqual(split.text, "a\nb")

        var state = CommandCenterState()
        _ = state.send(.open([link]))
        let effects = state.send(.key(.return)).effects
        XCTAssertFalse(effects.contains(.run(link.id)))
        XCTAssertEqual(state.query, "w ")
        XCTAssertEqual(state.notice?.kind, .hint)
        _ = state.send(.query("w swift"))
        XCTAssertEqual(state.send(.key(.return)).effects, [.run(link.id)])
    }

    func testVolumeTakesANumberByItsShortName() {
        let volume = SystemCommands.volumeItem(CommandRegistry())
        XCTAssertEqual(volume.displayTitle(for: "volume 40"), "Set Volume to 40")
        XCTAssertEqual(ranked("volume 40", [volume, item("a", title: "Alpha")]), ["Set Volume"])
    }

    func testTheFallbackIsListedLastAndOnlyForText() {
        var web = item("web", title: "Search the web")
        web.isFallback = true
        web.argument = CommandCenterArgument(title: "Search for {text}", prompt: "")
        XCTAssertEqual(ranked("alpha", [web, item("a", title: "Alpha")]), ["Alpha", "Search the web"])
        XCTAssertEqual(ranked("nothing like it", [web, item("a", title: "Alpha")]), ["Search the web"])
        var state = CommandCenterState()
        _ = state.send(.open([web, item("a", title: "Alpha")]))
        XCTAssertEqual(state.results.map(\.title), ["Alpha"])
    }

    func testAnAppThatLoadsLateTakesTheHighlightFromTheWebSearch() {
        var web = item("web", title: "Search the web")
        web.isFallback = true
        var state = CommandCenterState()
        _ = state.send(.open([web]))
        _ = state.send(.query("safari"))
        _ = state.send(.key(.up))
        XCTAssertEqual(state.selection, web.id)
        let safari = item("safari", title: "Safari")
        for effect in state.send(.catalog([web, safari])).effects {
            if case .search(let request) = effect { _ = state.send(.results(request, [safari.id, web.id])) }
        }
        XCTAssertEqual(state.selection, safari.id)
    }

    // MARK: Confirmation

    func testADestructiveCommandNeedsASecondReturn() {
        var trash = item("trash", title: "Empty Trash")
        trash.invocation.confirmation = "Empty the Trash?"
        var state = CommandCenterState()
        _ = state.send(.open([trash]))
        XCTAssertFalse(state.send(.key(.return)).effects.contains(.run(trash.id)))
        XCTAssertEqual(state.notice, CommandCenterNotice(kind: .confirm, message: "Empty the Trash?"))
        XCTAssertFalse(state.send(.activate(trash.id)).effects.contains(.run(trash.id)), "a double click is not a yes")
        _ = state.send(.key(.escape))
        XCTAssertNil(state.pendingConfirmation)
        XCTAssertTrue(state.isVisible, "Escape only answers the question")
        _ = state.send(.key(.return))
        _ = state.send(.query("x"))
        XCTAssertNil(state.pendingConfirmation, "typing drops the question")
        _ = state.send(.query("trash"))
        _ = state.send(.key(.return))
        XCTAssertEqual(state.send(.key(.return)).effects, [.run(trash.id)])
    }

    func testEveryCommandThatLosesWorkAsksFirst() {
        // A stand-in for the open apps: a CI machine has none, and then there is nothing to ask.
        var actions = SystemActions.live
        actions.apps = { [NSRunningApplication.current] }
        let commands = Dictionary(uniqueKeysWithValues: SystemCommands.commands(actions).map { ($0.id.rawValue, $0) })
        for id in ["commandCenter.emptyTrash", "commandCenter.quitAllApps"] { XCTAssertNotNil(commands[id]?.confirmation(), id) }
        // macOS shows its own dialog for these: never the events that skip it.
        XCTAssertEqual(SystemActions.SessionRequest.restart.eventID, AEEventID(kAEShowRestartDialog))
        XCTAssertEqual(SystemActions.SessionRequest.shutDown.eventID, AEEventID(kAEShowShutdownDialog))
        XCTAssertEqual(SystemActions.SessionRequest.logOut.eventID, AEEventID(kAELogOut))
    }

    /// The rows as Command Center builds them, after the module registry has
    /// wrapped the commands. The registry once dropped the question, so one
    /// Return emptied the Trash. Every action here is a stand-in.
    func testTheQuestionSurvivesRegistrationAndOneReturnRunsNothing() async throws {
        var ran: [String] = []
        var system = SystemActions.live
        system.emptyTrash = { ran.append("trash"); return nil }
        system.power = { ran.append($0); return nil }
        system.session = { _ in ran.append("session"); return nil }
        system.lock = { ran.append("lock"); return nil }
        system.apps = { [] }
        var actions = CommandCenterActions.none
        actions.system = system
        let commands = CommandRegistry()
        let modules = ModuleRegistry(commands: commands, permissions: PermissionGate())
        let module = CommandCenterModule(center: CommandCenter(commands: commands, moduleTitle: { _ in nil }), chords: Just(nil).eraseToAnyPublisher(), actions: actions)
        try modules.register(module)
        modules.enable(CommandCenterModule.moduleID)

        for original in module.commands() {
            let registered = try XCTUnwrap(commands.descriptor(for: original.id))
            XCTAssertEqual(registered.confirmation(), original.confirmation(), original.id.rawValue)
            XCTAssertEqual(registered.group, original.group, original.id.rawValue)
        }
        let items = CommandCenterCatalog.items(registry: commands, moduleTitle: { _ in nil }, sources: CommandCenterSources(personal: CommandCenterPersonalStore(url: nil)))
        let trash = try XCTUnwrap(items.first { $0.id == .command(SystemCommands.emptyTrash) })
        var state = CommandCenterState()
        _ = state.send(.open(items))
        _ = state.send(.query("empty trash"))
        XCTAssertFalse(state.send(.key(.return)).effects.contains(.run(trash.id)))
        XCTAssertEqual(state.pendingConfirmation?.itemID, trash.id)
        XCTAssertEqual(state.send(.key(.return)).effects, [.run(trash.id)])
        XCTAssertTrue(ran.isEmpty)
        let result = await commands.execute(SystemCommands.emptyTrash)
        XCTAssertEqual(result, .success("Trash emptied"))
        XCTAssertEqual(ran, ["trash"])
    }

    // MARK: Answers

    private func convert(_ query: String) -> String? {
        UnitConverter.answer(query, locale: Locale(identifier: "en_US")) { from, to in
            from == "USD" && to == "EUR" ? .success(0.5) : .failure(CommandFailure(reason: "no rate"))
        }?.output
    }

    func testUnitsAndMoneyConvert() {
        XCTAssertEqual(convert("10 km in m")?.hasPrefix("10,000"), true)
        XCTAssertEqual(convert("212 f to c")?.hasPrefix("100"), true)
        XCTAssertEqual(convert("1 gb in mb")?.hasPrefix("1,000"), true)
        XCTAssertEqual(convert("100 usd in eur")?.contains("50"), true)
        XCTAssertNil(convert("10 km in kg"), "different kinds")
        XCTAssertNil(convert("open mail"))
    }

    func testCalculatorPercentsAndFunctions() {
        func value(_ text: String) -> Double? { try? ArithmeticCalculator.evaluate(text, locale: Locale(identifier: "en_US")).get().value }
        XCTAssertEqual(value("12% of 80") ?? 0, 9.6, accuracy: 1e-9)
        XCTAssertEqual(value("sqrt(16)+1"), 5)
        XCTAssertEqual(value("2*pi") ?? 0, 2 * .pi, accuracy: 1e-9)
    }

    func testDatesAndTimeZones() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))
        func answer(_ query: String) -> String? { DateAnswers.answer(query, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))?.output }
        XCTAssertEqual(answer("days until dec 25")?.contains("5"), true)
        XCTAssertEqual(answer("time in tokyo")?.contains("9:00"), true)
        XCTAssertNil(answer("time machine"))
    }

    func testCurrencyTableParsesAndIsOffUntilTurnedOn() async throws {
        let xml = Data("<Cube time='2026-12-22'><Cube currency='USD' rate='1.25'/><Cube currency='GBP' rate='0.8'/></Cube>".utf8)
        let table = try XCTUnwrap(CurrencyRates.parse(xml, fetched: Date()))
        XCTAssertEqual(table.date, "2026-12-22")
        XCTAssertEqual(table.perEuro, ["EUR": 1, "USD": 1.25, "GBP": 0.8])
        XCTAssertNil(CurrencyRates.parse(Data("<html>".utf8), fetched: Date()))
        let fetched = expectation(description: "no request while off")
        fetched.isInverted = true
        let rates = CurrencyRates(url: nil, fetch: { fetched.fulfill(); return xml })
        rates.refreshIfOld()
        await fulfillment(of: [fetched], timeout: 0.2)
        guard case .failure = rates.rate("USD", "EUR") else { return XCTFail("off") }
    }

    // MARK: Windows

    func testLayoutsFillTheAreaWithoutGapsOrOverlap() throws {
        let area = CGRect(x: 7, y: 33, width: 1511, height: 943), window = CGRect(x: 100, y: 100, width: 600, height: 400)
        func frame(_ placement: WindowPlacement) throws -> CGRect { try XCTUnwrap(placement.frame(for: window, in: area)) }
        XCTAssertEqual(try frame(.leftHalf).maxX, try frame(.rightHalf).minX)
        XCTAssertEqual(try frame(.firstThird).maxX, try frame(.centerThird).minX)
        XCTAssertEqual(try frame(.centerThird).maxX, try frame(.lastThird).minX)
        XCTAssertEqual(try frame(.maximize), area)
        for placement in WindowPlacement.allCases {
            guard let result = placement.frame(for: window, in: area) else { continue }
            XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(result), "\(placement)")
        }
        let next = CGRect(x: 2000, y: 0, width: 1000, height: 800)
        XCTAssertEqual(WindowPlacement.carried(try frame(.maximize), from: area, to: next), next)
        XCTAssertEqual(WindowManager.accessibilityRect(NSRect(x: 0, y: 100, width: 10, height: 50), primaryTop: 1000), CGRect(x: 0, y: 850, width: 10, height: 50))
    }

    // MARK: Templates and keywords

    func testQuicklinkTextIsEncodedAndNeverPicksTheSite() throws {
        let url = try QuicklinkTemplate.fill("https://example.com/s?q={query}", query: "a&b=c d/#", clipboard: nil).get()
        XCTAssertEqual(url.absoluteString, "https://example.com/s?q=a%26b%3Dc%20d%2F%23")
        for link in ["https://{query}/", "https://{query}.example.com/a", "{query}://example.com"] {
            guard case .failure = QuicklinkTemplate.fill(link, query: "evil.com", clipboard: nil) else { return XCTFail(link) }
        }
    }

    func testSnippetPlaceholdersAreFilledOnce() {
        let text = SnippetTemplate.fill("{clipboard} {uuid} {other} {query}", query: "{date}", clipboard: "{uuid}", uuid: { "ID" })
        XCTAssertEqual(text, "{uuid} ID {other} {date}")
    }

    func testKeywordsMatchOnlyWhenJustFinished() {
        var buffer = KeywordBuffer()
        buffer.type("hello ;sig")
        XCTAssertEqual(buffer.match([";sig", "sig"]), ";sig")
        buffer.clear()
        buffer.type("design")
        XCTAssertNil(buffer.match(["sign"]), "inside a word")
        buffer.deleteBackward()
        XCTAssertEqual(buffer.text, "desig")
        buffer.type(String(repeating: "x", count: 100))
        XCTAssertLessThanOrEqual(buffer.text.count, KeywordBuffer.limit)
    }

    // MARK: Scripts

    func testRaycastHeadersParse() throws {
        let header = """
        #!/bin/bash
        # @raycast.schemaVersion 1
        # @raycast.title Say Hello
        # @raycast.mode fullOutput
        # @raycast.packageName Demo
        # @raycast.icon 👋
        # @raycast.argument1 { "type": "text", "placeholder": "name", "optional": true }
        # @raycast.needsConfirmation true
        """
        let script = try XCTUnwrap(ScriptCommand.parse(header, path: "/tmp/hello.sh", isExecutable: true))
        XCTAssertEqual([script.title, script.package, script.emoji, script.argument], ["Say Hello", "Demo", "👋", "name"])
        XCTAssertEqual(script.mode, .fullOutput)
        XCTAssertFalse(script.argumentIsRequired)
        XCTAssertTrue(script.needsConfirmation)
        XCTAssertNil(ScriptCommand.parse("#!/bin/sh\necho hi", path: "/tmp/x", isExecutable: true))
        XCTAssertEqual(script.invocation(text: "a; rm -rf /").arguments, ["a; rm -rf /"], "one argument, never a shell line")
        XCTAssertEqual(ScriptCommand.plain(Data("\u{1B}[31mred\u{1B}[0m\n".utf8)), "red")
    }

    func testAScriptRunsFromTheChosenFolderOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("hi.sh")
        try "#!/bin/sh\n# @raycast.title Hi\necho first\necho \"hi $1\"\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let service = ScriptCommandsService(url: nil)
        service.isActive = true
        service.setFolder(folder.path)
        for _ in 0..<100 where service.scripts.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let path = try XCTUnwrap(service.scripts.first?.path)
        guard case .success(let message) = await service.run(path + "\nthere you") else { return XCTFail("run") }
        XCTAssertEqual(message, "hi there you")
        guard case .failure = await service.run("/bin/ls") else { return XCTFail("not in the folder") }
    }

    // MARK: Schedule

    func testOnlyAnEventWithinTheHourIsOfferedBeforeTyping() async throws {
        let now = Date()
        func event(_ id: String, in minutes: Double) -> ScheduledEvent {
            ScheduledEvent(id: id, title: id, calendar: "Work", start: now.addingTimeInterval(minutes * 60), end: now.addingTimeInterval(minutes * 60 + 1800), isAllDay: false, meeting: nil)
        }
        let events = [event("over", in: -60), event("soon", in: 10), event("later", in: 180)]
        let provider = ScheduleProvider(now: { now }, read: { _, _ in events })
        XCTAssertTrue(provider.items(query: "", registry: CommandRegistry()).isEmpty, "off")
        provider.isActive = true
        let read = expectation(description: "read")
        provider.opened { read.fulfill() }
        await fulfillment(of: [read], timeout: 2)
        let items = provider.items(query: "", registry: CommandRegistry())
        XCTAssertEqual(items.map(\.title), ["soon", "later"])
        XCTAssertEqual(CommandCenterRanker.defaultOrder(items).map(\.title), ["soon"])
    }
}
