import Foundation

struct Departure: Hashable, Identifiable {
    let line: String
    var time: Date
    /// El bus aún no ha tenido que salir de cabecera: `time` es la hora del horario,
    /// porque antes de salir la estimación de Google no es fiable (suele arrastrar retrasos).
    var atHead = false
    /// Google da segundos sueltos cuando la hora viene de tiempo real; el horario va en minuto redondo.
    let isLive: Bool
    /// Hora del horario oficial con la que casa este bus (si la encontramos).
    var scheduled: Date? = nil
    /// Su hora estimada se va corriendo con el reloj de una consulta a otra: no se acerca.
    var stalled = false
    var stopId: String = ""
    var id: String { "\(line)-\(Int(time.timeIntervalSince1970))" }

    /// Positivo = retraso, negativo = adelanto. Redondeado como Maps.
    /// Tiempo real que no cuadra con el horario: sin hora programada cerca, con un adelanto
    /// de más de 3 min o con un retraso de más de 12. Suele ser un bus fuera de servicio o un
    /// "bus fantasma" (una expedición que no sale y cuya estimación Google va arrastrando).
    var isDoubtful: Bool {
        guard isLive, !atHead else { return false }
        if stalled { return true }
        guard ScheduleStore.shared.hasSchedule(line: line, stopId: stopId) else { return false }
        guard let delay = delayMinutes else { return true }
        return delay < -3 || delay > Self.maxTrustedDelay
    }

    /// Retrasos de 10 min son normales en hora punta; a partir de aquí ya no nos fiamos.
    static let maxTrustedDelay = 12

    var delayMinutes: Int? {
        guard isLive, let scheduled else { return nil }
        return Int((time.timeIntervalSince(scheduled) / 60).rounded())
    }

    func position(at now: Date) -> ScheduleStore.Position? {
        ScheduleStore.shared.position(line: line, stopId: stopId, secondsAway: time.timeIntervalSince(now))
    }

    /// Como Google Maps: redondea hacia arriba (le quedan 40 s → "1 min") y solo dice "ya" en los últimos 30 s.
    func minutes(from now: Date) -> Int {
        let seconds = time.timeIntervalSince(now)
        guard seconds > 30 else { return 0 }
        return Int((seconds / 60).rounded(.up))
    }
}

struct LineDepartures: Hashable, Identifiable {
    let line: String
    let departures: [Departure]
    var id: String { line }

    func upcoming(at now: Date) -> [Departure] {
        departures.filter { $0.time > now.addingTimeInterval(-30) }
    }
}

struct StopDepartures: Hashable, Identifiable {
    let stop: Stop
    let lines: [LineDepartures]
    var id: String { stop.id }

    /// Todas las salidas de la parada ordenadas por hora.
    func upcoming(at now: Date) -> [Departure] {
        lines.flatMap { $0.upcoming(at: now) }.sorted { $0.time < $1.time }
    }
}

enum BusServiceError: Error {
    case missingKey
    case api(String)
}

struct BusService {
    /// Salidas que queremos por línea y parada.
    static let wantedPerLine = 2

    private var apiKey: String? {
        let key = Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String
        guard let key, !key.isEmpty, !key.hasPrefix("$(") else { return nil }
        return key
    }

    func fetchAll(trip: Trip, now: Date = .now) async throws -> [StopDepartures] {
        try await withThrowingTaskGroup(of: StopDepartures.self) { group in
            for stop in trip.stops {
                group.addTask { try await fetch(stop: stop, destination: trip.destination, now: now, maxCalls: trip.maxCallsPerStop) }
            }
            var result: [StopDepartures] = []
            for try await item in group { result.append(item) }
            return trip.stops.compactMap { s in result.first { $0.stop == s } }
        }
    }

    /// Google devuelve solo 5–6 rutas por consulta, así que se avanza la hora de salida
    /// hasta tener `wantedPerLine` buses de cada línea (o agotar `maxCalls`).
    func fetch(stop: Stop, destination: Coordinate, now: Date, maxCalls: Int) async throws -> StopDepartures {
        var byLine: [String: [Departure]] = [:]
        var seen = Set<String>()
        var cursor = now

        for _ in 0..<maxCalls {
            let result = try await query(stop: stop, destination: destination, departingAt: cursor)
            for dep in result.departures where dep.time > now.addingTimeInterval(-60) {
                // El mismo bus puede volver con unos segundos de diferencia entre consultas.
                let duplicate = byLine[dep.line]?.contains { abs($0.time.timeIntervalSince(dep.time)) < 120 } ?? false
                if !duplicate, seen.insert(dep.id).inserted { byLine[dep.line, default: []].append(dep) }
            }
            let complete = stop.lines.allSatisfy { (byLine[$0]?.count ?? 0) >= Self.wantedPerLine }
            if complete { break }
            // Google oculta buses "peores" (p. ej. una línea que sale 4 min después de otra más rápida).
            // Por eso la siguiente consulta empieza justo después del primer bus que sale de la parada.
            let next = (result.earliestAtStop ?? cursor.addingTimeInterval(9 * 60)).addingTimeInterval(60)
            cursor = max(next, cursor.addingTimeInterval(60))
        }

        let lines = stop.lines.map { line in
            var deps = (byLine[line] ?? []).sorted { $0.time < $1.time }
            let live = deps.indices.filter { deps[$0].isLive }
            let served = ServedStore.shared.served(line: line, stopId: stop.id, now: now)
            let matched = ScheduleStore.shared.match(estimated: live.map { deps[$0].time }, line: line,
                                                     stopId: stop.id, excluding: served)
            for (idx, sched) in zip(live, matched) { deps[idx].scheduled = sched }
            ServedStore.shared.record(line: line, stopId: stop.id,
                                      pairs: zip(live, matched).compactMap { idx, s in s.map { (deps[idx].time, $0) } },
                                      now: now)
            let headOffset = ScheduleStore.shared.headOffset(line: line, stopId: stop.id)
            // Buses cuya hora se corre con el reloj de una consulta a otra (posibles fantasmas).
            let stalled = TrackStore.shared.check(line: line, stopId: stop.id, estimated: live.map { deps[$0].time },
                                                  headOffset: headOffset, now: now)
            for (idx, flag) in zip(live, stalled) { deps[idx].stalled = flag }
            // Si según el horario aún no ha salido de cabecera, nos quedamos con la hora programada.
            for idx in live {
                guard let scheduled = deps[idx].scheduled,
                      now < scheduled.addingTimeInterval(-headOffset) else { continue }
                deps[idx].time = scheduled
                deps[idx].atHead = true
            }
            deps.sort { $0.time < $1.time }
            return LineDepartures(line: line, departures: deps)
        }
        return StopDepartures(stop: stop, lines: lines)
    }

    private struct QueryResult {
        var departures: [Departure]
        /// Primera salida (de cualquier línea) desde nuestra parada.
        var earliestAtStop: Date?
    }

    private func query(stop: Stop, destination: Coordinate, departingAt date: Date) async throws -> QueryResult {
        guard let apiKey else { throw BusServiceError.missingKey }

        var request = URLRequest(url: URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue("routes.legs.steps.transitDetails", forHTTPHeaderField: "X-Goog-FieldMask")

        let body: [String: Any] = [
            "origin": ["location": ["latLng": ["latitude": stop.lat, "longitude": stop.lon]]],
            "destination": ["location": ["latLng": ["latitude": destination.lat, "longitude": destination.lon]]],
            "travelMode": "TRANSIT",
            "computeAlternativeRoutes": true,
            "departureTime": ISO8601DateFormatter().string(from: date),
            "transitPreferences": ["allowedTravelModes": ["BUS"]],
            "languageCode": "es",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(RoutesResponse.self, from: data)
        if let error = decoded.error { throw BusServiceError.api(error.message ?? error.status ?? "error") }

        let parser = ISO8601DateFormatter()
        var result = QueryResult(departures: [], earliestAtStop: nil)
        for route in decoded.routes ?? [] {
            // Solo el primer tramo en bus de cada ruta: es el que sale desde (o cerca de) la parada.
            let firstTransit = route.legs?.flatMap { $0.steps ?? [] }.first { $0.transitDetails != nil }
            guard let t = firstTransit?.transitDetails,
                  let raw = t.stopDetails?.departureTime,
                  let time = parser.date(from: raw)
            else { continue }

            guard stop.matches(googleName: t.stopDetails?.departureStop?.name) else { continue }
            result.earliestAtStop = min(result.earliestAtStop ?? time, time)
            guard let line = t.transitLine?.nameShort, stop.lines.contains(line) else { continue }
            result.departures.append(Departure(
                line: line, time: time,
                isLive: Calendar.current.component(.second, from: time) != 0,
                stopId: stop.id
            ))
        }
        return result
    }
}

// MARK: - Routes API response (solo lo que usamos)

private struct RoutesResponse: Decodable {
    struct APIError: Decodable { let status: String?; let message: String? }
    struct Route: Decodable { let legs: [Leg]? }
    struct Leg: Decodable { let steps: [Step]? }
    struct Step: Decodable { let transitDetails: TransitDetails? }
    struct TransitDetails: Decodable {
        let stopDetails: StopDetails?
        let transitLine: TransitLine?
    }
    struct StopDetails: Decodable {
        let departureStop: NamedStop?
        let departureTime: String?
    }
    struct NamedStop: Decodable { let name: String? }
    struct TransitLine: Decodable { let nameShort: String? }

    let routes: [Route]?
    let error: APIError?
}
