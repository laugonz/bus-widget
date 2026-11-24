import SwiftUI
import WidgetKit

struct BusEntry: TimelineEntry {
    enum State { case data(Trip, [StopDepartures]), outsideWindow(Trip, Date), error(String) }
    let date: Date
    let fetchedAt: Date
    let state: State
}

struct BusProvider: TimelineProvider {
    /// Cada cuánto pedimos datos nuevos. iOS puede retrasarlo un poco según su presupuesto.
    /// 6 min ≈ 25 refrescos por la mañana y 20 por la tarde: dentro del tramo gratis de Google.
    static let refreshInterval: TimeInterval = 6 * 60

    func placeholder(in context: Context) -> BusEntry {
        BusEntry(date: .now, fetchedAt: .now, state: .data(Trip.all[0], Self.sample(now: .now)))
    }

    func getSnapshot(in context: Context, completion: @escaping (BusEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        Task {
            let now = Date.now
            if let trip = Trip.active(at: now) {
                completion(await makeEntry(trip: trip, now: now))
            } else {
                let (trip, next) = Trip.nextStart(after: now)
                completion(BusEntry(date: now, fetchedAt: now, state: .outsideWindow(trip, next)))
            }
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BusEntry>) -> Void) {
        Task {
            let now = Date.now
            guard let trip = Trip.active(at: now) else {
                // Fuera de franja: ninguna consulta hasta la próxima (7:00 o 17:00 de un laborable).
                let (nextTrip, next) = Trip.nextStart(after: now)
                completion(Timeline(entries: [BusEntry(date: now, fetchedAt: now, state: .outsideWindow(nextTrip, next))],
                                    policy: .after(next)))
                return
            }
            let first = await makeEntry(trip: trip, now: now)
            var entries = [first]
            // Una entrada por minuto: los minutos bajan solos aunque iOS tarde en refrescar.
            if case .data = first.state {
                for i in 1...20 {
                    let d = now.addingTimeInterval(Double(i) * 60)
                    entries.append(BusEntry(date: d, fetchedAt: first.fetchedAt, state: first.state))
                }
            }
            let windowEnd = trip.end(on: now)
            var nextRefresh = now.addingTimeInterval(Self.refreshInterval)
            if nextRefresh >= windowEnd {
                // Última consulta de la franja: después, pantalla de descanso hasta la siguiente.
                let (nextTrip, next) = Trip.nextStart(after: windowEnd)
                entries = entries.filter { $0.date < windowEnd }
                entries.append(BusEntry(date: windowEnd, fetchedAt: now, state: .outsideWindow(nextTrip, next)))
                nextRefresh = next
            }
            completion(Timeline(entries: entries, policy: .after(nextRefresh)))
        }
    }

    private func makeEntry(trip: Trip, now: Date) async -> BusEntry {
        do {
            let data = try await BusService().fetchAll(trip: trip, now: now)
            return BusEntry(date: now, fetchedAt: now, state: .data(trip, data))
        } catch {
            return BusEntry(date: now, fetchedAt: now, state: .error("Sin conexión"))
        }
    }

    /// Datos de muestra para la galería de widgets, con las paradas y líneas de tu primer trayecto.
    static func sample(now: Date) -> [StopDepartures] {
        var offset = 3.0
        return Trip.all[0].stops.map { stop in
            let lines = stop.lines.map { line -> LineDepartures in
                defer { offset += 4 }
                return LineDepartures(line: line, departures: [
                    Departure(line: line, time: now.addingTimeInterval(offset * 60 + 17), isLive: true),
                    Departure(line: line, time: now.addingTimeInterval((offset + 25) * 60), isLive: false),
                ])
            }
            return StopDepartures(stop: stop, lines: lines)
        }
    }
}

// MARK: - Vistas

struct BusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BusEntry

    var body: some View {
        content
            .padding(family == .accessoryRectangular ? 0 : 14)
            .containerBackground(for: .widget) {
                if family == .accessoryRectangular { Color.clear } else { Color(uiColor: .systemBackground) }
            }
            .widgetURL(URL(string: "busmoncloa://refresh"))
    }

    @ViewBuilder private var content: some View {
        switch entry.state {
        case .outsideWindow(let trip, let next):
            restingView(trip: trip, next: next)
        case .error(let message):
            VStack(spacing: 4) {
                Image(systemName: "wifi.exclamationmark").font(.title3)
                Text(message).font(.system(.caption, design: .rounded).weight(.semibold))
                Text("Toca para reintentar").font(.caption2).opacity(0.6)
            }
            .foregroundStyle(.secondary)
        case .data(let trip, let stops):
            switch family {
            case .accessoryRectangular: lockScreen(stops)
            case .systemSmall: small(trip, stops)
            default: medium(trip, stops)
            }
        }
    }

    private func medium(_ trip: Trip, _ stops: [StopDepartures]) -> some View {
        MediumBusCard(stops: stops, now: entry.date, fetchedAt: entry.fetchedAt)
    }

    private func title(_ trip: Trip) -> some View {
        Label(trip.title, systemImage: "bus.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(BusPalette.interurbano)
    }

    private var updated: some View { UpdatedLabel(date: entry.fetchedAt) }

    private func small(_ trip: Trip, _ stops: [StopDepartures]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { title(trip); Spacer(); updated }
            ForEach(stops) { stop in
                VStack(alignment: .leading, spacing: 4) {
                    if stops.count > 1 { StopHeader(title: stop.stop.shortName, size: 10) }
                    ForEach(stop.upcoming(at: entry.date).prefix(stops.count > 1 ? 1 : 3)) {
                        CompactDepartureRow(departure: $0, now: entry.date, size: 13)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func lockScreen(_ stops: [StopDepartures]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(stops) { stop in
                let text = stop.upcoming(at: entry.date).prefix(3)
                    .map { "\($0.line) \($0.minutes(from: entry.date))'" }
                    .joined(separator: " · ")
                HStack(spacing: 4) {
                    Text(String(stop.stop.shortName.prefix(3)).uppercased()).font(.system(size: 10, weight: .heavy))
                    Text(text.isEmpty ? "—" : text).font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .lineLimit(1)
            }
        }
    }

    private func restingView(trip: Trip, next: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            title(trip)
            Spacer(minLength: 0)
            Image(systemName: "moon.stars").font(.title2).foregroundStyle(.secondary)
            Text(Calendar.current.isDateInToday(next)
                 ? "Vuelvo a las \(next.formatted(date: .omitted, time: .shortened))"
                 : "Vuelvo \(next.formatted(.dateTime.weekday(.wide))) a las \(next.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@main
struct BusMoncloaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BusMoncloaWidget", provider: BusProvider()) { entry in
            BusWidgetView(entry: entry)
        }
        .configurationDisplayName("Mis buses")
        .description("Tus buses en tiempo real, solo en las franjas que configures.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}

#Preview(as: .systemMedium) {
    BusMoncloaWidget()
} timeline: {
    BusEntry(date: .now, fetchedAt: .now, state: .data(Trip.all[0], BusProvider.sample(now: .now)))
}
