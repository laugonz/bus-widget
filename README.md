# Bus Widget 🚌

Widget y app de iOS que te dicen **cuándo llega tu bus en tiempo real**, con el retraso o
adelanto respecto al horario (hora programada ~~tachada~~ y la real al lado), como en Google Maps.
Solo se activa en las franjas que tú elijas (por ejemplo, ida por la mañana y vuelta por la tarde),
para no gastar consultas.

*iOS widget + app showing real-time arrivals for your bus stops, using Google's Routes API and your
transit agency's GTFS. Configure your own stops, lines and time windows.*

## Qué hace

- **Widget** (pequeño, mediano y pantalla de bloqueo): próximos buses de tus paradas, solo en tus franjas.
- **App**: lista por parada, "próximo bus", selector de trayectos y **mapa** con la posición
  aproximada del bus sobre su recorrido.
- **Tiempo real** desde la [Routes API de Google](https://developers.google.com/maps/documentation/routes)
  (lo mismo que ves en Google Maps).
- **Retraso/adelanto** comparando con el horario oficial (**GTFS**) de tu operador.

> La posición en el mapa es una **estimación** (tiempo real + tiempos entre paradas), no el GPS del bus.

## Qué necesitas

- Xcode 16+ y [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- Una cuenta de Apple Developer (vale la gratuita, pero la app caduca a los 7 días).
- Una **API key de Google Maps Platform** con la **Routes API** activada.
- El **GTFS** de tu operador de transporte (zip con `stops.txt`, `stop_times.txt`…).
  Búscalo en [Mobility Database](https://mobilitydatabase.org) o en la web de datos abiertos del operador.

## Puesta en marcha

1. **Tus secretos**
   ```bash
   cp Secrets.example.xcconfig Secrets.xcconfig
   ```
   Rellena `GOOGLE_MAPS_API_KEY`, `DEVELOPMENT_TEAM`, `BUNDLE_ID_PREFIX` y `APP_DISPLAY_NAME`.
   `Secrets.xcconfig` está en `.gitignore`.

2. **Tus paradas**
   ```bash
   cp Config/routes.example.json Config/routes.json
   ```
   Edítalo (formato abajo). `Config/routes.json` tampoco se sube a git.

3. **Tu horario** (para retrasos y mapa). Descomprime el GTFS y ejecuta:
   ```bash
   python3 -I tools/extract_schedule.py /ruta/al/gtfs Config/routes.json Shared/schedule.json
   ```
   Te dirá cuántas salidas ha encontrado por línea y parada, y avisará si alguna no cuadra.
   Repítelo cuando tu operador cambie horarios.

4. **Genera el proyecto y ejecuta**
   ```bash
   xcodegen
   open BusMoncloa.xcodeproj
   ```
   Elige tu iPhone, dale a Run y añade el widget desde la pantalla de inicio.

Sin `routes.json` ni `schedule.json`, la app usa el ejemplo incluido (línea 151, Alcobendas ↔ Plaza de Castilla).

## Formato de `Config/routes.json`

```json
{
  "timeZone": "Europe/Madrid",
  "trips": [
    {
      "id": "ida",
      "title": "A Plaza de Castilla",
      "shortTitle": "Ida",
      "start": "07:30",
      "end": "09:30",
      "weekdaysOnly": true,
      "destination": { "lat": 40.46663, "lon": -3.69049 },
      "stops": [
        {
          "id": "ayto",
          "shortName": "Ayuntamiento",
          "name": "Av.España-Ayuntamiento",
          "gtfsStopId": "par_8_06762",
          "lat": 40.54728, "lon": -3.64122,
          "lines": ["151"]
        }
      ]
    }
  ]
}
```

| Campo | Qué es |
|---|---|
| `trips` | Uno por trayecto (ida, vuelta…). El widget enseña el que esté en su franja. |
| `start` / `end` | Franja en la que el widget consulta (`HH:mm`). Fuera de ella no gasta nada. |
| `weekdaysOnly` | `true` para no consultar sábados ni domingos. |
| `destination` | A dónde vas: sirve para pedir la ruta a Google y para saber el sentido en el GTFS. |
| `stops[].name` | Nombre de la parada como sale en Google Maps / GTFS (se ignoran mayúsculas, tildes y puntuación). |
| `stops[].gtfsStopId` | `stop_id` de la parada en `stops.txt` del GTFS. |
| `stops[].lines` | Líneas que te interesan en esa parada (`route_short_name`). |
| `maxCallsPerStop` | Opcional (3 por defecto). Consultas por parada y refresco para encontrar buses que Google oculta. |

**Encontrar el `gtfsStopId`:** busca el nombre de tu parada en `stops.txt`:
```bash
grep -i "nombre de tu parada" /ruta/al/gtfs/stops.txt
```
El código de parada que ves en la marquesina o en Google Maps suele ir en `stop_code`.

## Coste de Google

Las consultas de transporte público cuentan como **Compute Routes Essentials**: **10.000 gratis al mes**
y luego 5 $ por cada 1.000 ([precios](https://developers.google.com/maps/billing-and-pricing/pricing)).
Con dos trayectos de 2–2,5 h en laborables, el widget gasta unas 2.500–4.500 al mes.

Recomendado:
- Restringe la key **solo a Routes API**.
- Pon un **límite diario** en Google Cloud → APIs y servicios → Routes API → Cuotas (por ejemplo, 400/día).
- Crea una **alerta de presupuesto** de 1 € en Facturación → Presupuestos.

## Limitaciones

- Google no ofrece el GPS de los buses por API: el mapa es una estimación.
- La API no da la hora programada: el retraso se calcula emparejando con el GTFS, y a veces
  puede emparejar con el bus de al lado (sobre todo con adelantos grandes).
- iOS decide cuándo refresca el widget (se pide cada 6 min); al tocarlo se abre la app con datos al momento.
- La app está en español.

## Datos

El horario de ejemplo (`Shared/schedule.example.json`) se ha generado a partir del GTFS de autobuses
interurbanos del **Consorcio Regional de Transportes de Madrid (CRTM)**, publicado como datos abiertos.
Si usas el GTFS de otro operador, revisa su licencia y atribución.

## Licencia

[MIT](LICENSE)
