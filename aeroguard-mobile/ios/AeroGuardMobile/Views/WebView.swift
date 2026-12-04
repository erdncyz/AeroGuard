import CoreLocation
import SwiftUI
import WebKit
import WidgetKit

struct WebView: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences

        // Keep concurrent geolocation requests separate and honor their timeouts.
        // Also publish the primary station feed for sites that do not yet post airQualityData.
        // The current website build is one of those sites. Search and nearby feeds are not primary.
        let scriptSource = """
            (() => {
                const pending = new Map();
                let nextId = 0;
                let expectPrimaryStation = false;
                const originalFetch = typeof window.fetch === 'function' ? window.fetch.bind(window) : null;

                const finite = (value) => {
                    if (typeof value === 'number') return Number.isFinite(value) ? value : null;
                    if (typeof value !== 'string') return null;
                    const trimmed = value.trim();
                    if (!/^[+-]?(?:[0-9]+(?:[.][0-9]*)?|[.][0-9]+)(?:[eE][+-]?[0-9]+)?$/.test(trimmed)) return null;
                    const number = Number(trimmed);
                    return Number.isFinite(number) ? number : null;
                };
                const positiveId = (value) => {
                    const number = finite(value);
                    return number !== null && number > 0 && number < Number.MAX_SAFE_INTEGER && Math.round(number) === number
                        ? number : null;
                };
                const validOffset = (value) => {
                    if (typeof value !== 'string') return null;
                    const match = value.match(/^([+-])([0-9]{2}):?([0-9]{2})$/);
                    if (!match) return null;
                    const hours = Number(match[2]);
                    const minutes = Number(match[3]);
                    if (hours > 14 || minutes >= 60 || (hours === 14 && minutes !== 0)) return null;
                    return match[1] + match[2] + ':' + match[3];
                };
                const sourceTimestamp = (time) => {
                    if (!time || typeof time !== 'object') return null;
                    const offset = validOffset(time.tz);
                    const local = typeof time.s === 'string' ? time.s.replace(' ', 'T') : '';
                    const timestamp = typeof time.iso === 'string' && /(?:Z|[+-][0-9]{2}:?[0-9]{2})$/i.test(time.iso)
                        ? time.iso : (offset && /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}/.test(local) ? local + offset : '');
                    const match = timestamp.match(/^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:[.][0-9]+)?)?(Z|[+-][0-9]{2}:?[0-9]{2})$/i);
                    if (!match) return null;
                    const year = Number(match[1]);
                    const month = Number(match[2]);
                    const day = Number(match[3]);
                    const hour = Number(match[4]);
                    const minute = Number(match[5]);
                    const second = match[6] === undefined ? 0 : Number(match[6]);
                    const probe = new Date(Date.UTC(year, month - 1, day));
                    if (probe.getUTCFullYear() !== year || probe.getUTCMonth() !== month - 1 || probe.getUTCDate() !== day) return null;
                    if (hour > 23 || minute > 59 || second > 59) return null;
                    const instant = Date.parse(timestamp);
                    if (!Number.isFinite(instant) || instant > Date.now() + 5 * 60 * 1000) return null;
                    return timestamp;
                };
                const publishPrimary = async (response, url) => {
                    if (window.__aeroGuardOfficialBridge || !expectPrimaryStation) return;
                    if (!/[/]feed[/](?:here[/]|geo:|@[0-9]+[/])/.test(url)) return;
                    let body;
                    try { body = await response.clone().json(); } catch (error) { return; }
                    if (!body || body.status !== 'ok' || !body.data || typeof body.data !== 'object') return;
                    const station = body.data;
                    const city = station.city || {};
                    const geo = city.geo || [];
                    const aqi = finite(station.aqi);
                    const stationId = positiveId(station.idx);
                    const latitude = finite(geo[0]);
                    const longitude = finite(geo[1]);
                    const location = typeof city.name === 'string' ? city.name.trim() : '';
                    const observedAt = sourceTimestamp(station.time);
                    if (aqi === null || aqi < 0 || aqi > 10000 || stationId === null || !location ||
                        latitude === null || longitude === null || Math.abs(latitude) > 90 || Math.abs(longitude) > 180 ||
                        !observedAt) return;
                    const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.airQualityData;
                    if (!handler || typeof handler.postMessage !== 'function') return;
                    expectPrimaryStation = false;
                    handler.postMessage({aqi: aqi, stationId: stationId, location: location, observedAt: observedAt, latitude: latitude, longitude: longitude});
                };
                if (originalFetch) {
                    window.fetch = async function(input, init) {
                        const response = await originalFetch(input, init);
                        try {
                            const url = typeof input === 'string' ? input : (input && input.url) || '';
                            await publishPrimary(response, String(url));
                        } catch (error) {}
                        return response;
                    };
                }

                window.aeroGuardLocationResult = (ids, position, failure) => {
                    ids.forEach(id => {
                        const request = pending.get(id);
                        if (!request) return;
                        pending.delete(id);
                        clearTimeout(request.timer);
                        if (!window.__aeroGuardOfficialBridge) expectPrimaryStation = true;
                        if (failure) {
                            if (request.error) request.error(failure);
                        } else {
                            request.success(position);
                        }
                    });
                };
                navigator.geolocation.getCurrentPosition = (success, error, options = {}) => {
                    if (typeof success !== 'function') throw new TypeError('Success callback required');
                    const id = String(++nextId);
                    const request = {success, error, timer: null};
                    pending.set(id, request);
                    const timeout = options.timeout === undefined ? Infinity : Math.max(0, Number(options.timeout));
                    if (Number.isFinite(timeout)) {
                        request.timer = setTimeout(() => {
                            if (!pending.delete(id)) return;
                            window.webkit.messageHandlers.locationHandler.postMessage({requestId: id, cancel: true});
                            if (error) error({code: 3, message: 'Location request timed out'});
                        }, timeout);
                    }
                    window.webkit.messageHandlers.locationHandler.postMessage({requestId: id});
                };
            })();
            """
        let userScript = WKUserScript(
            source: scriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        configuration.userContentController.addUserScript(userScript)
        configuration.userContentController.add(context.coordinator, name: "locationHandler")
        configuration.userContentController.add(context.coordinator, name: "airQualityData")

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.scrollView.bounces = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        // Pull to refresh
        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(
            context.coordinator, action: #selector(Coordinator.refreshWebView(_:)),
            for: .valueChanged)
        webView.scrollView.addSubview(refreshControl)

        context.coordinator.webView = webView

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if webView.url == nil {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            webView.load(request)
        }
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler,
        CLLocationManagerDelegate
    {
        var parent: WebView
        let locationManager = CLLocationManager()
        weak var webView: WKWebView?
        private var pendingLocationRequests = Set<String>()

        init(_ parent: WebView) {
            self.parent = parent
            super.init()
            setupLocationManager()
        }

        func setupLocationManager() {
            locationManager.delegate = self
            locationManager.desiredAccuracy = kCLLocationAccuracyBest
        }

        @objc func refreshWebView(_ sender: UIRefreshControl) {
            webView?.reload()
            sender.endRefreshing()
        }

        // MARK: - WKScriptMessageHandler
        func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame,
                origin.protocol == "https",
                origin.host == AppConfig.webAppURL.host,
                (origin.port == 0 || origin.port == 443)
            else { return }

            if message.name == "locationHandler" {
                guard let body = message.body as? [String: Any],
                    let requestId = body["requestId"] as? String
                else { return }
                if body["cancel"] as? Bool == true {
                    pendingLocationRequests.remove(requestId)
                    return
                }
                pendingLocationRequests.insert(requestId)
                switch locationManager.authorizationStatus {
                case .notDetermined:
                    locationManager.requestWhenInUseAuthorization()
                case .authorizedWhenInUse, .authorizedAlways:
                    if pendingLocationRequests.count == 1 { locationManager.requestLocation() }
                default:
                    completeLocationRequests(error: ["code": 1, "message": "Permission denied"])
                }
            } else if message.name == "airQualityData" {
                saveAirQuality(message.body)
            }
        }

        private func saveAirQuality(_ body: Any) {
            guard let body = body as? [String: Any],
                let record = AirQualitySnapshot.record(from: body),
                let stationName = record["location"] as? String,
                let aqi = record["aqi"] as? Double,
                let defaults = UserDefaults(suiteName: AppConfig.appGroupId)
            else { return }

            // One record prevents a station name and an AQI from different observations mixing.
            if let previous = defaults.dictionary(forKey: "currentAirQualityObservation"),
                NSDictionary(dictionary: previous).isEqual(to: record)
            { return }
            defaults.set(record, forKey: "currentAirQualityObservation")
            defaults.set(stationName, forKey: "currentLocation")
            // The widget extension reads this suite from another process. Flush before reload
            // or WidgetKit can snapshot the previous empty value and keep it.
            defaults.synchronize()
            AnalyticsManager.shared.trackAQIUpdated(aqi: Int(aqi.rounded()), city: stationName)
            AnalyticsManager.shared.trackCityUpdated(city: stationName, source: "station")
            NotificationCenter.default.post(name: .aeroGuardCityUpdated, object: nil)
            WidgetCenter.shared.reloadTimelines(ofKind: "AeroGuardWidget")
        }

        // MARK: - CLLocationManagerDelegate
        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            let status = manager.authorizationStatus
            AnalyticsManager.shared.trackLocationPermission(status: status)
            guard !pendingLocationRequests.isEmpty else { return }
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                manager.requestLocation()
            } else if status == .denied || status == .restricted {
                completeLocationRequests(error: ["code": 1, "message": "Permission denied"])
            }
        }

        func locationManager(
            _ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]
        ) {
            guard let location = locations.last,
                CLLocationCoordinate2DIsValid(location.coordinate),
                location.horizontalAccuracy.isFinite, location.horizontalAccuracy >= 0,
                location.timestamp.timeIntervalSinceNow >= -120,
                location.timestamp.timeIntervalSinceNow <= 5
            else {
                completeLocationRequests(error: ["code": 2, "message": "No recent valid location fix"])
                return
            }
            completeLocationRequests(position: [
                "coords": [
                    "latitude": location.coordinate.latitude,
                    "longitude": location.coordinate.longitude,
                    "accuracy": location.horizontalAccuracy,
                    "altitude": NSNull(),
                    "altitudeAccuracy": NSNull(),
                    "heading": NSNull(),
                    "speed": NSNull(),
                ],
                "timestamp": location.timestamp.timeIntervalSince1970 * 1000,
            ])
        }

        func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
            completeLocationRequests(error: ["code": 2, "message": "Position unavailable"])
        }

        private func completeLocationRequests(
            position: [String: Any]? = nil, error: [String: Any]? = nil
        ) {
            guard !pendingLocationRequests.isEmpty else { return }
            let arguments: [Any] = [Array(pendingLocationRequests), position as Any? ?? NSNull(), error as Any? ?? NSNull()]
            pendingLocationRequests.removeAll()
            guard let data = try? JSONSerialization.data(withJSONObject: arguments),
                let json = String(data: data, encoding: .utf8)
            else { return }
            evaluateJS("if(window.aeroGuardLocationResult) window.aeroGuardLocationResult(...\(json))")
        }

        private func evaluateJS(_ js: String) {
            DispatchQueue.main.async {
                self.webView?.evaluateJavaScript(js, completionHandler: nil)
            }
        }

        // MARK: - WKNavigationDelegate
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!)
        {
            pendingLocationRequests.removeAll()
            DispatchQueue.main.async {
                self.parent.isLoading = true
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                webView.evaluateJavaScript("window.dispatchEvent(new Event('airQualityBridgeReady'))", completionHandler: nil)
            }
        }

        func webView(
            _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
        ) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
            print("Failed to load: \(error.localizedDescription)")
        }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
            print("Failed to load: \(error.localizedDescription)")
        }

        func webView(
            _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }
    }
}

struct WebView_Previews: PreviewProvider {
    static var previews: some View {
        WebView(url: URL(string: "https://www.google.com")!, isLoading: .constant(false))
    }
}
