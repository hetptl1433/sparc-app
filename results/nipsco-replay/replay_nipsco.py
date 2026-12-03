"""Replay every charging dataset on NIPSCO's real rate, on an hourly rate NIPSCO could offer, and on the
time-of-use rates and off-peak programs of Indiana's other utilities.

    python3 results/nipsco-replay/replay_nipsco.py            # every experiment (about 30 s)
    python3 results/nipsco-replay/replay_nipsco.py car0008    # one

Writes out/<experiment>.csv (one row per night, $ per scenario) and out/summary.json. See README.md.
"""
from __future__ import annotations

import csv
import json
import sys
from collections import defaultdict
from datetime import datetime

import engine as E
import tariffs as T

OUT = E.HERE / "out"

LABELS = {
    "nipsco": "NIPSCO Rate 611 (same price every hour), any charging time",
    "hourly6pm": "Hourly MISO-based rate, charge at 6 PM",
    "hourly11pm": "Hourly MISO-based rate, charge from 11 PM",
    "hourlySparc": "Hourly MISO-based rate + SPARC",
    "hourlyHindsight": "Hourly MISO-based rate, perfect hindsight",
    "aes|standard": "AES Rate RS, charge at 6 PM, no rewards",
    "aes|6pm": "AES Rate RS + EV Charging Rewards, charge at 6 PM",
    "aes|sparc": "AES Rate RS + EV Charging Rewards + SPARC",
    "imSync|standard": "I&M Rate RS, charge at 6 PM",
    "imSync|sparc": "I&M Rate RS + Charge Sync Rewards + SPARC",
}
for _r in T.TIME_OF_USE:
    LABELS.update({f"{_r.key}|standard": f"{_r.label}: the utility's standard rate",
                   f"{_r.key}|6pm": f"{_r.label}: charge at 6 PM",
                   f"{_r.key}|11pm": f"{_r.label}: charge from 11 PM",
                   f"{_r.key}|sparc": f"{_r.label}: + SPARC"})
KEYS = list(LABELS)


def _local(h):
    return datetime.fromtimestamp(h, E.CT)


def night(day, energy):
    """Every scenario's cost for one night, plus the per-night inputs the yearly credit caps need."""
    plug, late = E.plugin(day, energy), E.eleven(day, energy)
    row = {"nipsco": E.bill(plug, T.nipsco_flat),
           "hourly6pm": E.bill(plug, T.hourly_bill), "hourly11pm": E.bill(late, T.hourly_bill),
           "hourlySparc": E.bill(E.sparc(day, energy, T.hourly_plan)[0], T.hourly_bill),
           "hourlyHindsight": E.bill(E.hindsight(day, energy, T.hourly_bill), T.hourly_bill)}
    for r in T.TIME_OF_USE:
        row[f"{r.key}|standard"] = E.bill(plug, r.flat)
        row[f"{r.key}|6pm"] = E.bill(plug, r.price)
        row[f"{r.key}|11pm"] = E.bill(late, r.price)
        row[f"{r.key}|sparc"] = E.bill(E.sparc(day, energy, r.price)[0], r.price)
    # AES: the standard rate, less 5¢ for every kWh charged 10 PM - 6 AM (capped yearly in summarize()).
    aes = lambda h: T.AES_STANDARD - (T.AES_CREDIT if T.aes_window(_local(h)) else 0)
    aes_sparc = E.sparc(day, energy, aes)[0]
    row["aes|standard"] = E.bill(plug, lambda h: T.AES_STANDARD)
    row["aesCredit|6pm"] = sum(k for h, k in plug.items() if T.aes_window(_local(h))) * T.AES_CREDIT / 100
    row["aesCredit|sparc"] = sum(k for h, k in aes_sparc.items() if T.aes_window(_local(h))) * T.AES_CREDIT / 100
    # I&M Charge Sync: the standard rate; $8 for each month whose charging all happened 11 PM - 6 AM.
    sync = lambda h: T.IM_STANDARD - (1.0 if T.im_sync_window(_local(h)) else 0)  # a nudge into the window
    sync_sparc = E.sparc(day, energy, sync)[0]
    row["imSync|standard"] = E.bill(plug, lambda h: T.IM_STANDARD)
    row["imSyncSparcBill"] = E.bill(sync_sparc, lambda h: T.IM_STANDARD)
    row["imSyncOutsideKWh"] = sum(k for h, k in sync_sparc.items() if not T.im_sync_window(_local(h)))
    return row


def credits(rows, which):
    """Apply AES's $100-a-year cap and I&M's $8-a-month credit per household (each Norwegian user is one)."""
    household = (lambda r: r["key"].split("|")[0]) if which == "norway" else (lambda r: "car")
    aes = {"6pm": defaultdict(float), "sparc": defaultdict(float)}
    for r in rows:
        for k in aes:
            aes[k][(household(r), r["night"][:4])] += r[f"aesCredit|{k}"]
    months = defaultdict(lambda: [0, 0.0])
    for r in rows:
        m = months[(household(r), r["night"][:7])]
        m[0] += 1
        m[1] += r["imSyncOutsideKWh"]
    capped = {k: sum(min(v, T.AES_CAP) for v in totals.values()) for k, totals in aes.items()}
    eligible = sum(1 for n, outside in months.values() if n and outside < 1e-6)
    return {"aes6pmCreditUSD": capped["6pm"], "aesSparcCreditUSD": capped["sparc"],
            "aesUncappedSparcCreditUSD": sum(aes["sparc"].values()),
            "imSyncMonths": eligible, "imSyncHouseholdMonths": len(months), "imSyncCreditUSD": eligible * T.IM_SYNC_CREDIT}


def run(which):
    rows = []
    for key, day, kwh in E.nights(which):
        energy = min(kwh, E.WINDOW_KWH)
        rows.append({"key": key, "night": day.isoformat(), "kwh": kwh, "kwhSimulated": energy, **night(day, energy)})
    priced = [r for r in rows if all(r.get(k) is not None for k in KEYS if not k.startswith(("aes|6pm", "aes|sparc", "imSync|sparc")))]
    c = credits(priced, which)
    kwh = sum(r["kwhSimulated"] for r in priced)
    totals = {k: sum(r[k] for r in priced) for k in KEYS if k not in ("aes|6pm", "aes|sparc", "imSync|sparc")}
    totals["aes|6pm"] = totals["aes|standard"] - c["aes6pmCreditUSD"]
    totals["aes|sparc"] = sum(r["aes|standard"] for r in priced) - c["aesSparcCreditUSD"]
    totals["imSync|sparc"] = sum(r["imSyncSparcBill"] for r in priced) - c["imSyncCreditUSD"]
    totals = {k: totals[k] for k in KEYS}
    with open(OUT / f"{which}.csv", "w", newline="") as stream:
        out = csv.writer(stream)
        cols = [k for k in KEYS if k not in ("aes|6pm", "aes|sparc", "imSync|sparc")] + ["aesCredit|6pm", "aesCredit|sparc", "imSyncOutsideKWh"]
        out.writerow(["night", "kwh"] + cols + (["key"] if which == "norway" else []))
        for r in rows:
            out.writerow([r["night"], round(r["kwhSimulated"], 3)] + ["" if r[k] is None else round(r[k], 4) for k in cols]
                         + ([r["key"]] if which == "norway" else []))
    nights = sorted(r["night"] for r in priced)
    return {"experiment": E.NAMES[which], "file": which, "pricedNights": len(priced), "excludedNights": len(rows) - len(priced),
            "kWh": kwh, "firstNight": nights[0], "lastNight": nights[-1], "credits": c,
            "labels": LABELS, "costUSD": totals, "centsPerKWh": {k: 100 * v / kwh for k, v in totals.items()},
            "excludedReason": "Jun-Sep 2022 nights: MISO's public reports start Oct 1, 2022"}


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    chosen = sys.argv[1:] or ["teslamate", "car0001", "car0003", "car0006", "car0008", "norway"]
    summaries = []
    for which in chosen:
        s = run(which)
        summaries.append(s)
        c = s["centsPerKWh"]
        print(f"{s['experiment']}: {s['pricedNights']} nights ({s['excludedNights']} unpriced), {s['kWh']:.0f} kWh", flush=True)
        print("   " + " ".join(f"{k}={v:.2f}" for k, v in c.items()), flush=True)
    if not sys.argv[1:]:
        json.dump(summaries, open(OUT / "summary.json", "w"), indent=1)
