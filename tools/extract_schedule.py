"""Recorta el GTFS de tu operador a las líneas y paradas de tu routes.json.

Genera el horario que usa la app para calcular retrasos/adelantos, y el recorrido
(paradas + trazado) para el mapa.

Uso:
    python3 -I tools/extract_schedule.py <carpeta_gtfs_descomprimida> [Config/routes.json] [Shared/schedule.json]

Si no pasas config/salida, usa Config/routes.json -> Shared/schedule.json.
Para el ejemplo: Config/routes.example.json -> Shared/schedule.example.json.

Sentido del viaje: se queda con los viajes que, después de tu parada, pasan a menos
de 1,5 km del `destination` de su trayecto (así distingue ida de vuelta).
"""
import csv
import json
import math
import statistics
import sys
from collections import Counter, defaultdict

gtfs = sys.argv[1]
config_path = sys.argv[2] if len(sys.argv) > 2 else "Config/routes.json"
out = sys.argv[3] if len(sys.argv) > 3 else "Shared/schedule.json"
DEST_RADIUS_M = 1500

config = json.load(open(config_path, encoding="utf-8"))


def rows(name):
    with open(f"{gtfs}/{name}", encoding="utf-8-sig", newline="") as f:
        yield from csv.DictReader(f)


def secs(t):
    h, m, s = map(int, t.split(":"))
    return h * 3600 + m * 60 + s


def meters(lat1, lon1, lat2, lon2):
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1) * math.cos(math.radians((lat1 + lat2) / 2))
    return 6_371_000 * math.hypot(dlat, dlon)


# Qué paradas y líneas pide el usuario: gtfs_stop_id -> [(stop_key, líneas, destino)]
wanted = defaultdict(list)
all_lines = set()
for trip in config["trips"]:
    dest = trip["destination"]
    for stop in trip["stops"]:
        if not stop.get("gtfsStopId"):
            print(f"aviso: {stop['id']} no tiene gtfsStopId; sin retrasos ni mapa para esa parada")
            continue
        wanted[stop["gtfsStopId"]].append((stop["id"], set(stop["lines"]), dest))
        all_lines |= set(stop["lines"])

stop_rows = {r["stop_id"]: r for r in rows("stops.txt")}
for sid in wanted:
    if sid not in stop_rows:
        sys.exit(f"error: la parada {sid} no está en stops.txt de este GTFS")

route_line = {r["route_id"]: r["route_short_name"] for r in rows("routes.txt") if r["route_short_name"] in all_lines}
trips = {r["trip_id"]: r for r in rows("trips.txt") if r["route_id"] in route_line}
print(f"líneas encontradas: {sorted(set(route_line.values()))} · viajes: {len(trips)}")

seq = defaultdict(list)
for r in rows("stop_times.txt"):
    if r["trip_id"] in trips:
        seq[r["trip_id"]].append((int(r["stop_sequence"]), r["stop_id"], r["departure_time"]))

stop_name = lambda sid: stop_rows[sid]["stop_name"]
stop_ll = lambda sid: (float(stop_rows[sid]["stop_lat"]), float(stop_rows[sid]["stop_lon"]))

departures = []
upstream = defaultdict(lambda: defaultdict(list))  # key -> nombre -> [offsets]
patterns = defaultdict(lambda: defaultdict(list))  # key -> patrón -> [(trip_id, offsets)]
services = set()

for trip_id, st in seq.items():
    st.sort()
    line = route_line[trips[trip_id]["route_id"]]
    for i, (_, sid, dep) in enumerate(st):
        for stop_key, lines, dest in wanted.get(sid, []):
            if line not in lines:
                continue
            later = st[i + 1:]
            if not any(meters(*stop_ll(x[1]), dest["lat"], dest["lon"]) <= DEST_RADIUS_M for x in later):
                continue  # va en el otro sentido
            key = f"{line}|{stop_key}"
            service = trips[trip_id]["service_id"]
            services.add(service)
            t = secs(dep)
            departures.append({"line": line, "stop": stop_key, "service": service, "t": t})
            for j in range(i):
                upstream[key][stop_name(st[j][1])].append(t - secs(st[j][2]))
            pattern = tuple(x[1] for x in st[: i + 1])
            patterns[key][pattern].append((trip_id, [t - secs(x[2]) for x in st[: i + 1]]))

calendar = {}
for r in rows("calendar.txt"):
    if r["service_id"] in services:
        days = "".join(r[d] for d in ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"])
        calendar[r["service_id"]] = {"days": days, "start": r["start_date"], "end": r["end_date"]}
exceptions = defaultdict(lambda: {"add": [], "remove": []})
try:
    for r in rows("calendar_dates.txt"):
        if r["service_id"] in services:
            exceptions[r["service_id"]]["add" if r["exception_type"] == "1" else "remove"].append(r["date"])
except FileNotFoundError:
    pass

upstream_out = {}
for key, by_name in upstream.items():
    items = [{"name": n, "offset": int(statistics.median(v))} for n, v in by_name.items()]
    upstream_out[key] = sorted(items, key=lambda x: x["offset"])

# Recorrido para el mapa: el patrón de paradas más habitual y su trazado (shapes.txt).
route_out = {}
wanted_shapes = {}
for key, by_pattern in patterns.items():
    pattern, trips_ = max(by_pattern.items(), key=lambda kv: len(kv[1]))
    if len(pattern) < 2:
        continue  # sale de cabecera: no hay recorrido previo que pintar
    offsets = [int(statistics.median(o[k] for _, o in trips_)) for k in range(len(pattern))]
    route_out[key] = {"stops": [
        {"name": stop_name(sid), "lat": round(stop_ll(sid)[0], 6), "lon": round(stop_ll(sid)[1], 6), "offset": off}
        for sid, off in zip(pattern, offsets)
    ]}
    shape_ids = [trips[tid].get("shape_id") for tid, _ in trips_ if trips[tid].get("shape_id")]
    if shape_ids:
        wanted_shapes[key] = Counter(shape_ids).most_common(1)[0][0]

shape_pts = defaultdict(list)
if wanted_shapes:
    needed = set(wanted_shapes.values())
    try:
        for r in rows("shapes.txt"):
            if r["shape_id"] in needed:
                shape_pts[r["shape_id"]].append((int(r["shape_pt_sequence"]), float(r["shape_pt_lat"]), float(r["shape_pt_lon"])))
    except FileNotFoundError:
        print("aviso: el GTFS no trae shapes.txt; el mapa unirá las paradas en línea recta")

for key, route in route_out.items():
    pts = [(la, lo) for _, la, lo in sorted(shape_pts.get(wanted_shapes.get(key), []))]
    if not pts:
        route["shape"] = [[s["lat"], s["lon"]] for s in route["stops"]]
        continue
    first, last = route["stops"][0], route["stops"][-1]
    near = lambda p: min(range(len(pts)), key=lambda k: meters(*pts[k], *p))
    a, b = near((first["lat"], first["lon"])), near((last["lat"], last["lon"]))
    pts = pts[a: b + 1] if b > a else pts
    simplified = []
    for p in pts:  # un punto cada ~25 m basta para pintar la línea
        if not simplified or meters(*p, *simplified[-1]) > 25:
            simplified.append(p)
    if simplified[-1] != pts[-1]:
        simplified.append(pts[-1])
    route["shape"] = [[round(la, 6), round(lo, 6)] for la, lo in simplified]

departures.sort(key=lambda d: (d["line"], d["stop"], d["t"]))
try:
    feed = next(iter(rows("feed_info.txt")), {})
except FileNotFoundError:
    feed = {}
json.dump({
    "feed": feed.get("feed_publisher_name", ""),
    "departures": departures,
    "calendar": calendar,
    "exceptions": exceptions,
    "upstream": upstream_out,
    "routes": route_out,
}, open(out, "w", encoding="utf-8"), ensure_ascii=False, separators=(",", ":"))

print(f"{out}: {len(departures)} salidas, {len(services)} servicios")
for key in sorted({f"{d['line']}|{d['stop']}" for d in departures}):
    n = sum(1 for d in departures if f"{d['line']}|{d['stop']}" == key)
    r = route_out.get(key)
    print(f"  {key}: {n} salidas" + (f", mapa con {len(r['stops'])} paradas" if r else ", sin mapa (cabecera)"))
missing = [f"{l}|{k}" for sid, items in wanted.items() for k, lines, _ in items for l in lines
           if not any(d["line"] == l and d["stop"] == k for d in departures)]
if missing:
    print("aviso: sin salidas para", ", ".join(missing), "(¿línea o sentido equivocado?)")
