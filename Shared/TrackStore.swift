import Foundation

/// Sigue las horas estimadas de Google de una consulta a otra para cazar "buses fantasma".
///
/// Un bus de verdad, aunque vaya tarde, se acerca: a las 8:00 dice "8:12", a las 8:06 "8:13".
/// Un fantasma (una expedición que no sale o con el GPS colgado) no llega nunca: su hora se
/// corre con el reloj ("8:06" → "8:12" → "8:15") y siempre le faltan unos minutos.
///
/// Google no dice qué expedición es cada bus, así que enlazamos cada estimación con una
/// lectura anterior de la misma línea y parada que pueda ser el mismo bus. Si hay varias,
/// nos quedamos con la más benigna: solo marcamos un bus cuando ninguna explicación lo
/// salva.
final class TrackStore {
    static let shared = TrackStore()

    struct Reading: Equatable {
        let seen: TimeInterval
        let estimated: TimeInterval
    }

    /// Lecturas más viejas no cuentan.
    static let window: TimeInterval = 20 * 60
    /// Hace falta este tiempo entre lecturas para juzgar si se acerca.
    static let minGap: TimeInterval = 4 * 60
    /// Minutos que se corre la hora estimada por cada minuto de reloj (1 = no se acerca nada).
    static let maxSlip = 0.7
    /// Corrimiento mínimo, para no marcar por un par de minutos de ruido.
    static let minShift: TimeInterval = 3 * 60

    private let defaults: UserDefaults
    private let lock = NSLock()

    private init() {
        let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String
        defaults = group.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    private let storeKey = "track-readings"

    private func load() -> [String: [[Double]]] {
        defaults.dictionary(forKey: storeKey) as? [String: [[Double]]] ?? [:]
    }

    /// Devuelve, para cada estimación, si el bus "no se acerca", y guarda las lecturas.
    /// `headOffset`: segundos desde cabecera hasta la parada. Si a un bus le falta más que eso,
    /// puede que aún no haya salido, y antes de salir su hora se corre aunque sea un bus real.
    func check(line: String, stopId: String, estimated: [Date], headOffset: TimeInterval, now: Date) -> [Bool] {
        lock.lock(); defer { lock.unlock() }
        let key = "\(line)|\(stopId)"
        var all = load()
        let nowT = now.timeIntervalSince1970
        let previous = (all[key] ?? []).compactMap { $0.count == 2 ? Reading(seen: $0[0], estimated: $0[1]) : nil }
            .filter { nowT - $0.seen <= Self.window }

        let result = estimated.map { Self.isStalled($0.timeIntervalSince1970, now: nowT,
                                                        previous: previous, headOffset: headOffset) }

        let fresh = estimated.map { [nowT, $0.timeIntervalSince1970] }
        all[key] = previous.map { [$0.seen, $0.estimated] } + fresh
        // Limpia lecturas viejas de otras líneas y paradas.
        for (k, v) in all where k != key {
            let kept = v.filter { $0.count == 2 && nowT - $0[0] <= Self.window }
            all[k] = kept.isEmpty ? nil : kept
        }
        defaults.set(all, forKey: storeKey)
        return result
    }

    /// Lógica pura (testeable): ¿esta estimación es la de un bus que no se acerca?
    static func isStalled(_ estimated: TimeInterval, now: TimeInterval, previous: [Reading],
                          headOffset: TimeInterval) -> Bool {
        // Solo juzgamos un bus que ya debería ir de camino.
        guard estimated - now <= headOffset else { return false }
        // Lecturas anteriores que pueden ser este mismo bus: entonces aún no había pasado y,
        // desde entonces, su hora no ha adelantado más de 2 min ni se ha corrido más que el reloj.
        let slips = previous.compactMap { r -> (slip: Double, shift: TimeInterval)? in
            let gap = now - r.seen
            guard gap >= minGap, r.estimated > r.seen, r.estimated - r.seen <= headOffset else { return nil }
            let shift = estimated - r.estimated
            guard shift >= -120, shift <= gap + 120 else { return nil }
            return (shift / gap, shift)
        }
        // La explicación más benigna manda: si alguna lectura dice que se acerca, nos fiamos.
        guard let best = slips.min(by: { $0.slip < $1.slip }) else { return false }
        return best.slip >= maxSlip && best.shift >= minShift
    }
}
