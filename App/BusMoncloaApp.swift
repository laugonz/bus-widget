import SwiftUI

@main
struct BusMoncloaApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var stops: [StopDepartures] = []
    @State private var fetchedAt: Date?
    @State private var errorText: String?
    @State private var loading = false
    @State private var trip: Trip = .preferred(at: .now)

    /// Salidas que se enseñan por parada en la lista.
    private let rowsPerStop = 5

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                List {
                    header(now: context.date)

                    if let next = nextDeparture(at: context.date) {
                        Section {
                            NextBusCard(departure: next.departure, stopName: next.stopName, now: context.date)
                        }
                    }

                    ForEach(stops) { item in
                        stopSection(item, now: context.date)
                    }

                    if fetchedAt != nil {
                        legend.listRowBackground(Color.clear)
                    }
                }
                .listSectionSpacing(.compact)
                .overlay { emptyState }
            }
            .navigationTitle(trip.title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await load(force: true) }
                    } label: {
                        if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(loading)
                    .accessibilityLabel("Actualizar")
                }
            }
            .refreshable { await load(force: true) }
        }
        .tint(BusPalette.interurbano)
        .task { await load() }
        .onChange(of: trip) { _, _ in
            stops = []
            fetchedAt = nil
            errorText = nil
            Task { await load(force: true) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .onOpenURL { _ in Task { await load() } }
    }

    // MARK: - Piezas

    /// Selector Ida/Vuelta + cuándo se actualizó (o el error).
    private func header(now: Date) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Trayecto", selection: $trip) {
                    ForEach(Trip.all) { Text($0.shortTitle).tag($0) }
                }
                .pickerStyle(.segmented)

                Group {
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(BusPalette.late)
                    } else if let fetchedAt {
                        Text(updatedText(fetchedAt, now: now))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Cargando…").foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
    }

    private func stopSection(_ item: StopDepartures, now: Date) -> some View {
        Section {
            let upcoming = Array(item.upcoming(at: now).prefix(rowsPerStop))
            if upcoming.isEmpty {
                Text("No hay buses en la próxima hora").foregroundStyle(.secondary)
            }
            ForEach(upcoming) { dep in
                if ScheduleStore.shared.route(line: dep.line, stopId: dep.stopId) != nil {
                    NavigationLink {
                        BusMapView(departure: dep, stopName: item.stop.shortName)
                    } label: {
                        DepartureRow(departure: dep, now: now, size: 19, showPosition: true)
                    }
                } else {
                    DepartureRow(departure: dep, now: now, size: 19)
                }
            }
        } header: {
            Label(item.stop.shortName, systemImage: "mappin.and.ellipse")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .textCase(nil)
        } footer: {
            if item.stop.name != item.stop.shortName {
                Text("Parada \(item.stop.name)")
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                legendItem("A su hora", BusPalette.onTime)
                legendItem("Con retraso", BusPalette.late)
                legendItem("Adelantado", BusPalette.early)
                legendItem("Dudoso", .secondary)
            }
            Text("Toca un bus con › para verlo en el mapa (posición aproximada). Los retrasos se calculan con el horario oficial (GTFS).")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if stops.isEmpty {
            if loading {
                ProgressView("Buscando buses…")
            } else if errorText != nil {
                ContentUnavailableView {
                    Label("No se pudo cargar", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("Revisa la conexión y vuelve a intentarlo.")
                } actions: {
                    Button("Reintentar") { Task { await load(force: true) } }
                }
            }
        }
    }

    // MARK: - Lógica

    /// El primer bus que sale de cualquiera de las paradas del trayecto.
    private func nextDeparture(at now: Date) -> (departure: Departure, stopName: String)? {
        stops
            // Nunca proponemos como "próximo" un bus dudoso: mejor el siguiente fiable.
            .compactMap { s in s.upcoming(at: now).first { !$0.isDoubtful }.map { ($0, s.stop.shortName) } }
            .min { $0.0.time < $1.0.time }
    }

    private func updatedText(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Actualizado ahora mismo" }
        let minutes = Int(seconds / 60)
        return minutes == 1 ? "Actualizado hace 1 min" : "Actualizado hace \(minutes) min"
    }

    /// Evita gastar consultas de Google: al abrir la app saltan `.task` y `scenePhase` a la vez,
    /// así que si ya cargamos hace menos de 90 s no se vuelve a pedir (salvo al recargar a mano).
    private func load(force: Bool = false) async {
        if loading { return }
        if !force, let fetchedAt, Date.now.timeIntervalSince(fetchedAt) < 90 { return }
        loading = true
        defer { loading = false }
        do {
            let requested = trip
            let result = try await BusService().fetchAll(trip: requested)
            // Si mientras tanto cambiaste de Ida a Vuelta (o al revés), descarta esta respuesta.
            guard requested == trip else { return }
            stops = result
            fetchedAt = .now
            errorText = nil
            // No forzamos al widget a recargar: haría otra tanda de consultas. Se actualiza solo cada 6 min.
        } catch BusServiceError.missingKey {
            errorText = "Falta la API key (Secrets.xcconfig)"
        } catch {
            errorText = "No se pudo cargar"
        }
    }
}

/// Tarjeta grande con el próximo bus del trayecto.
struct NextBusCard: View {
    let departure: Departure
    let stopName: String
    let now: Date

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Próximo bus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                HStack(spacing: 8) {
                    LineBadge(line: departure.line, size: 17)
                    Text(stopName).font(.headline)
                }
                StatusText(departure: departure, size: 13)
            }
            Spacer(minLength: 8)
            MinutesLabel(departure: departure, now: now, size: 34)
        }
        .padding(.vertical, 6)
    }
}
