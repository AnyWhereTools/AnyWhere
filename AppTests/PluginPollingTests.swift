import XCTest
import WebKit
import AnyWhereCore
@testable import AnyWhere

@MainActor
final class PluginPollingTests: XCTestCase {
    func testTAPDPageBackgroundCommandAndRevocation() async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("anywhere-tapd-reminder")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["manifest.json", "index.html", "ui.js", "worker.html", "worker.js", "request.zsh"] {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: root.appendingPathComponent(name))
        }
        let pack = "test-poll-" + UUID().uuidString, id = UUID()
        let runtime = PluginCommandRuntime()
        let services = PluginServices(namespace: "test.poll.\(id).")
        defer {
            runtime.reconcile([], services: services)
            services.reconcile([])
            try? FileManager.default.removeItem(at: PackManager.dataDirectory(pack))
        }
        var definition = try PackSnapshot.read(in: root).manifest.actions[0]
        definition.settings = [PackSetting(key: "TOKEN", title: "Test", type: .text, defaultValue: "fixture")]
        let action = MenuAction(id: id, title: "Test", icon: .symbol("bolt"), kind: .openPluginUI,
            matching: MatchRule(), placement: .topLevel, packID: pack, isEnabled: true, sortOrder: 0)
        let entry = PluginLauncherEntry(id: id, action: action, definition: definition, directory: root)
        let scriptURL = root.appendingPathComponent("request.zsh")
        let fixture = #"""
        fixture() {
          read -r header
          [[ "$header" == "Authorization: Bearer fixture" ]] || exit 1
          print -r -- "$request" >> calls
          case "$request" in
            users/info) print '{"status":1,"data":{"id":"7","nick":"tester","current_company_id":"56"}}' ;;
            workspaces/*) print '{"status":1,"data":[{"Workspace":{"id":"123","name":"Test"}},{"Workspace":{"id":"456","name":"Other"}}]}' ;;
            user_oauth/*)
              if [[ -f limited ]]; then printf '429'; return; fi
              if [[ -f invalid ]]; then printf '401'; return; fi
              cat bugs ;;
            *) exit 2 ;;
          esac
          printf 200
        }

        """#
        try (fixture + (try String(contentsOf: scriptURL)).replacingOccurrences(of: "/usr/bin/curl", with: "fixture"))
            .write(to: scriptURL, atomically: true, encoding: .utf8)
        let bugs = root.appendingPathComponent("bugs")
        try #"{"status":1,"data":[]}"#.write(to: bugs, atomically: true, encoding: .utf8)
        let store = PluginServices.store(entry)
        var config = PluginPolling()
        config.enabled = false
        try store.setPolling(config)
        services.reconcile([entry])
        runtime.reconcile([entry], services: services)
        let poller = try XCTUnwrap(runtime.poller(for: entry))
        let ui = PluginSession(entry: entry, invocation: .init(actionID: id, source: .launcher),
                               notificationServices: services, commandRuntime: runtime)
        defer { ui.close() }
        ui.webView.frame = NSRect(x: 0, y: 0, width: 680, height: 650)
        for _ in 0..<200 {
            if ui.webView.url != nil && !ui.webView.isLoading { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let result = try await ui.webView.callAsyncJavaScript("""
          for(let i=0;i<100 && document.getElementById('status').textContent!=='已关闭';i++) await new Promise(r=>setTimeout(r,20));
          const el = id => document.getElementById(id);
          el('preset').value='custom'; el('limited').checked=true;
          el('preset').dispatchEvent(new Event('change',{bubbles:true}));
          if (document.documentElement.scrollWidth > 680) return 'layout overflow';
          el('seconds').value='29';
          if (el('settings').checkValidity()) return 'interval too short';
          el('seconds').value='181';
          if (el('settings').checkValidity()) return 'interval too long';
          el('seconds').value='45'; el('end').value=el('start').value;
          el('settings').requestSubmit();
          await new Promise(resolve => setTimeout(resolve, 0));
          if (!el('message').textContent.includes('不能相同') ||
              (await anywhere.polling.status()).config.interval !== 30) return 'invalid window accepted';
          el('seconds').value='47'; el('start').value='22:00'; el('end').value='08:00';
          el('repeat').value='work'; el('comment').checked=false;
          el('settings').requestSubmit();
          for(let i=0;i<100 && (await anywhere.polling.status()).config.interval!==47;i++) await new Promise(r=>setTimeout(r,20));
          try { await anywhere.commands.invoke('check') } catch(e) { return e.code }
          """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? String, "denied")
        XCTAssertNil(ui.error)
        config = try store.polling()
        XCTAssertEqual(config.interval, 47)
        XCTAssertEqual(config.weekdays, [2,3,4,5,6])
        XCTAssertEqual(config.start, 1320)
        XCTAssertEqual(config.end, 480)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("calls").path))
        let manual = try await ui.webView.callAsyncJavaScript("""
          const el = id => document.getElementById(id);
          el('test').click();
          for(let i=0;i<100 && !el('project-456');i++) await new Promise(r=>setTimeout(r,20));
          if (!el('project-123')?.checked || !el('project-456')?.checked || !el('allProjects').checked) return 'default selection';
          el('allProjects').click();
          if (el('project-123').checked || el('project-456').checked) return 'clear all';
          el('project-123').click();
          if (!el('allProjects').indeterminate) return 'partial selection';
          el('settings').requestSubmit();
          for(let i=0;i<100 && !(await anywhere.polling.status()).config.options.projects;i++) await new Promise(r=>setTimeout(r,20));
          const result = await anywhere.polling.check();
          for(let i=0;i<100 && el('count').textContent!=='0';i++) await new Promise(r=>setTimeout(r,20));
          el('project-456').click();
          el('seconds').value='88';
          window.__anywhereEnter({});
          for(let i=0;i<100 && el('seconds').value!=='47';i++) await new Promise(r=>setTimeout(r,20));
          if (el('seconds').value!=='47' || el('project-456').checked) return 'stale selection after re-entry';
          return result.verified && !result.next && el('project-123').checked && !el('project-456').checked;
          """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(manual as? Bool, true, String(describing: manual))
        config = try store.polling()
        XCTAssertEqual(config.options["projects"]?.object?["ids"], .array([.string("123")]))
        XCTAssertTrue(try store.reminders().isEmpty)
        ui.close()
        try #"{"status":1,"data":[{"Bug":{"id":"1111111111111111111","title":"Reminder","current_owner":"tester;","status":"new","created":"a","modified":"a"}}]}"#
            .write(to: bugs, atomically: true, encoding: .utf8)
        config.enabled = true
        config.limited = false
        try poller.configure(config)
        for _ in 0..<160 {
            if try !store.reminders().isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let status = try poller.status()
        let reminder = try XCTUnwrap(store.reminders().first, "\(status)")
        XCTAssertTrue(reminder.body.contains("Reminder"))
        XCTAssertTrue(reminder.usesPanel)
        XCTAssertEqual(reminder.actions?.map(\.id), ["later", "view"])
        for _ in 0..<100 {
            if try poller.status()["running"] as? Bool == false { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertGreaterThan(try poller.status()["next"] as? Double ?? 0, Date().timeIntervalSince1970 + 40)
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(try poller.status()["next"] as? Double, 0)
        try Data().write(to: root.appendingPathComponent("invalid"))
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<200 {
            if try poller.status()["paused"] as? Bool == true { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(try poller.status()["paused"] as? Bool, true)
        XCTAssertEqual(try store.reminders().map(\.id), ["auth"])
        try Data().write(to: root.appendingPathComponent("limited"))
        runtime.configurationChanged(id)
        for _ in 0..<200 {
            if try (poller.status()["cooldown"] as? Double ?? 0) > 0 { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertGreaterThan(try poller.status()["next"] as? Double ?? 0, Date().timeIntervalSince1970 + 290)
        XCTAssertTrue(try store.reminders().isEmpty)
        do { try await poller.check(manual: true); XCTFail("Manual request bypassed backoff") } catch {}
        let calls = try String(contentsOf: root.appendingPathComponent("calls"))
        XCTAssertTrue(calls.contains("workspace_id=123"))
        XCTAssertFalse(calls.contains("workspace_id=456"))
        runtime.reconcile([], services: services)
        XCTAssertNil(runtime.poller(for: entry))
        do { try await poller.check(manual: true); XCTFail("Disabled action ran") } catch {}
    }
}
