import Foundation

/// Recuerda, durante el día, qué salidas programadas ya han tenido su bus.
///
/// Cada vez que un bus en tiempo real se empareja con una hora programada, se apunta
/// "esta salida la cubre un bus que pasa a tal hora". Cuando esa hora ya ha pasado, la
/// salida queda servida y ningún otro bus puede emparejarse con ella. Así un bus fuera
/// de servicio que aparece más tarde (p. ej. un 655 a las 7:55 cuando el de las 7:36 ya
/// pasó) no se toma por "el de las 7:36 con 19 min de retraso": se queda sin pareja y
/// sale como dudoso.
///
/// Se guarda en el App Group para que la app y el widget compartan lo que han visto.
final class ServedStore {
    static let shared = ServedStore()

    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Margen tras la hora estimada para darla por pasada.
    private let passedMargin: TimeInterval = 90

    private init() {
        let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String
        defaults = group.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    private func key(_ day: Date) -> String {
        let c = AppConfig.shared.calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "served-%04d%02d%02d", c.year!, c.month!, c.day!)
    }

    private func slotKey(line: String, stopId: String, scheduled: Date) -> String {
        "\(line)|\(stopId)|\(Int(scheduled.timeIntervalSince1970))"
    }

    /// slot -> última hora estimada vista para el bus que lo cubre (epoch).
    private func claims(on day: Date) -> [String: Double] {
        defaults.dictionary(forKey: key(day)) as? [String: Double] ?? [:]
    }

    /// Salidas programadas de esta línea y parada que ya han pasado hoy.
    func served(line: String, stopId: String, now: Date) -> Set<Date> {
        lock.lock(); defer { lock.unlock() }
        let prefix = "\(line)|\(stopId)|"
        var result = Set<Date>()
        for (slot, estimated) in claims(on: now) where slot.hasPrefix(prefix) {
            guard estimated < now.timeIntervalSince1970 - passedMargin,
                  let epoch = Double(slot.dropFirst(prefix.count)) else { continue }
            result.insert(Date(timeIntervalSince1970: epoch))
        }
        return result
    }

    /// Apunta que estos buses cubren estas salidas programadas.
    func record(line: String, stopId: String, pairs: [(estimated: Date, scheduled: Date)], now: Date) {
        guard !pairs.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var c = claims(on: now)
        for p in pairs {
            let slot = slotKey(line: line, stopId: stopId, scheduled: p.scheduled)
            // Una salida ya servida no se reasigna.
            if let old = c[slot], old < now.timeIntervalSince1970 - passedMargin { continue }
            c[slot] = p.estimated.timeIntervalSince1970
        }
        defaults.set(c, forKey: key(now))
        // Limpia días anteriores.
        let today = key(now)
        for k in defaults.dictionaryRepresentation().keys where k.hasPrefix("served-") && k != today {
            defaults.removeObject(forKey: k)
        }
    }
}
