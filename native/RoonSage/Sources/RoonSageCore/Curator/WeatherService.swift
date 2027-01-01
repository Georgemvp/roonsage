import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// Open-Meteo weather forecast client (no API key, 30-min cache).
/// Port of `mediasage-roon/backend/weather.py`.
public actor WeatherService {

    public static let shared = WeatherService()
    private static let cacheTTL: TimeInterval = 1800

    public struct Summary: Sendable, Codable, Equatable {
        public let temp: Int?
        public let rainMm: Double
        public let windKmh: Int?
        public let cloud: Int?
        public let en: String
        public let nl: String

        enum CodingKeys: String, CodingKey {
            case temp, cloud, en, nl
            case rainMm = "rain_mm"
            case windKmh = "wind_kmh"
        }
    }

    private struct HourlyPayload: Sendable {
        let times: [String]
        let temps: [Double?]
        let rains: [Double?]
        let winds: [Double?]
        let clouds: [Double?]
        let codes: [Int?]
    }

    private var cached: (at: Date, key: String, payload: HourlyPayload)?

    /// A failed answer (offline Mac, server down) is remembered for a while: without it every mix waited for the
    /// full timeout again before it could start.
    static let failureTTL: TimeInterval = 600
    private var failedAt: (at: Date, key: String)?
    private let fetcher: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?
    private let fixedLocation: (Double, Double)?
    private(set) var networkCalls = 0

    public init() { fetcher = nil; fixedLocation = nil }

    /// For tests: no real network and no stored location.
    init(location: (Double, Double), fetcher: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.fetcher = fetcher
        self.fixedLocation = location
    }

    public static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: "weather_enabled") == nil {
            return UserDefaults.standard.object(forKey: "weather_lat") != nil
                && UserDefaults.standard.object(forKey: "weather_lon") != nil
        }
        return UserDefaults.standard.bool(forKey: "weather_enabled")
    }

    public static var latitude: Double {
        UserDefaults.standard.double(forKey: "weather_lat")
    }

    public static var longitude: Double {
        UserDefaults.standard.double(forKey: "weather_lon")
    }

    public static func describeCode(_ code: Int) -> (en: String, nl: String) {
        switch code {
        case 0: return ("clear sky", "zonnig")
        case 1, 2: return ("partly cloudy", "half bewolkt")
        case 3: return ("overcast", "bewolkt")
        case 45, 48: return ("foggy", "mistig")
        case 51, 53, 55, 56, 57: return ("drizzle", "motregen")
        case 61, 63, 80, 81: return ("rain", "regen")
        case 65, 82: return ("heavy rain", "zware regen")
        case 66, 67: return ("freezing rain", "ijzel")
        case 71, 73, 75, 77, 85, 86: return ("snow", "sneeuw")
        case 95, 96, 99: return ("thunderstorms", "onweer")
        default: return ("mixed weather", "wisselvallig")
        }
    }

    public func forNow() async -> (promptLine: String, summary: Summary?) {
        let tz = TimeZone.current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let now = Date()
        let start = cal.component(.hour, from: now)
        let end = min(24, start + 6)
        return await forMoment(day: DutchSeasons.DayDate(from: now, timeZone: tz),
                               startHour: start, endHour: end, label: "the next few hours")
    }

    public func forMoment(
        day: DutchSeasons.DayDate, startHour: Int, endHour: Int, label: String
    ) async -> (promptLine: String, summary: Summary?) {
        guard (fixedLocation != nil || Self.isEnabled), let payload = await fetchHourly() else { return ("", nil) }
        guard let w = Self.summarize(payload: payload, day: day, startHour: startHour, endHour: endHour) else {
            return ("", nil)
        }
        var bits = [w.en]
        if let t = w.temp { bits.append("\(t)°C") }
        if w.rainMm >= 1.0 { bits.append("\(w.rainMm) mm rain") }
        if let wind = w.windKmh, wind >= 30 { bits.append(wind < 50 ? "windy" : "stormy") }
        let line = "Weather forecast for \(label): \(bits.joined(separator: ", ")). " +
                   "Let it colour the mood a little (e.g. cosy for rain and cold, brighter for sun) where it fits the request."
        return (line, w)
    }

    private func fetchHourly() async -> HourlyPayload? {
        let lat = fixedLocation?.0 ?? Self.latitude
        let lon = fixedLocation?.1 ?? Self.longitude
        guard !(lat == 0 && lon == 0) else { return nil }
        let key = "\(lat)|\(lon)"
        if let cached, cached.key == key, Date().timeIntervalSince(cached.at) < Self.cacheTTL {
            return cached.payload
        }
        if let failedAt, failedAt.key == key, Date().timeIntervalSince(failedAt.at) < Self.failureTTL { return nil }
        let tzID = TimeZone.current.identifier.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "auto"
        guard let url = URL(string:
            "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)" +
            "&hourly=temperature_2m,precipitation,weather_code,cloud_cover,wind_speed_10m" +
            "&timezone=\(tzID)&forecast_days=8"
        ) else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        networkCalls += 1
        let fetched: (Data, URLResponse)? = fetcher != nil ? try? await fetcher!(req) : try? await URLSession.shared.data(for: req)
        guard let (data, response) = fetched,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let h = json["hourly"] as? [String: Any],
              let times = h["time"] as? [String] else {
            failedAt = (Date(), key)
            return nil
        }

        func doubles(_ k: String) -> [Double?] {
            ((h[k] as? [Any]) ?? []).map { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
        }
        func ints(_ k: String) -> [Int?] {
            ((h[k] as? [Any]) ?? []).map { ($0 as? Int) ?? ($0 as? Double).map(Int.init) }
        }

        let payload = HourlyPayload(
            times: times,
            temps: doubles("temperature_2m"),
            rains: doubles("precipitation"),
            winds: doubles("wind_speed_10m"),
            clouds: doubles("cloud_cover"),
            codes: ints("weather_code")
        )
        cached = (Date(), key, payload)
        failedAt = nil
        return payload
    }

    private static func summarize(
        payload: HourlyPayload, day: DutchSeasons.DayDate, startHour: Int, endHour: Int
    ) -> Summary? {
        let prefix = day.isoString
        var indices: [Int] = []
        for (i, t) in payload.times.enumerated() where t.hasPrefix(prefix) && t.count >= 13 {
            let hrStart = t.index(t.startIndex, offsetBy: 11)
            let hrEnd = t.index(t.startIndex, offsetBy: 13)
            if let h = Int(t[hrStart..<hrEnd]), h >= startHour, h < endHour {
                indices.append(i)
            }
        }
        guard !indices.isEmpty else { return nil }

        let temps = indices.compactMap { $0 < payload.temps.count ? payload.temps[$0] : nil }
        let rains = indices.compactMap { $0 < payload.rains.count ? payload.rains[$0] : nil }
        let winds = indices.compactMap { $0 < payload.winds.count ? payload.winds[$0] : nil }
        let clouds = indices.compactMap { $0 < payload.clouds.count ? payload.clouds[$0] : nil }
        let codes = indices.compactMap { $0 < payload.codes.count ? payload.codes[$0] : nil }

        var code = codes.max() ?? 0
        let wetCount = codes.filter { $0 >= 51 }.count
        if !codes.isEmpty && wetCount < (codes.count / 3 + (codes.count % 3 == 0 ? 0 : 1)) {
            code = codes.filter { $0 < 51 }.max() ?? code
        }
        let (en, nl) = describeCode(code)
        let avgTemp = temps.isEmpty ? nil : Int((temps.reduce(0, +) / Double(temps.count)).rounded())
        let sumRain = ((rains.reduce(0, +)) * 10.0).rounded() / 10.0
        let maxWind = winds.max().map { Int($0.rounded()) }
        let avgCloud = clouds.isEmpty ? nil : Int((clouds.reduce(0, +) / Double(clouds.count)).rounded())
        return Summary(temp: avgTemp, rainMm: sumRain, windKmh: maxWind, cloud: avgCloud, en: en, nl: nl)
    }
}
