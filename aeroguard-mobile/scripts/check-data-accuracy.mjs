import assert from 'node:assert/strict';
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import vm from 'node:vm';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const webView = readFileSync(join(root, 'ios/AeroGuardMobile/Views/WebView.swift'), 'utf8');
const script = webView.split('let scriptSource = """')[1].split('"""')[0];
const messages = [];
const timers = new Map();
let nextTimer = 0;
const context = {
  navigator: { geolocation: {} },
  window: { webkit: { messageHandlers: { locationHandler: { postMessage: message => messages.push(message) } } } },
  setTimeout(callback) { const id = ++nextTimer; timers.set(id, callback); return id; },
  clearTimeout(id) { timers.delete(id); },
};
vm.runInNewContext(script, context);
const getPosition = context.navigator.geolocation.getCurrentPosition;
const results = [];
getPosition(position => results.push(['first', position]), undefined, { timeout: 1000 });
getPosition(position => results.push(['second', position]), undefined, { timeout: 1000 });
assert.notEqual(messages[0].requestId, messages[1].requestId);
const position = { coords: { latitude: 41, longitude: 29, accuracy: 12 }, timestamp: 123456 };
context.window.aeroGuardLocationResult([messages[0].requestId, messages[1].requestId], position, null);
assert.deepEqual(results, [['first', position], ['second', position]]);
assert.equal(timers.size, 0);

let timedOut = false;
getPosition(() => assert.fail('An expired request received a late GPS result'), error => {
  timedOut = error.code === 3;
}, { timeout: 1 });
const expiredId = messages.at(-1).requestId;
[...timers.values()][0]();
assert.equal(timedOut, true);
assert.equal(messages.at(-1).cancel, true);
context.window.aeroGuardLocationResult([expiredId], position, null);
let denial;
getPosition(() => assert.fail('Denied GPS request succeeded'), error => { denial = error.code; });
context.window.aeroGuardLocationResult([messages.at(-1).requestId], null, { code: 1, message: 'Permission denied' });
assert.equal(denial, 1);
console.log('PASS: native GPS bridge concurrency, timeout, late-result suppression and denial');

function bridgeContext(responses, official = false) {
  const posted = [];
  const locationMessages = [];
  const timers = new Map();
  let nextTimer = 0;
  const context = {
    Date, Number, Math, JSON, Promise,
    navigator: { geolocation: {} },
    window: {
      __aeroGuardOfficialBridge: official,
      fetch: async (input) => {
        const url = String(input);
        const body = responses[url];
        if (!body) throw new Error(`Unexpected fetch ${url}`);
        return { url, clone() { return this; }, json: async () => body };
      },
      webkit: { messageHandlers: {
        locationHandler: { postMessage: message => locationMessages.push(message) },
        airQualityData: { postMessage: value => posted.push(value) },
      } },
    },
    setTimeout(callback) { const id = ++nextTimer; timers.set(id, callback); return id; },
    clearTimeout(id) { timers.delete(id); },
  };
  vm.runInNewContext(script, context);
  return { posted, locationMessages, getPosition: context.navigator.geolocation.getCurrentPosition, context };
}

const minuteAgo = new Date(Date.now() - 60 * 1000).toISOString();
const stationBody = (idx, aqi = 83) => ({
  status: 'ok',
  data: { idx, aqi, city: { name: '  Kadıköy  ', geo: [40.99, 29.03] }, time: { iso: minuteAgo, s: 'ignored', tz: '+03:00' } },
});
{
  const bridge = bridgeContext({
    'https://api.waqi.info/map/bounds/?latlng=1': { status: 'ok', data: [{ uid: 2, aqi: 190 }] },
    'https://api.waqi.info/feed/@9/?token=test-key': stationBody(9, 0),
    'https://api.waqi.info/search/?token=test-key&keyword=Ankara': { status: 'ok', data: [] },
    'https://api.waqi.info/feed/@2/?token=test-key': stationBody(2, 190),
    'https://tiles.waqi.info/tiles/usepa-aqi/1/2/3.png?token=test-key': { status: 'ok' },
  });
  let finished;
  bridge.getPosition(() => {
    finished = (async () => {
      await bridge.context.window.fetch('https://api.waqi.info/map/bounds/?latlng=1');
      await bridge.context.window.fetch('https://api.waqi.info/feed/@9/?token=test-key');
      await bridge.context.window.fetch('https://api.waqi.info/search/?token=test-key&keyword=Ankara');
      await bridge.context.window.fetch('https://api.waqi.info/feed/@2/?token=test-key');
      await bridge.context.window.fetch('https://tiles.waqi.info/tiles/usepa-aqi/1/2/3.png?token=test-key');
    })();
  });
  bridge.context.window.aeroGuardLocationResult([bridge.locationMessages.at(-1).requestId], { coords: { latitude: 41, longitude: 29 } }, null);
  await finished;
  assert.equal(bridge.posted.length, 1);
  assert.equal(bridge.posted[0].stationId, 9);
  assert.equal(bridge.posted[0].aqi, 0);
  assert.equal(bridge.posted[0].location, 'Kadıköy');
  assert.equal(bridge.posted[0].observedAt, minuteAgo);
  assert.deepEqual([bridge.posted[0].latitude, bridge.posted[0].longitude], [40.99, 29.03]);
  console.log('PASS: location flow publishes the primary station only, including a measured zero');
}

{
  const invalid = stationBody(3, '-');
  const bridge = bridgeContext({
    'https://api.waqi.info/feed/@3/?token=test-key': invalid,
    'https://api.waqi.info/feed/here/?token=test-key': stationBody(4, '12'),
  });
  let finished;
  bridge.getPosition(() => {}, () => {
    finished = (async () => {
      await bridge.context.window.fetch('https://api.waqi.info/feed/@3/?token=test-key');
      await bridge.context.window.fetch('https://api.waqi.info/feed/here/?token=test-key');
    })();
  });
  bridge.context.window.aeroGuardLocationResult([bridge.locationMessages.at(-1).requestId], null, { code: 2, message: 'Position unavailable' });
  await finished;
  assert.equal(bridge.posted.length, 1);
  assert.equal(bridge.posted[0].stationId, 4);
  assert.equal(bridge.posted[0].aqi, 12);
  console.log('PASS: invalid primary feed does not block the fallback station or invent an AQI');
}

{
  const bridge = bridgeContext({
    'https://api.waqi.info/feed/@9/?token=test-key': stationBody(9, 40),
  }, true);
  let finished;
  bridge.getPosition(() => {
    finished = bridge.context.window.fetch('https://api.waqi.info/feed/@9/?token=test-key');
  });
  bridge.context.window.aeroGuardLocationResult([bridge.locationMessages.at(-1).requestId], { coords: { latitude: 41, longitude: 29 } }, null);
  await finished;
  assert.equal(bridge.posted.length, 0);
  console.log('PASS: official web bridge suppresses fetch capture so searched stations cannot overwrite it');

const widgetPlist = readFileSync(join(root, 'ios/AeroGuardWidget/Info.plist'), 'utf8');
const widgetToken = widgetPlist.match(/<key>WAQIAPIToken<\/key>\s*<string>([^<]*)<\/string>/);
const mobileConstants = readFileSync(join(root, 'src/constants/constants.ts'), 'utf8');
const mobileToken = mobileConstants.match(/WAQI_TOKEN = '([^']*)'/);
if (!widgetToken || !mobileToken || widgetToken[1].trim().length < 8 || widgetToken[1] !== mobileToken[1]) {
  throw new Error('Widget extension is missing the same non-empty WAQI token the app uses to refresh a saved station');
}
console.log('PASS: widget extension has a WAQI token for background refresh');
}

// Compile the actual widget provider against small host-side WidgetKit/storage stand-ins.
// This executes the same freshness and missing-data logic without a simulator or app-group writes.
const widget = readFileSync(join(root, 'ios/AeroGuardWidget/AeroGuardWidget.swift'), 'utf8');
const provider = widget.slice(widget.indexOf('struct Provider:'), widget.indexOf('struct AeroGuardWidgetEntryView:'))
  .replaceAll('UserDefaults', 'MemoryDefaults');
const temp = mkdtempSync(join(tmpdir(), 'aeroguard-native-data-test-'));
const swift = `import Foundation
struct Context {}
protocol AppIntentTimelineProvider {}
protocol TimelineEntry {}
struct ConfigurationAppIntent {}
enum WidgetStationRefresher {
    static var calls = 0
    static func refreshLastStation() async { calls += 1 }
}
enum TimelinePolicy { case after(Date) }
struct Timeline<T> { let entries: [T]; let policy: TimelinePolicy }
final class MemoryDefaults {
    static var record: [String: Any]?
    static var widgetRecord: [String: Any]?
    init?(suiteName: String) {}
    func dictionary(forKey key: String) -> [String: Any]? {
        key == "widgetAirQualityObservation" ? Self.widgetRecord : Self.record
    }
}
${provider}
@main struct Check {
    static func main() async {
        let provider = Provider()
        let config = ConfigurationAppIntent()
        let context = Context()
        MemoryDefaults.record = nil
        var entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == nil && entry.status == "Veri yok")
        MemoryDefaults.record = ["stationId": 1, "aqi": 0.0, "location": "İstanbul", "observedAt": Date().timeIntervalSince1970]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == 0 && entry.status == "İyi" && entry.location == "İstanbul")
        let timeline = await provider.timeline(for: config, in: context)
        precondition(timeline.entries.count == 2 && timeline.entries[1].aqi == nil && timeline.entries[1].status == "Veri eski")
        precondition(WidgetStationRefresher.calls == 1)
        if case .after(let reload) = timeline.policy {
            precondition(reload.timeIntervalSinceNow > 29 * 60 && reload.timeIntervalSinceNow <= 30 * 60)
        }
        MemoryDefaults.record = ["stationId": 1, "aqi": 45.0, "location": "Ankara", "observedAt": Date().addingTimeInterval(-4 * 3600).timeIntervalSince1970]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == nil && entry.status == "Veri eski" && entry.observedAt != nil)
        MemoryDefaults.record = ["stationId": 1, "aqi": 45.0, "location": "Ankara"]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == nil && entry.status == "Veri yok")
        MemoryDefaults.record = ["stationId": 1, "aqi": -1.0, "observedAt": Date().timeIntervalSince1970]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == nil && entry.status == "Veri yok")
        let freshTime = Date().addingTimeInterval(-60).timeIntervalSince1970
        MemoryDefaults.record = ["stationId": 1, "aqi": 45.0, "location": "İstanbul", "observedAt": freshTime - 3600]
        MemoryDefaults.widgetRecord = ["stationId": 1, "aqi": 0.0, "location": "İstanbul", "observedAt": freshTime]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == 0 && entry.location == "İstanbul" && entry.observedAt?.timeIntervalSince1970 == freshTime)
        MemoryDefaults.widgetRecord = ["stationId": 2, "aqi": 190.0, "location": "Ankara", "observedAt": freshTime]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == 45 && entry.location == "İstanbul")
        MemoryDefaults.widgetRecord = ["stationId": 1, "aqi": -1.0, "location": "İstanbul", "observedAt": freshTime]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == 45)
        MemoryDefaults.widgetRecord = ["stationId": 1, "aqi": 99.0, "location": "İstanbul", "observedAt": freshTime - 7200]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == 45)
        precondition(WidgetStationRefresher.calls == 1, "Snapshots must not request the network")

        var message: [String: Any] = [
            "aqi": "0", "stationId": "15", "location": " Original ",
            "observedAt": "2026-12-04T20:00:00+0300",
            "latitude": "41.0", "longitude": "29",
        ]
        var stored = AirQualitySnapshot.record(from: message, now: Date(timeIntervalSince1970: 1_796_403_600 + 30))
        precondition(stored?["aqi"] as? Double == 0, "Measured zero was dropped")
        precondition(stored?["stationId"] as? Int == 15, "Station id was dropped")
        precondition(stored?["location"] as? String == "Original", "Station name was not kept with its reading")
        precondition(stored?["observedAt"] as? Double == 1_796_403_600, "Source timestamp was shifted")
        message["observedAt"] = "2026-12-04T17:00:00.000Z"
        stored = AirQualitySnapshot.record(from: message, now: Date(timeIntervalSince1970: 1_796_403_600 + 30))
        precondition(stored?["observedAt"] as? Double == 1_796_403_600, "Fractional UTC timestamp was rejected")
        for rejected in ["2026-12-04T20:00:00", "2026-02-30T10:00:00Z", "2026-12-04T17:06:00Z", "-"] {
            message["observedAt"] = rejected
            precondition(AirQualitySnapshot.record(from: message, now: Date(timeIntervalSince1970: 1_796_403_600)) == nil, "Invalid source time was stored: \\(rejected)")
        }
        message["observedAt"] = "2026-12-04T17:00:00.000Z"
        message["aqi"] = "-"
        precondition(AirQualitySnapshot.record(from: message, now: Date(timeIntervalSince1970: 1_796_403_660)) == nil, "Missing AQI was stored")
        message["aqi"] = true
        precondition(AirQualitySnapshot.record(from: message, now: Date(timeIntervalSince1970: 1_796_403_660)) == nil, "Boolean AQI was stored")

        let recent = Date().addingTimeInterval(-120)
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        basic.timeZone = TimeZone(secondsFromGMT: 0)
        let freshMessage: [String: Any] = [
            "aqi": 83, "stationId": 9, "location": "Kadıköy",
            "observedAt": basic.string(from: recent), "latitude": 40.99, "longitude": 29.03,
        ]
        let freshRecord = AirQualitySnapshot.record(from: freshMessage)!
        let roundTrip = try! JSONSerialization.data(withJSONObject: freshRecord)
        MemoryDefaults.record = try! JSONSerialization.jsonObject(with: roundTrip) as? [String: Any]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == 83 && entry.status == "Orta" && entry.location == "Kadıköy", "Provider dropped a fresh saved station")
        precondition(abs((entry.observedAt?.timeIntervalSince1970 ?? 0) - recent.timeIntervalSince1970) < 1, "Provider changed the source time")
        let staleInstant = Date().addingTimeInterval(-4 * 3600)
        let staleMessage: [String: Any] = [
            "aqi": 83, "stationId": 9, "location": "Kadıköy",
            "observedAt": basic.string(from: staleInstant), "latitude": 40.99, "longitude": 29.03,
        ]
        let staleRecord = AirQualitySnapshot.record(from: staleMessage)!
        let staleData = try! JSONSerialization.data(withJSONObject: staleRecord)
        MemoryDefaults.record = try! JSONSerialization.jsonObject(with: staleData) as? [String: Any]
        entry = await provider.snapshot(for: config, in: context)
        precondition(entry.aqi == nil && entry.status == "Veri eski" && entry.location == "Kadıköy", "Stale saved station was shown as current")
        precondition(abs((entry.observedAt?.timeIntervalSince1970 ?? 0) - staleInstant.timeIntervalSince1970) < 1, "Stale source time was rewritten")
        precondition(WidgetStationRefresher.calls == 1, "Parsing a snapshot must not request the network")
        print("PASS: widget missing/zero/stale/invalid data, source timestamp and scheduled expiry")
        print("PASS: timeline requests independent refresh; snapshots preserve the latest valid matching-station observation")
        print("PASS: provider returns the saved station, including zero and offset timestamps, and hides stale AQI")
    }
}
`;
writeFileSync(join(temp, 'WidgetDataCheck.swift'), swift);
const compile = spawnSync('xcrun', ['swiftc', '-swift-version', '5', '-parse-as-library', '-module-cache-path', join(temp, 'modules'), join(root, 'ios/AeroGuardMobile/Constants/AirQualitySnapshot.swift'), join(temp, 'WidgetDataCheck.swift'), '-o', join(temp, 'check')], { encoding: 'utf8' });
if (compile.status !== 0) {
  process.stderr.write(compile.stderr || compile.error?.message || 'Swift compiler unavailable\n');
  process.exit(1);
}
const check = spawnSync(join(temp, 'check'), [], { encoding: 'utf8' });
process.stdout.write(check.stdout);
process.stderr.write(check.stderr);
if (check.status !== 0) process.exit(check.status ?? 1);
