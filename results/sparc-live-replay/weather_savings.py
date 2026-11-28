"""Join every replayed Chicago night with that day's Chicago weather.

    python3 results/sparc-live-replay/weather_savings.py

Reads the per-night CSVs in out/ (run summarize.py first) and
data/chicago-weather-2022-06-01-to-2026-11-13.json (Open-Meteo historical archive, downtown
Chicago 41.88 N 87.63 W, hourly, America/Chicago clock). Adds, per night, the cost of
charging nonstop from 11 PM on Time-of-Day delivery, so a saving can be split into the
delivery switch and SPARC's own scheduling. Writes out/weather-nights.json as {rows, meta}.

Norway is left out: its nights are many households moved onto 2025 dates, so one Chicago
day would count dozens of times.
"""
import csv, json, sys
from datetime import date, datetime, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent
NS = {"__file__": str(HERE / "summarize.py")}
exec(open(HERE / "summarize.py").read().split("summaries = []")[0], NS)
CY = NS["load"]("replay_15_nights.py", "energy = (TARGET_PCT")
HIST = NS["load"]("replay_history.py", "# Usage:")

wx = json.load(open(HERE / "data/chicago-weather-2022-06-01-to-2026-11-13.json"))
hourly = {t: (temp, wind, rain) for t, temp, wind, rain in zip(
    wx["hourly"]["time"], wx["hourly"]["temperature_2m"], wx["hourly"]["wind_speed_10m"], wx["hourly"]["precipitation"])}
daily = {d: (hi, lo, mean) for d, hi, lo, mean in zip(
    wx["daily"]["time"], wx["daily"]["temperature_2m_max"], wx["daily"]["temperature_2m_min"], wx["daily"]["temperature_2m_mean"])}

def overnight(day):
    """Weather over the charging window, 6 PM on `day` to 7 AM the next morning."""
    hours = [datetime.combine(day, datetime.min.time()) + timedelta(hours=18 + i) for i in range(13)]
    vals = [hourly.get(h.strftime("%Y-%m-%dT%H:00")) for h in hours]
    vals = [v for v in vals if v is not None]
    return (sum(v[0] for v in vals) / len(vals), sum(v[1] for v in vals) / len(vals), sum(v[2] for v in vals))

EXPERIMENTS = [("Cybertruck", "cybertruck-15-nights", CY), ("TeslaMate car", "teslamate", HIST),
               ("Car 1 Model X", "car0001", HIST), ("Car 2 Model Y", "car0003", HIST),
               ("Car 3 Model 3 LR", "car0006", HIST), ("Car 4 Model 3 SR", "car0008", HIST)]
COSTS = ["fixed6pm", "hourly6pm", "hourly11pm", "hourlyTODsparc", "hindsight"]
rows = []
for car, name, ns in EXPERIMENTS:
    for r in csv.DictReader(open(HERE / f"out/{name}.csv")):
        if any(r[k] == "" for k in COSTS + ["fixed11pm"]):
            continue                                   # same nights the README tables count
        day, kwh = date.fromisoformat(r["night"]), float(r["kwh"])
        h11tod = ns["bill"](NS["from_eleven"](day, kwh, ns), ns["hour_price"], ns["tod"])
        if h11tod is None:
            continue
        hi, lo, mean = daily[r["night"]]
        t, w, p = overnight(day)
        rows.append({"night": r["night"], "month": day.month, "year": day.year, "car": car, "kwh": round(kwh, 3),
                     **{k: round(float(r[k]), 4) for k in COSTS}, "hourly11pmTOD": round(h11tod, 4),
                     "dayHighF": hi, "dayLowF": lo, "dayMeanF": mean,
                     "nightTempF": round(t, 1), "nightWindMph": round(w, 1), "nightRainIn": round(p, 2)})

rows.sort(key=lambda r: (r["night"], r["car"]))
meta = [{"label": "weather_savings.py", "value": open(__file__).read(), "type": "code", "lang": "python"},
        {"label": "Inputs", "value": "out/cybertruck-15-nights.csv, teslamate.csv, car0001.csv, car0003.csv, car0006.csv, "
                                      "car0008.csv; data/chicago-weather-2022-06-01-to-2026-11-13.json (Open-Meteo archive)"},
        {"label": "Costs", "value": "US dollars per night: supply plus delivery, as in the README tables. "
                                    "hourly11pmTOD = hourly pricing, charging nonstop from 11 PM, on Time-of-Day delivery."}]
json.dump({"rows": rows, "meta": meta}, open(HERE / "out/weather-nights.json", "w"))
print(len(rows), "nights;", sum(r["kwh"] for r in rows), "kWh")
