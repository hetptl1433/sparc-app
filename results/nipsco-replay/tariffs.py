"""Prices for the NIPSCO replays, each as a function of a UTC hour start -> ¢/kWh (None when unknown).

Sources are listed in README.md. Every rate here is per kWh of an EV's extra use; monthly customer
charges and taxes don't change with charging and are left out.
"""
from __future__ import annotations

import json
from datetime import date, datetime
from functools import lru_cache
from pathlib import Path

from engine import CT

HERE = Path(__file__).resolve().parent


# ---------------------------------------------------------------- NIPSCO Rate 611 (flat, every hour)

# (first day, ¢/kWh for one extra kWh): Rate 811 -> 511 -> 611 energy charge plus the FAC, RTO, RA, DSM,
# TDSIC, ECT and GCT trackers, before tax. Matches the IURC July bill surveys to the cent for 2022 and
# 2024-2026 and NIPSCO's own Summary of Charges for Jun-Dec 2026. Sources in README.md.
NIPSCO_FLAT = [
    (date(2022, 6, 1), 14.3208),
    (date(2022, 8, 1), 15.8701),
    (date(2022, 11, 1), 16.6254),
    (date(2023, 1, 1), 16.4571),
    (date(2023, 2, 1), 17.1495),
    (date(2023, 2, 28), 17.1487),
    (date(2023, 5, 1), 13.9656),
    (date(2023, 8, 1), 14.0192),
    (date(2023, 8, 4), 16.0107),
    (date(2023, 10, 2), 15.9741),
    (date(2023, 11, 1), 16.4342),
    (date(2024, 1, 1), 16.4730),
    (date(2024, 2, 1), 16.8992),
    (date(2024, 3, 1), 16.7769),
    (date(2024, 5, 1), 16.9398),
    (date(2024, 8, 1), 16.8075),
    (date(2024, 11, 1), 19.4134),
    (date(2025, 1, 1), 19.5207),
    (date(2025, 2, 1), 18.6548),
    (date(2025, 2, 28), 18.6021),
    (date(2025, 4, 1), 18.2253),
    (date(2025, 5, 1), 18.5744),
    (date(2025, 7, 1), 21.9621),
    (date(2025, 7, 14), 21.9364),
    (date(2025, 8, 1), 20.5664),
    (date(2025, 9, 2), 21.1994),
    (date(2025, 10, 1), 21.3527),
    (date(2025, 11, 1), 21.9865),
    (date(2026, 1, 1), 21.9670),
    (date(2026, 2, 1), 21.3568),
    (date(2026, 3, 1), 21.5469),
    (date(2026, 5, 1), 21.1567),
    (date(2026, 7, 1), 21.1914),
    (date(2026, 8, 1), 22.0466),
    (date(2026, 10, 1), 22.4908),
    (date(2026, 11, 1), 23.7971),
]


def nipsco_flat(h: int) -> float:
    day = datetime.fromtimestamp(h, CT).date()
    price = None  # before Jun 2022: not researched
    for first, cents in NIPSCO_FLAT:
        if day >= first:
            price = cents
    return price


# ---------------------------------------------------------------- MISO hourly prices at NIPSCO's load zone

def _load_miso():
    raw = json.load(open(HERE / "data/miso-nipsco-2022-10-01-to-2026-11-29.json"))
    stamp = lambda s: int(datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp())
    da = {stamp(k): v for k, v in raw["da"].items()}
    rt = {stamp(k): v for k, v in raw["rt"].items()}
    months = {}
    for h, v in rt.items():
        months.setdefault(datetime.fromtimestamp(h, CT).strftime("%Y-%m"), []).append(v)
    return da, rt, {m: sum(v) / len(v) for m, v in months.items()}


DA, RT, RT_MONTH_MEAN = _load_miso()


def _month(h):
    return datetime.fromtimestamp(h, CT).strftime("%Y-%m")


def hourly_bill(h: int) -> float | None:
    """A revenue-neutral hourly rate: Rate 611's all-in price, plus how far this hour's real-time wholesale
    price is above or below that month's average. A home that uses power evenly pays what it pays today;
    one that uses cheap hours pays less. (ComEd's Hourly Pricing works the same way on supply.)"""
    if h not in RT or _month(h) not in RT_MONTH_MEAN:
        return None
    return nipsco_flat(h) + (RT[h] - RT_MONTH_MEAN[_month(h)]) / 10


def hourly_plan(h: int) -> float | None:
    """What SPARC sees when it plans: the same rate with the day-ahead price in place of real time."""
    if h not in DA or _month(h) not in RT_MONTH_MEAN:
        return None
    return nipsco_flat(h) + (DA[h] - RT_MONTH_MEAN[_month(h)]) / 10


# ---------------------------------------------------------------- other Indiana utilities (Nov 2026 rates)
#
# Each rate is all-in ¢/kWh for one extra kWh, before tax: the tariff's energy charge plus that utility's
# per-kWh riders. The riders are taken as the gap between the IURC 2026 bill survey's marginal price from
# 1,000 to 2,000 kWh and the standard tariff's top block (an EV's kWh land above 1,000 kWh a month).
# Today's rates are applied to every night, as the ComEd replay does with today's delivery rates.
# Hours are the household's local clock (the engine's clock), which is how these tariffs state them.

def _nth_weekday(year, month, weekday, n):
    """The nth (1-based; -1 = last) given weekday of a month."""
    days = [date(year, month, d) for d in range(1, 32) if _valid(year, month, d) and date(year, month, d).weekday() == weekday]
    return days[n - 1] if n > 0 else days[-1]


def _valid(y, m, d):
    try:
        date(y, m, d)
        return True
    except ValueError:
        return False


@lru_cache(maxsize=None)
def duke_holidays(year):
    """Duke's six off-peak holidays, with Friday/Monday observance for Saturday/Sunday holidays."""
    fixed = [date(year, 1, 1), date(year, 7, 4), date(year, 12, 25)]
    out = {_nth_weekday(year, 5, 0, -1), _nth_weekday(year, 9, 0, 1), _nth_weekday(year, 11, 3, 4)}
    for d in fixed:
        out.add(d)
        if d.weekday() == 6:
            out.add(date.fromordinal(d.toordinal() + 1))
        if d.weekday() == 5:
            out.add(date.fromordinal(d.toordinal() - 1))
    return frozenset(out)


RIDERS_DUKE = 12.546 - 12.3051    # 0.241: IURC $167.11 -> $292.57 for 1,000 -> 2,000 kWh, less Rate RS's top block
RIDERS_IM = 14.143 - 11.195       # 2.948: IURC $162.37 -> $303.80, less RS's "over 900 kWh" block
RIDERS_CNP = 21.357 - 15.7230     # 5.634: IURC $224.90 -> $438.47, less RS's energy charge
AES_RIDERS = 0.1417 + 0.5211 + 0.2113 + 0.4851 + 0.1396 + 0.4864 + 0.2045  # Oct 29, 2026 rider sheet


class Rate:
    """period(local datetime) -> name; cents[name] all-in ¢/kWh; standard = the utility's regular rate."""

    def __init__(self, key, label, period, cents, standard):
        self.key, self.label, self.period, self.cents, self.standard = key, label, period, cents, standard

    def price(self, h):
        return self.cents[self.period(datetime.fromtimestamp(h, CT))]

    def flat(self, h):
        return self.standard


def _duke(t):
    if t.date() in duke_holidays(t.year):
        return "off"
    hour = (t.hour - (1 if t.dst() else 0)) % 24  # stated in EST; "one hour later" on the clock during DST
    winter = not t.dst()                           # winter months = first Sunday of Nov to second Sunday of Mar
    if 17 <= hour < 21 or (winter and 6 <= hour < 8):
        return "peak"
    return "discount" if hour < 4 else "off"


def _im_tod(t):
    return "on" if t.weekday() < 5 and 7 <= t.hour < 21 else "off"


def _cnp(t):
    if t.month not in (6, 7, 8, 9):
        return "flat"
    return "peak" if t.weekday() < 5 and 13 <= t.hour < 19 else "off"


DUKE_TOU = Rate("duke", "Duke Energy Indiana, Rate RS-TOU (whole home)", _duke,
                {"peak": 21.4198 + RIDERS_DUKE, "off": 14.2799 + RIDERS_DUKE, "discount": 8.5679 + RIDERS_DUKE}, 12.546)
IM_TOD = Rate("imTod", "I&M, Tariff RS-TOD (whole home)", _im_tod,
              {"on": 18.465 + RIDERS_IM, "off": 6.330 + RIDERS_IM}, 14.143)
CNP_TIMEWISE = Rate("cnp", "CenterPoint South, TimeWise pilot (whole home, full)", _cnp,
                    {"peak": 30.2746 + RIDERS_CNP, "off": 7.5686 + RIDERS_CNP, "flat": 15.7230 + RIDERS_CNP}, 21.357)
TIME_OF_USE = [DUKE_TOU, IM_TOD, CNP_TIMEWISE]

# Programs that keep the standard rate and pay for off-peak charging.
AES_STANDARD = 13.8411 + AES_RIDERS   # Rate RS over 500 kWh (Cause 46258, from Jul 27, 2026) + riders: an estimate
AES_CREDIT, AES_CAP = 5.0, 100.0      # EV Charging Rewards: 5¢/kWh charged 10 PM-6 AM, at most $100 a year


def aes_window(t):
    return t.hour >= 22 or t.hour < 6


IM_STANDARD = 14.143
IM_SYNC_CREDIT = 8.0                  # Charge Sync Rewards (RS-PEV2 pilot): $8 a month for charging 11 PM-6 AM


def im_sync_window(t):
    return t.hour >= 23 or t.hour < 6


# Solar: what NIPSCO credits for exported rooftop solar (Rider 689, EDG, from 2026), ¢/kWh.
NIPSCO_EDG = 4.9685
