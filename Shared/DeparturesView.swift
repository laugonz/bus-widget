import SwiftUI

/// Colores del panel de salidas de Google Maps.
enum BusPalette {
    /// Verde de los interurbanos del CRTM.
    static let interurbano = Color(red: 0.56, green: 0.75, blue: 0.26)
    static let onTime = Color(red: 0.09, green: 0.50, blue: 0.22)    // #188038
    static let early = Color(red: 0.69, green: 0.38, blue: 0.0)      // #B06000
    static let late = Color(red: 0.77, green: 0.13, blue: 0.12)      // #C5221F
    static let secondary = Color.secondary

    static func color(for departure: Departure) -> Color {
        guard departure.isLive, !departure.atHead else { return .primary }
        if departure.isDoubtful { return .secondary }
        guard let delay = departure.delayMinutes else { return onTime }
        if delay > 0 { return late }
        if delay < 0 { return early }
        return onTime
    }
}

struct LineBadge: View {
    let line: String
    var size: CGFloat = 12
    var body: some View {
        Text(line)
            .font(.system(size: size, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, size * 0.45)
            .padding(.vertical, size * 0.12)
            .background(BusPalette.interurbano, in: RoundedRectangle(cornerRadius: size * 0.35, style: .continuous))
    }
}

/// Texto de estado como en Maps: "13 min de retraso · ~~8:54~~", "A su hora", "Programado".
struct StatusText: View {
    let departure: Departure
    var size: CGFloat = 10

    var body: some View {
        let color = BusPalette.color(for: departure)
        HStack(spacing: 3) {
            Text(label).foregroundStyle(departure.isLive ? color : .secondary)
            if !departure.isDoubtful, let scheduled = departure.scheduled, (departure.delayMinutes ?? 0) != 0 {
                Text(scheduled.formatted(date: .omitted, time: .shortened))
                    .strikethrough()
                    .foregroundStyle(.secondary)
                Text("→ \(departure.time.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(color)
            }
        }
        .font(.system(size: size, weight: .medium).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private var label: String {
        guard departure.isLive else { return "Programado" }
        if departure.atHead { return "Aún en cabecera · según horario" }
        if departure.isDoubtful {
            if departure.stalled { return "Sin confirmar · no se acerca" }
            if let delay = departure.delayMinutes, delay > 0, let scheduled = departure.scheduled {
                return "Sin confirmar · \(delay) min tarde (\(scheduled.formatted(date: .omitted, time: .shortened)))"
            }
            return "Sin confirmar · no cuadra con el horario"
        }
        guard let delay = departure.delayMinutes else { return "Tiempo real" }
        switch delay {
        case 0: return "A su hora"
        case let d where d > 0: return "\(d) min de retraso"
        default: return "\(-delay) min de adelanto"
        }
    }
}

/// "8 min", "ya" o la hora si falta más de una hora, en el color del estado.
struct MinutesLabel: View {
    let departure: Departure
    let now: Date
    var size: CGFloat = 15

    var body: some View {
        let m = departure.minutes(from: now)
        Group {
            if m == 0 { Text("Ahora") }
            else if m >= 60 { Text(departure.time.formatted(date: .omitted, time: .shortened)) }
            else { Text("\(m) min") }
        }
        .font(.system(size: size, weight: .semibold).monospacedDigit())
        .foregroundStyle(BusPalette.color(for: departure))
        .lineLimit(1)
        .fixedSize()
    }
}

/// Una salida al estilo del panel de Maps:
/// [655]                8 min
/// 3 min de adelanto · ~~9:06~~
struct DepartureRow: View {
    let departure: Departure
    let now: Date
    var size: CGFloat = 15
    var showPosition = false

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                LineBadge(line: departure.line, size: size * 0.78)
                StatusText(departure: departure, size: size * 0.68)
                if showPosition, let text = positionText {
                    Label(text, systemImage: "bus")
                        .font(.system(size: size * 0.62))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            MinutesLabel(departure: departure, now: now, size: size)
        }
    }

    private var positionText: String? {
        guard departure.isLive, !departure.atHead, let pos = departure.position(at: now) else { return nil }
        switch pos {
        case .arriving: return "Llegando"
        case .notStarted: return "Aún en cabecera"
        case .near(let name): return "Por \(name) (aprox.)"
        }
    }
}

/// Fila de una sola línea para el widget:  [655]  +8 ~~9:06~~      4 min
/// El color va solo en los minutos; el desvío en gris con la hora programada tachada.
struct CompactDepartureRow: View {
    let departure: Departure
    let now: Date
    var size: CGFloat = 14

    var body: some View {
        HStack(spacing: 4) {
            LineBadge(line: departure.line, size: size * 0.72)
                .fixedSize()
            deviation
                .fixedSize()
                .layoutPriority(1)
            Spacer(minLength: 0)
            MinutesLabel(departure: departure, now: now, size: size * 0.92)
        }
        .lineLimit(1)
    }

    /// Sin sumas: hora programada tachada y al lado la hora real ("~~9:06~~ 9:14").
    @ViewBuilder private var deviation: some View {
        let font = Font.system(size: size * 0.7, weight: .medium).monospacedDigit()
        let real = departure.time.formatted(date: .omitted, time: .shortened)
        if departure.isDoubtful {
            Text("\(real) ?").font(font).foregroundStyle(.tertiary)
        } else if !departure.isLive {
            Text(real).font(font).foregroundStyle(.tertiary)
        } else if let delay = departure.delayMinutes, let scheduled = departure.scheduled, delay != 0 {
            HStack(spacing: 2) {
                Text(scheduled.formatted(date: .omitted, time: .shortened))
                    .strikethrough()
                    .foregroundStyle(.tertiary)
                Text(real).foregroundStyle(BusPalette.color(for: departure))
            }
            .font(font)
        } else {
            Text(real).font(font).foregroundStyle(.secondary)
        }
    }
}

struct StopHeader: View {
    let title: String
    var size: CGFloat = 11
    var body: some View {
        Text(title)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

struct UpdatedLabel: View {
    let date: Date
    var body: some View {
        Text(date.formatted(date: .omitted, time: .shortened))
            .font(.system(size: 9).monospacedDigit())
            .foregroundStyle(.tertiary)
    }
}

/// Contenido del widget mediano (también se usa como vista previa en la app):
/// una columna por parada con 3 salidas en orden de hora.
struct MediumBusCard: View {
    let stops: [StopDepartures]
    let now: Date
    let fetchedAt: Date
    var rows = 3

    private struct Column: Identifiable {
        let id: String
        let title: String
        let departures: [Departure]
    }

    /// Ida: una columna por parada. Trayecto de una sola parada: las 6 próximas en dos columnas.
    private var columns: [Column] {
        if stops.count == 1, let stop = stops.first {
            let all = Array(stop.upcoming(at: now).prefix(rows * 2))
            return [
                Column(id: "a", title: stop.stop.shortName, departures: Array(all.prefix(rows))),
                Column(id: "b", title: "Después", departures: Array(all.dropFirst(rows))),
            ]
        }
        return stops.map { Column(id: $0.id, title: $0.stop.shortName, departures: Array($0.upcoming(at: now).prefix(rows))) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(columns) { column in
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        StopHeader(title: column.title)
                        Spacer()
                        if column.id == columns.last?.id { UpdatedLabel(date: fetchedAt) }
                    }
                    .padding(.bottom, 8)
                    if column.departures.isEmpty {
                        Text("Sin buses").font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(column.departures) { CompactDepartureRow(departure: $0, now: now) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
