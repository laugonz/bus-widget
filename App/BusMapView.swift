import MapKit
import SwiftUI

/// Mapa con el recorrido de la línea hasta tu parada y la posición ESTIMADA del bus
/// (no es GPS: se calcula con la hora en tiempo real y los tiempos entre paradas del horario).
struct BusMapView: View {
    let departure: Departure
    let stopName: String
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        let route = ScheduleStore.shared.route(line: departure.line, stopId: departure.stopId)
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let secondsAway = departure.time.timeIntervalSince(context.date)
            let busPoint = route.flatMap { ScheduleStore.shared.estimatedCoordinate(on: $0, secondsAway: secondsAway) }

            VStack(spacing: 0) {
                if let route {
                    Map(position: $camera) {
                        MapPolyline(coordinates: route.shape)
                            .stroke(BusPalette.interurbano, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))

                        ForEach(route.stops.dropLast()) { stop in
                            Annotation(stop.name, coordinate: stop.coordinate, anchor: .center) {
                                Circle()
                                    .fill(.white)
                                    .stroke(BusPalette.interurbano, lineWidth: 2)
                                    .frame(width: 9, height: 9)
                            }
                            .annotationTitles(.hidden)
                        }

                        if let mine = route.stops.last {
                            Annotation(stopName, coordinate: mine.coordinate, anchor: .bottom) {
                                Image(systemName: "mappin.circle.fill")
                                    .font(.title)
                                    .foregroundStyle(.white, Color.accentColor)
                            }
                        }

                        if let busPoint {
                            Annotation(departure.line, coordinate: busPoint, anchor: .center) {
                                ZStack {
                                    Circle().fill(BusPalette.color(for: departure)).frame(width: 34, height: 34)
                                    Image(systemName: "bus.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                                }
                                .shadow(radius: 3)
                            }
                        }
                    }
                    .mapStyle(.standard(pointsOfInterest: .excludingAll))
                } else {
                    ContentUnavailableView("Sin recorrido", systemImage: "map",
                                           description: Text("No tengo el recorrido de esta línea en el horario."))
                }

                infoPanel(now: context.date, busPoint: busPoint, route: route)
            }
        }
        .navigationTitle("Línea \(departure.line)")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func infoPanel(now: Date, busPoint: CLLocationCoordinate2D?, route: ScheduleStore.Route?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                LineBadge(line: departure.line, size: 16)
                StatusText(departure: departure, size: 14)
                Spacer()
                MinutesLabel(departure: departure, now: now, size: 22)
            }
            Group {
                if route != nil && busPoint == nil {
                    Text("Aún no ha salido de cabecera, o el horario no da para situarlo.")
                } else if let pos = departure.position(at: now), case .near(let name) = pos {
                    Text("Más o menos por \(name). Posición estimada, no es el GPS del bus.")
                } else {
                    Text("Posición estimada, no es el GPS del bus.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding()
        .background(.bar)
    }
}
