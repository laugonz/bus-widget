import Foundation

/// Configuración del usuario: trayectos, paradas, líneas y franjas horarias.
///
/// Se lee de `Config/routes.json` (tuyo, fuera de git). Si no existe, se usa
/// `Config/routes.example.json`. Ver README para el formato.
struct AppConfig: Decodable {
    let timeZone: String
    let trips: [Trip]

    static let shared: AppConfig = {
        for name in ["routes", "routes.example"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "json"),
               let data = try? Data(contentsOf: url) {
                do {
                    return try JSONDecoder().decode(AppConfig.self, from: data)
                } catch {
                    fatalError("\(name).json no es válido: \(error)")
                }
            }
        }
        fatalError("Falta Config/routes.json (copia routes.example.json)")
    }()

    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: timeZone) ?? .current
        return c
    }
}

struct Coordinate: Decodable, Hashable {
    let lat: Double
    let lon: Double
}

struct Stop: Decodable, Hashable, Identifiable {
    /// Identificador corto y estable (lo usa el horario: `línea|id`).
    let id: String
    /// Nombre corto para el widget.
    let shortName: String
    /// Nombre oficial de la parada (como en el GTFS o en Google Maps).
    let name: String
    /// `stop_id` de la parada en el GTFS de tu operador (para el horario y los retrasos).
    let gtfsStopId: String?
    let lat: Double
    let lon: Double
    /// Líneas que te interesan en esta parada, en el orden en que quieres verlas.
    let lines: [String]

    static func == (a: Stop, b: Stop) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Compara nombres de parada ignorando mayúsculas, tildes, espacios y puntuación
    /// ("INTERCAMBIADOR DE PLAZA CASTILLA" == "Intercambiador De Plaza Castilla").
    func matches(googleName: String?) -> Bool {
        guard let googleName else { return false }
        return Self.normalize(googleName) == Self.normalize(name)
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES"))
            .filter { $0.isLetter || $0.isNumber }
    }
}

/// Un trayecto con su franja: p. ej. ida por la mañana y vuelta por la tarde.
struct Trip: Decodable, Hashable, Identifiable {
    let id: String
    let title: String
    let shortTitle: String
    /// "HH:mm"
    let start: String
    let end: String
    var weekdaysOnly: Bool = true
    let destination: Coordinate
    let stops: [Stop]
    /// Consultas máximas por parada en cada refresco (cada una avanza en el tiempo buscando buses ocultos).
    var maxCallsPerStop: Int = 3

    enum CodingKeys: String, CodingKey {
        case id, title, shortTitle, start, end, weekdaysOnly, destination, stops, maxCallsPerStop
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        shortTitle = try c.decodeIfPresent(String.self, forKey: .shortTitle) ?? title
        start = try c.decode(String.self, forKey: .start)
        end = try c.decode(String.self, forKey: .end)
        weekdaysOnly = try c.decodeIfPresent(Bool.self, forKey: .weekdaysOnly) ?? true
        destination = try c.decode(Coordinate.self, forKey: .destination)
        stops = try c.decode([Stop].self, forKey: .stops)
        maxCallsPerStop = try c.decodeIfPresent(Int.self, forKey: .maxCallsPerStop) ?? 3
    }

    static func == (a: Trip, b: Trip) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static var all: [Trip] { AppConfig.shared.trips }

    // MARK: - Franjas

    private static func minutes(_ hhmm: String) -> Int {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        return (parts.first ?? 0) * 60 + (parts.count > 1 ? parts[1] : 0)
    }

    var startMinute: Int { Self.minutes(start) }
    var endMinute: Int { Self.minutes(end) }

    private static var calendar: Calendar { AppConfig.shared.calendar }

    private static func minuteOfDay(_ date: Date) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    private func runs(on day: Date) -> Bool {
        guard weekdaysOnly else { return true }
        let wd = Self.calendar.component(.weekday, from: day)
        return wd != 1 && wd != 7
    }

    /// Trayecto activo ahora mismo (dentro de su franja y en día válido).
    static func active(at date: Date) -> Trip? {
        let m = minuteOfDay(date)
        return all.first { $0.runs(on: date) && $0.startMinute <= m && m < $0.endMinute }
    }

    /// Para la app: el activo, si no el próximo de hoy, si no el primero.
    static func preferred(at date: Date) -> Trip {
        if let active = active(at: date) { return active }
        let m = minuteOfDay(date)
        return all.filter { $0.startMinute > m }.min { $0.startMinute < $1.startMinute }
            ?? all.max { $0.endMinute < $1.endMinute && $0.endMinute <= m }
            ?? all[0]
    }

    /// Fin de la franja de este trayecto el día de `date`.
    func end(on date: Date) -> Date {
        Self.calendar.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0, of: date)!
    }

    /// Próximo inicio de franja de cualquier trayecto.
    static func nextStart(after date: Date) -> (Trip, Date) {
        let cal = calendar
        for dayOffset in 0..<8 {
            let day = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: date))!
            let candidates = all
                .filter { $0.runs(on: day) }
                .map { ($0, cal.date(bySettingHour: $0.startMinute / 60, minute: $0.startMinute % 60, second: 0, of: day)!) }
                .filter { $0.1 > date }
                .sorted { $0.1 < $1.1 }
            if let first = candidates.first { return first }
        }
        return (all[0], date.addingTimeInterval(86_400))
    }
}
