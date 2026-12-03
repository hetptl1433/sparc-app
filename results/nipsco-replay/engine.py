"""Shared engine for the NIPSCO replays: the same real charging nights as sparc-live-replay, priced on
northern Indiana rates instead of ComEd's.

Every night: plugged in at 6 PM, unplugged at 7 AM, ready by 6:30 AM (the Pi's 30-minute buffer),
charging at 11.5 kW (48 A Wall Connector), all on Chicago time (Lake, Porter and LaPorte counties,
where most NIPSCO customers live, are on Central time).

Strategies (each returns {UTC hour start: kWh from the wall}):
- plugin:   charge nonstop from 6 PM (what a car does by default)
- eleven:   charge nonstop from 11 PM (a fixed schedule set in the car)
- sparc:    the Pi's own make_plan() (day-ahead mode), fed the tariff's hourly prices
- hindsight: the cheapest hours knowing every settled price in advance (the ceiling)
"""
from __future__ import annotations

import csv
import sys
from collections import defaultdict
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(REPO / "results/sparc-live-replay"))
import pi_code  # noqa: E402,F401  (puts the sparc-pi checkout's controller on the path)
from sparc_controller.smart_charging import make_plan  # noqa: E402

CT = ZoneInfo("America/Chicago")
UTC = timezone.utc
POWER, RESERVE, CAP = 11.5, 30 * 60, 200.0
WINDOW_KWH = 12.5 * POWER  # 6 PM -> 6:30 AM at full power


# ---------------------------------------------------------------- nights

CARS = {"car0001": ("car0001_zip60025_tesla-X-LR-2022", "2022-06-01", "2026-10-16", "Car 1, Model X LR 2022"),
        "car0003": ("car0003_zip60056_tesla-Y-LR-2024", "2024-01-01", "2026-10-16", "Car 2, Model Y LR 2024"),
        "car0006": ("car0006_zip60025_tesla-3-LR-2023", "2024-01-01", "2026-10-16", "Car 3, Model 3 LR 2023"),
        "car0008": ("car0008_zip46514_tesla-3-SR-2019", "2025-10-01", "2026-10-31", "Car 4, Model 3 SR 2019 (Elkhart, IN)")}
NAMES = {"teslamate": "TeslaMate car", "norway": "Norwegian homes, mapped onto 2025", **{k: v[3] for k, v in CARS.items()}}


def _to_year(day: date, year: int) -> date:
    """The date in `year`, same month and weekday, nearest the same day of the month (as the Norway study does)."""
    best = None
    for d in range(1, 32):
        try:
            c = date(year, day.month, d)
        except ValueError:
            continue
        if c.weekday() == day.weekday() and (best is None or (abs(c.day - day.day), c.day) < (abs(best.day - day.day), best.day)):
            best = c
    return best


def nights(which: str) -> list[tuple[str, date, float]]:
    """[(key, night, kWh)]: each night's real home charging energy."""
    out = defaultdict(float)
    if which in CARS:
        file, first, last, _ = CARS[which]
        first, last = date.fromisoformat(first), date.fromisoformat(last)
        for r in csv.DictReader(open(REPO / f"tesla_datasets_all_20261104-220003/{file}.csv")):
            d, kwh = date.fromisoformat(r["date"]), float(r["home_kwh"])
            if kwh > 0 and first <= d <= last:
                out[(d.isoformat(), d)] += kwh
    elif which == "teslamate":
        for r in csv.DictReader(open(REPO / "charging-history-data/charging_sessions_tm1.csv")):
            start = datetime.fromisoformat(r["start_local"][:19])
            d = (start - timedelta(hours=12)).date()
            out[(d.isoformat(), d)] += float(r["kwh_used"])
    elif which == "norway":
        with open(REPO / "Dataset1_charging_reports (1).csv", encoding="utf-8-sig", newline="") as stream:
            for r in csv.DictReader(stream, delimiter=";"):
                plugged = datetime.strptime(r["plugin_time"], "%Y-%m-%d %H:%M:%S")
                source = (plugged - timedelta(hours=12)).date()
                out[(f"{r['user_id']}|{source.isoformat()}", _to_year(source, 2025))] += float(r["energy_session"].replace(",", "."))
    else:
        raise SystemExit(f"Unknown experiment {which!r}; choose one of {', '.join(NAMES)}")
    return sorted((key, day, kwh) for (key, day), kwh in out.items())


def window(day: date) -> tuple[float, float]:
    return (datetime.combine(day, time(18), CT).timestamp(), datetime.combine(day + timedelta(1), time(7), CT).timestamp())


# ---------------------------------------------------------------- strategies

def nonstop(start: float, energy: float) -> dict[int, float]:
    buckets, left, t = {}, energy, start
    while left > 1e-9:
        h = int(t) // 3600 * 3600
        take = min(left, (h + 3600 - t) * POWER / 3600)
        buckets[h] = buckets.get(h, 0.0) + take
        left -= take
        t = h + 3600
    return buckets


def plugin(day, energy):
    return nonstop(window(day)[0], energy)


def eleven(day, energy):
    return nonstop(datetime.combine(day, time(23), CT).timestamp(), energy)


def _iso(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def sparc(day, energy, plan_cents):
    """The Pi's planner in day-ahead mode. `plan_cents(h)` is the price it sees for UTC hour h.

    All of tonight's day-ahead prices are published before 6 PM (MISO posts them early in the afternoon;
    the Pi assumes 5 PM), and day-ahead mode only replans when new prices are published, so the Pi's
    5-minute replans repeat the plan it makes at plug-in. One plan at 6 PM is therefore the same night.
    Returns (buckets, kWh delivered, fallback)."""
    arrive, depart = window(day)
    hours = range(int(arrive) // 3600 * 3600 - 2 * 86400, int(depart) + 86400, 3600)
    prices = {h: plan_cents(h) for h in hours}
    prices = {h: p for h, p in prices.items() if p is not None}
    plan = make_plan(datetime.fromtimestamp(arrive, UTC), datetime.fromtimestamp(arrive, UTC),
                     datetime.fromtimestamp(depart, UTC), 0.0, energy / CAP * 100, prices, {},
                     previous_charging=False, mode="day_ahead", power_kw=POWER, capacity_kwh=CAP,
                     efficiency=1.0, reserve_seconds=RESERVE)
    buckets, got = {}, 0.0
    for iv in plan["intervals"]:
        a, b = _iso(iv["start"]), _iso(iv["end"])
        t = a
        while t < b - 1e-6 and got < energy - 1e-9:
            h = int(t) // 3600 * 3600
            end = min(b, h + 3600)
            kwh = min((end - t) * POWER / 3600, energy - got)
            buckets[h] = buckets.get(h, 0.0) + kwh
            got += kwh
            t = end
    return buckets, got, bool(plan["fallback"])


def hindsight(day, energy, bill_cents):
    """Cheapest settled hours between plug-in and the ready-by time."""
    arrive, depart = window(day)
    end, slots = depart - RESERVE, []
    for h in range(int(arrive) // 3600 * 3600, int(end), 3600):
        a, b = max(h, arrive), min(h + 3600, end)
        p = bill_cents(h)
        if b > a and p is not None:
            slots.append((p, h, (b - a) * POWER / 3600))
    left, out = energy, {}
    for _, h, cap in sorted(slots):
        take = min(cap, left)
        out[h] = take
        left -= take
        if left <= 1e-9:
            break
    return out if left <= 1e-6 else None


def bill(buckets, cents) -> float | None:
    if buckets is None:
        return None
    total = 0.0
    for h, kwh in buckets.items():
        p = cents(h)
        if p is None:
            return None
        total += kwh * p / 100
    return total
