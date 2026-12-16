import CoreLocation
import Foundation

/// Horario oficial (GTFS) recortado a tus líneas y paradas, en el sentido de cada trayecto.
/// Se regenera con `tools/extract_schedule.py` cuando el CRTM cambie horarios.
final class ScheduleStore {
    static let shared = ScheduleStore()

    private struct File: Decodable {
        struct Dep: Decodable { let line: String; let stop: String; let service: String; let t: Int }
        struct Cal: Decodable { let days: String; let start: String; let end: String }
        struct Exc: Decodable { let add: [String]; let remove: [String] }
        struct Up: Decodable { let name: String; let offset: Int }
        struct RouteStop: Decodable { let name: String; let lat: Double; let lon: Double; let offset: Int }
        struct Route: Decodable { let stops: [RouteStop]; let shape: [[Double]] }
        let departures: [Dep]
        let calendar: [String: Cal]
        let exceptions: [String: Exc]
        let upstream: [String: [Up]]
        let routes: [String: Route]?
    }

    private let file: File?
    private var calendar: Calendar { AppConfig.shared.calendar }

    private init() {
        // Tu horario (generado con tools/extract_schedule.py) o, si no hay, el del ejemplo.
        file = (Bundle.main.url(forResource: "schedule", withExtension: "json")
                ?? Bundle.main.url(forResource: "schedule.example", withExtension: "json"))
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(File.self, from: $0) }
    }

    private func dayKey(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
    }

    private func activeServices(on date: Date) -> Set<String> {
        guard let file else { return [] }
        let key = dayKey(date)
        // GTFS: lunes = índice 0. Calendar: domingo = 1.
        let weekdayIndex = (calendar.component(.weekday, from: date) + 5) % 7
        var active = Set<String>()
        for (id, cal) in file.calendar where cal.start <= key && key <= cal.end {
            let days = Array(cal.days)
            if weekdayIndex < days.count, days[weekdayIndex] == "1" { active.insert(id) }
        }
        for (id, exc) in file.exceptions {
            if exc.add.contains(key) { active.insert(id) }
            if exc.remove.contains(key) { active.remove(id) }
        }
        return active
    }

    /// Horas programadas de hoy para una línea y parada, en orden.
    func scheduledTimes(line: String, stopId: String, on day: Date) -> [Date] {
        guard let file else { return [] }
        let midnight = calendar.startOfDay(for: day)
        let services = activeServices(on: day)
        return file.departures
            .filter { $0.line == line && $0.stop == stopId && services.contains($0.service) }
            .map { midnight.addingTimeInterval(TimeInterval($0.t)) }
            .sorted()
    }

    /// Empareja cada bus en tiempo real con una hora programada distinta, manteniendo el orden
    /// (un bus no adelanta a otro de su línea) y minimizando la desviación total.
    /// Acepta de 12 min de adelanto a 30 min de retraso; quedarse sin pareja penaliza como 30 min.
    /// ¿Tenemos horario oficial para esta línea y parada? (si no, no podemos juzgar si un bus es raro)
    /// Segundos que tarda el bus (según horario) desde su cabecera hasta esta parada.
    /// 0 si la parada es la propia cabecera (p. ej. Moncloa en la vuelta).
    func headOffset(line: String, stopId: String) -> TimeInterval {
        TimeInterval(file?.routes?["\(line)|\(stopId)"]?.stops.first?.offset ?? 0)
    }

    func hasSchedule(line: String, stopId: String) -> Bool {
        file?.departures.contains { $0.line == line && $0.stop == stopId } ?? false
    }

    /// Adelanto máximo que aceptamos como real al emparejar (5 min).
    static let maxEarly: TimeInterval = 5 * 60

    /// `excluding`: salidas que ya han pasado hoy (ver ServedStore); no se emparejan.
    func match(estimated: [Date], line: String, stopId: String, excluding: Set<Date> = []) -> [Date?] {
        guard let first = estimated.first else { return [] }
        let candidates = scheduledTimes(line: line, stopId: stopId, on: first).filter { !excluding.contains($0) }
        func valid(_ e: Date, _ s: Date) -> Bool {
            let d = e.timeIntervalSince(s)
            return d >= -Self.maxEarly && d <= 30 * 60
        }
        let unmatchedCost: Double = 30 * 60
        var memo: [String: (Double, [Date?])] = [:]
        func best(_ i: Int, _ j: Int) -> (Double, [Date?]) {
            if i == estimated.count { return (0, []) }
            let key = "\(i)-\(j)"
            if let hit = memo[key] { return hit }
            let skip = best(i + 1, j)
            var result = (skip.0 + unmatchedCost, [nil] + skip.1)
            if j < candidates.count {
                for k in j..<candidates.count where valid(estimated[i], candidates[k]) {
                    let rest = best(i + 1, k + 1)
                    // Un bus casi nunca va adelantado (y menos saliendo de cabecera): penalizamos
                    // el adelanto para preferir "el anterior con retraso".
                    let d = estimated[i].timeIntervalSince(candidates[k])
                    let cost = (d < 0 ? -d * 3 : d) + rest.0
                    if cost < result.0 { result = (cost, [candidates[k]] + rest.1) }
                }
            }
            memo[key] = result
            return result
        }
        return best(0, 0).1
    }

    /// Hora programada que mejor encaja con una estimación en tiempo real.
    /// Acepta de 12 min de adelanto a 30 min de retraso.
    func scheduledTime(line: String, stopId: String, estimated: Date) -> Date? {
        guard let file else { return nil }
        let midnight = calendar.startOfDay(for: estimated)
        let services = activeServices(on: estimated)
        let candidates = file.departures
            .filter { $0.line == line && $0.stop == stopId && services.contains($0.service) }
            .map { midnight.addingTimeInterval(TimeInterval($0.t)) }
            .filter {
                let delay = estimated.timeIntervalSince($0)
                return delay >= -12 * 60 && delay <= 30 * 60
            }
        return candidates.min { abs(estimated.timeIntervalSince($0)) < abs(estimated.timeIntervalSince($1)) }
    }

    enum Position: Hashable {
        case notStarted
        case near(String)
        case arriving
    }

    /// Estimación de por dónde va el bus: la última parada que ya habría pasado según
    /// los tiempos del horario entre paradas y lo que le falta para llegar a la nuestra.
    func position(line: String, stopId: String, secondsAway: TimeInterval) -> Position? {
        guard let stops = file?.upstream["\(line)|\(stopId)"], !stops.isEmpty else { return nil }
        if secondsAway <= 60 { return .arriving }
        let passed = stops.filter { TimeInterval($0.offset) >= secondsAway }
        guard let last = passed.min(by: { $0.offset < $1.offset }) else { return .notStarted }
        return .near(Self.prettyName(last.name))
    }

    // MARK: - Mapa

    struct RouteStop: Identifiable {
        let id: Int
        let name: String
        let coordinate: CLLocationCoordinate2D
        /// Segundos que tarda el bus (según horario) desde esta parada hasta la nuestra.
        let offset: TimeInterval
    }

    struct Route {
        let stops: [RouteStop]          // en orden; la última es nuestra parada
        let shape: [CLLocationCoordinate2D]
        /// Índice del punto del recorrido más cercano a cada parada.
        let stopShapeIndex: [Int]
    }

    func route(line: String, stopId: String) -> Route? {
        guard let r = file?.routes?["\(line)|\(stopId)"], r.stops.count >= 2 else { return nil }
        let stops = r.stops.enumerated().map {
            RouteStop(id: $0.offset, name: Self.prettyName($0.element.name),
                      coordinate: .init(latitude: $0.element.lat, longitude: $0.element.lon),
                      offset: TimeInterval($0.element.offset))
        }
        let shape = r.shape.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
        var indices: [Int] = []
        var from = 0
        for stop in stops {
            // Avanza siempre hacia delante para no engancharse a un tramo anterior que pase cerca.
            let range = from..<max(from + 1, shape.count)
            let best = range.min { Self.dist(shape[$0], stop.coordinate) < Self.dist(shape[$1], stop.coordinate) } ?? from
            indices.append(best)
            from = best
        }
        return Route(stops: stops, shape: shape.isEmpty ? stops.map(\.coordinate) : shape, stopShapeIndex: indices)
    }

    /// Punto estimado del bus sobre el recorrido, dado lo que le falta para llegar a nuestra parada.
    /// `nil` si todavía no ha salido de cabecera.
    func estimatedCoordinate(on route: Route, secondsAway: TimeInterval) -> CLLocationCoordinate2D? {
        let stops = route.stops
        guard let first = stops.first, let last = stops.last else { return nil }
        if secondsAway >= first.offset { return nil }
        if secondsAway <= 0 { return last.coordinate }
        // Tramo entre la última parada pasada (A) y la siguiente (B).
        guard let bIndex = stops.firstIndex(where: { $0.offset < secondsAway }), bIndex > 0 else { return last.coordinate }
        let a = stops[bIndex - 1], b = stops[bIndex]
        let span = max(a.offset - b.offset, 1)
        let fraction = min(max((a.offset - secondsAway) / span, 0), 1)
        let ia = route.stopShapeIndex[bIndex - 1], ib = route.stopShapeIndex[bIndex]
        guard ib > ia else {
            return CLLocationCoordinate2D(latitude: a.coordinate.latitude + (b.coordinate.latitude - a.coordinate.latitude) * fraction,
                                          longitude: a.coordinate.longitude + (b.coordinate.longitude - a.coordinate.longitude) * fraction)
        }
        let segment = Array(route.shape[ia...ib])
        var lengths: [Double] = [0]
        for k in 1..<segment.count { lengths.append(lengths[k - 1] + Self.dist(segment[k - 1], segment[k]).squareRoot()) }
        let target = lengths.last! * fraction
        guard let k = lengths.firstIndex(where: { $0 >= target }), k > 0 else { return segment.first }
        let t = (target - lengths[k - 1]) / max(lengths[k] - lengths[k - 1], .ulpOfOne)
        let p = segment[k - 1], q = segment[k]
        return CLLocationCoordinate2D(latitude: p.latitude + (q.latitude - p.latitude) * t,
                                      longitude: p.longitude + (q.longitude - p.longitude) * t)
    }

    private static func dist(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dLat = a.latitude - b.latitude, dLon = (a.longitude - b.longitude) * 0.76
        return dLat * dLat + dLon * dLon
    }

    /// "CTRA.POZUELO-CIUDAD DEPORTIVA" → "Ciudad Deportiva"
    static func prettyName(_ raw: String) -> String {
        let part = raw.split(separator: "-", maxSplits: 1).last.map(String.init) ?? raw
        return part.trimmingCharacters(in: .whitespaces)
            .lowercased(with: Locale(identifier: "es_ES"))
            .capitalized(with: Locale(identifier: "es_ES"))
            .replacingOccurrences(of: " De ", with: " de ")
            .replacingOccurrences(of: " Del ", with: " del ")
            .replacingOccurrences(of: " La ", with: " la ")
            .replacingOccurrences(of: " Los ", with: " los ")
    }
}
