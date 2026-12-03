# SPARC in Indiana: what smart charging saves NIPSCO customers (and other Indiana utilities)

The same real charging nights as [`sparc-live-replay`](../sparc-live-replay/README.md), priced on northern
Indiana's rates instead of ComEd's. Every night: plugged in at 6 PM, unplugged at 7 AM, ready by 6:30 AM,
charging at 11.5 kW (48 A Wall Connector). The Pi's own planner (`make_plan` from sparc-pi) chooses the hours.
Researched and run on Nov 28, 2026.

## Short answer

1. **On NIPSCO's real rate, choosing when to charge saves $0 today.** NIPSCO's only residential rate,
   Rate 611, charges the same price at every hour: about 21.2¢ for each extra kWh in mid-2026 and 23.8¢ in
   November 2026, with every per-kWh charge included except tax. NIPSCO has had no residential time-of-use
   rate, EV rate, off-peak EV credit, managed-charging program or hourly price since 2022. The last one,
   IN-Charge (free off-peak EV charging on a separate meter), ended on January 31, 2017. Its 2024 resource
   plan only modeled time-of-use rates from 2030, after smart meters (being installed 2024–2027).
2. **If NIPSCO priced electricity by the hour at MISO wholesale prices** (as ComEd's Hourly Pricing does),
   SPARC would save **5.5–8.1%** against Rate 611. That's about **$41 a year** for a car charging 3,600 kWh a
   year, and $53 at 2026's prices. Without SPARC, the same hourly rate costs **11–21% more** than Rate 611
   for a car that charges when it's plugged in at 6 PM. NIPSCO's wholesale prices dip only about 1¢/kWh
   overnight, so the hourly rate on its own isn't worth much.
3. **Elsewhere in Indiana, real rates open today pay much more**, but only if the car charges at the right
   hours, which is SPARC's job:
   - **Duke Energy Indiana RS-TOU:** saves **28%**, about **$127 a year**.
   - **I&M RS-TOD:** saves **34%**, about **$175 a year**.
   - **I&M Charge Sync Rewards:** $96 a year.
   - **AES EV Charging Rewards:** $100 a year, plus $150 once.

   On Duke and I&M, charging at plug-in costs **more** than the standard rate.
4. **NIPSCO solar homes:** each kWh of your own solar that goes into the car instead of out to the grid is
   worth **16–19¢**. NIPSCO buys exported solar at 4.97¢ and sells grid power at 21–24¢. That needs daytime
   charging that follows the panels' output, which SPARC doesn't do yet.

## Setup

- **Nights:** the six datasets from the ComEd study, all on Chicago time. Lake, Porter and LaPorte counties,
  where most NIPSCO customers live, are on Central time.
  - The TeslaMate car.
  - Tesla Charge Stats cars 1–4. Car 4's ZIP, 46514 (Elkhart), is in **I&M's** territory, not NIPSCO's,
    per the IURC service-territory map.
  - 267 Norwegian households' nightly energy, placed onto 2025.
- **Nights left out:** 92 of car 1's nights (Jun–Sep 2022) fall before MISO's public price reports begin
  on Oct 1, 2022.
- **Strategies:**
  - charge at 6 PM (what a car does by default);
  - charge nonstop from 11 PM (a schedule set in the car);
  - SPARC: the Pi's planner in day-ahead mode, which plans once at plug-in;
  - perfect hindsight (cheapest hours knowing every real price, only possible for the hourly rate).
- **Why one plan per night is enough:** every day-ahead price for the night is published before 6 PM, so the
  Pi's 5-minute replans repeat the same plan.
- **Prices** are all-in ¢/kWh for one extra kWh: energy charge plus every per-kWh rider, before tax. Monthly
  customer charges don't change with charging and are left out.
  - NIPSCO uses its real rate history night by night.
  - Other utilities use their November 2026 rates on every night, as the ComEd study does with 2026
    delivery rates.

### The hourly rate NIPSCO could offer

The hourly rate here is made up for this study: NIPSCO does not offer it.
- **Each hour's price** = Rate 611's all-in price + (that hour's MISO real-time price at NIPSCO's load
  zone, `NIPS.NIPS`, − that month's average real-time price).
- **Revenue-neutral:** a home using power evenly through the month pays what it pays on Rate 611.
- **What SPARC plans with:** MISO's day-ahead prices, published the afternoon before. It is billed at the
  real-time prices.
- **Conservative:** the month's average is a simple average of hours. A load-weighted average would be a
  little higher and would make the savings slightly larger.

## 1. NIPSCO: today's flat rate vs an hourly rate with SPARC

¢/kWh. "SPARC saves" is against Rate 611. "vs 6 PM" and "vs 11 PM" compare SPARC with charging on the same
hourly rate without SPARC.

| Dataset | Nights | kWh | Rate 611 (any time) | Hourly, 6 PM | Hourly, 11 PM | **Hourly + SPARC** | Hindsight | SPARC saves | vs 6 PM | vs 11 PM |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| TeslaMate car, Sep 2024 – Oct 2026 | 653 | 9,262 | 20.35 ($1,885) | 24.56 | 19.56 | **19.00** | 18.40 | $125 · 6.6% | 22.6% | 2.8% |
| Car 1, Model X LR, Oct 2022 – Oct 2026 | 1,355 | 31,261 | 18.23 ($5,699) | 20.17 | 17.42 | **17.07** | 16.66 | $363 · 6.4% | 15.4% | 2.0% |
| Car 2, Model Y LR, Jun 2024 – Oct 2026 | 562 | 6,695 | 19.65 ($1,316) | 22.10 | 18.96 | **18.47** | 17.74 | $79 · 6.0% | 16.4% | 2.6% |
| Car 3, Model 3 LR, Apr – Jul 2026 | 63 | 435 | 21.24 ($92) | 25.54 | 20.69 | **19.51** | 19.19 | $8 · 8.1% | 23.6% | 5.7% |
| Car 4, Model 3 SR, Oct 2025 – Oct 2026 | 203 | 3,313 | 21.59 ($715) | 26.17 | 20.49 | **19.95** | 19.17 | $54 · 7.6% | 23.8% | 2.6% |
| Norwegian homes, 2025 | 27,895 | 447,702 | 20.26 ($90,722) | 22.72 | 19.41 | **19.14** | 18.74 | $5,025 · 5.5% | 15.7% | 1.4% |

All datasets together, by year:

| Year | kWh | Rate 611 | Hourly + SPARC | SPARC saves | For 3,600 kWh a year |
|---|---:|---:|---:|---:|---:|
| 2022 (Oct–Dec) | 2,353 | 16.40 | 14.33 | 2.07¢ · 12.6% | $75 |
| 2023 | 8,405 | 15.84 | 14.91 | 0.93¢ · 5.8% | $33 |
| 2024 | 10,162 | 17.33 | 16.54 | 0.78¢ · 4.5% | $28 |
| 2025 | 463,540 | 20.26 | 19.12 | 1.13¢ · 5.6% | $41 |
| 2026 (to Oct) | 14,209 | 21.53 | 20.07 | 1.46¢ · 6.8% | $53 |

- **What the hourly rate rewards:** NIPSCO's wholesale prices average about $28/MWh at 2 AM against
  $60–69/MWh at 5–7 PM (Oct 2022 – Nov 2026). Charging at 6 PM lands in that peak, and SPARC moves it to
  the overnight dip.
- **A fixed 11 PM schedule gets most of the way there:** SPARC adds only 1.4–5.7% more by choosing the
  cheapest hours each night.
- **Some nights SPARC loses:** on 6–11% of nights (by dataset) it paid more than charging at 6 PM would have. It plans on
  day-ahead prices, and real-time prices sometimes spike (up to $7,525/MWh on one hour in Sep 2026).
- **Eastern-time NIPSCO homes** (Elkhart, St. Joseph and others) plug in at 6 PM Eastern, which is 5 PM
  Central, the top of MISO's evening peak. Charging at plug-in would cost them more, and SPARC would save
  more than the 6 PM column shows.

## 2. Indiana's other utilities: real rates and programs open today

¢/kWh over all six datasets together (498,669 kWh). The yearly figure is for a car charging 3,600 kWh a
year at home.

| Utility · program | Open now? | Standard rate | Charge at 6 PM | From 11 PM | **+ SPARC** | SPARC saves vs standard |
|---|---|---:|---:|---:|---:|---:|
| NIPSCO Rate 611 | the only option | 20.14 | 20.14 | 20.14 | **20.14** | $0 |
| NIPSCO hourly, MISO-based (§1) | **not offered** | 20.14 | 22.61 | 19.29 | **19.01** | 5.6% · $41/yr |
| Duke Energy Indiana, Rate RS-TOU | yes, whole home | 12.55 | 21.21 | 12.93 | **9.03** | 28% · $127/yr |
| I&M, Tariff RS-TOD | yes, whole home | 14.14 | 17.55 | 9.28 | **9.28** | 34% · $175/yr |
| I&M, Charge Sync Rewards ($8 a month for charging 11 PM–6 AM) | yes, not for solar customers on EDG | 14.14 | no credit | — | **credit every month** | $96/yr |
| AES Indiana, EV Charging Rewards (5¢/kWh for 10 PM–6 AM, capped at $100 a year) | yes | 16.03 (estimate) | 15.90 | — | **cap reached** | $100/yr + $150 once |
| CenterPoint South, TimeWise pilot | full, waitlist | 21.36 | 21.71 | 19.38 | **19.38** | 9% · $71/yr |

**What each one needs:**
- **Duke:**
  - Only midnight–4 AM is cheap, or 1–5 AM on the clock during daylight saving time.
  - Duke's regular off-peak price (14.5¢) is higher than its standard rate's top block (12.55¢).
  - So a fixed 11 PM schedule loses money, and charging at 6 PM costs 69% more. SPARC finds the 4 cheap
    hours each night.
- **I&M RS-TOD:**
  - Everything outside 7 AM–9 PM on weekdays is off-peak, so a fixed 11 PM schedule does as well as SPARC.
  - Charging at 6 PM costs 24% more than the standard rate (weekday evenings are on-peak until 9 PM).
- **Credit programs** (I&M Charge Sync, AES Rewards) keep the standard rate and pay for off-peak charging.
  - Charging at 6 PM earns almost nothing.
  - SPARC kept every night inside the window, except 18 of 2,241 household-months whose nights needed
    more than 80 kWh.
- **Whole-home rates** (Duke, I&M RS-TOD, CenterPoint) reprice the whole house, not just the car.
  - For I&M RS-TOD, with a home using 900 kWh a month plus 300 kWh for the car: the switch pays only if
    less than about **53%** of the home's other use falls on weekdays 7 AM–9 PM (40% without the car).
  - Those hours are 42% of the week. Check your smart meter's hourly data before switching.
- **What a NIPSCO time-of-use rate could be worth:** a rate with I&M's off-peak discount (34%) at NIPSCO's
  price level would be worth about $260 a year for a 3,600 kWh car. That's arithmetic on a rate NIPSCO
  doesn't have, not a replay.

## 3. Solar homes on NIPSCO

- **Export credit:** Indiana's Excess Distributed Generation rule (for systems connected after net metering
  closed, by July 1, 2022 at the latest) credits exported solar
  at 1.25 × the average MISO price. NIPSCO's Rider 689 pays **4.97¢/kWh** in 2026.
- **Netting is instantaneous:** solar used in the home at the moment it's produced offsets grid power at
  21–24¢. Anything exported earns 4.97¢.
- **What it's worth:** every kWh the car takes straight from the panels saves **16.2¢** (July 2026 rate)
  to **18.8¢** (November 2026 rate).
- **Example (an assumption, not a replay):** a car taking 900 kWh a year from the panels on weekends or
  work-from-home days would save $146–169 a year. That's more than any NIPSCO hourly-rate saving above.
- **Not in SPARC yet:** this needs daytime charging that follows the panels.
- **I&M exception:** Charge Sync Rewards is not open to EDG customers.

## Caveats

- **Car 1's 2022 nights:** 92 nights (Jun–Sep 2022) are left out because MISO's public market reports
  start on Oct 1, 2022.
- **NIPSCO rate history:**
  - It matches the IURC July bill surveys to the cent for 2022 and 2024–2026, and NIPSCO's own Summary of
    Charges for Jun–Dec 2026. May–Jul 2023 differs from the IURC survey by 0.13¢ (a rider's sign).
  - Feb 2024 assumes the second step of the 2023 rate case began Feb 1, not Mar 1.
  - The opt-in Green Power rider is left out.
- **Other utilities' riders** are inferred from the IURC 2026 bill survey and assumed to be the same on
  their time-of-use rates.
  - AES's standard price is an estimate after its July 2026 rate case.
  - Duke's holidays follow its tariff: all 24 hours are off-peak, discount hours included.
  - CenterPoint's critical-peak events are left out.
- **Credits:** AES's $100 cap and I&M's $8 a month are applied per household per year or month. Each
  Norwegian user counts as one household.
- **11 PM baseline:** as in the ComEd study, it charges nonstop until done. Two huge Norwegian nights
  (143.75 kWh) run past 7 AM, so those two nights flatter the 11 PM baseline.
- **Time zone:** all nights use Chicago time. The other utilities' hours are read as the household's own
  clock.

## Sources

**NIPSCO:**
- **Rates and riders:**
  - [Rate 611](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/2025-to-current/rate-611.pdf)
  - [Rate 511](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/2023-to-current/rate-511.pdf)
  - [Rate 811](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/2020-current-rates/table-of-contents/811.pdf?sfvrsn=d6554751_8)
  - [FAC history](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/2025-to-current/historical-appendix-b-fac-factors.pdf?sfvrsn=8cd6fe51_12)
    and the other tracker appendices (C, F, G, J, K, L) in the same folder
  - [Summary of Charges](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/2025-to-current/historical-summary-of-charges.pdf?sfvrsn=f56cf451_9)
  - [IURC 2026 residential bill survey](https://www.in.gov/iurc/files/2026-Electric-Residential-Bill-Survey_Update_7.28.26.pdf)
  - [Rider 689 (EDG)](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/2025-to-current/rider-689.pdf)
- **Rate cases:**
  - [Cause 45772 order](https://www.in.gov/iurc/files/ord_45772_080223.pdf)
  - [Cause 46120 order](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/46120_june-26-2025-rate-case-order.pdf)
- **EV and time-of-use:**
  - [NIPSCO EV page](https://www.nipsco.com/services/electric-vehicles) ("not offering any credit or
    rebate programs")
  - [2024 IRP, meeting 3](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/irp/2024-irp-stakeholder-advisory-meeting-3.pdf?sfvrsn=72e8e751_6)
    (time-of-use modeled from 2030)
  - [Rider 685, IN-Charge](https://www.nipsco.com/docs/librariesprovider11/rates-and-tariffs/electric-rates/2011-to-2016/table-of-contents/rider-685.pdf?sfvrsn=12ef7f51_3)

**MISO:**
- [Market reports](https://docs.misoenergy.org/marketreports/): daily `YYYYMMDD_da_expost_lmp.csv` and
  `YYYYMMDD_rt_lmp_final.csv`, plus the 2022 Oct–Dec quarterly archives.
- Node `NIPS.NIPS` (NIPSCO load zone). Hours are labelled hour-ending EST and converted to UTC hour starts.
  Saved in `data/`.

**Other utilities:**
- **Duke:**
  - [Tariff 6.5 RS-TOU](https://www.duke-energy.com/-/media/pdfs/for-your-home/rates/electric-in/iurc-16/tariff-no-06-5-optional-rate-rs-time-of-use-svc.pdf)
  - [Tariff 6 RS](https://www.duke-energy.com/-/media/pdfs/for-your-home/rates/electric-in/iurc-16/tariff-no-06-rate-rs-residential-electric-svc.pdf)
- **I&M:**
  - [Tariff book, Oct 28, 2026](https://www.indianamichiganpower.com/lib/docs/ratesandtariffs/Indiana/IM_IN_TB_20_10-28-2026v1.pdf)
    (RS, RS-TOD, RS-PEV2)
  - [Charge Sync Rewards](https://www.indianamichiganpower.com/clean-energy/electric-cars/charge-at-home-indiana)
- **AES:**
  - [Residential rates, Cause 46258](https://www.aesindiana.com/sites/aesvault.com/files/2026-07/Residential-Rates-46258-Effective-07-27-26.pdf)
  - [Rider sheet, Oct 29, 2026](https://www.aesindiana.com/sites/aesvault.com/files/2026-11/10-29-26%20Contract%20Rider%20Sheet%20Updated.pdf)
  - [EV Charging Rewards](https://www.aesindiana.com/home-ev-charging-rewards)
- **CenterPoint:**
  - [TimeWise](https://www.centerpointenergy.com/en-us/savings-solutions/energy-efficiency/timewise)
  - [Tariff](https://assets.centerpointenergy.com/api/public/content/centerpoint-energy-indiana-south-electric-tariff.pdf?v=8415e931)
- **Territories:** [IURC service-territory layer](https://gisdata.in.gov/server/rest/services/Hosted/IURC_Prod_Boundaries_View/FeatureServer/0)

## Reproduce

Python 3.9 or newer, from the repository root, with the sparc-pi checkout next to this one (as for
`sparc-live-replay`):

```sh
python3 results/nipsco-replay/replay_nipsco.py
```

About 40 seconds for all six datasets.

| File | What it holds |
|---|---|
| `engine.py` | Nights, strategies (6 PM, 11 PM, SPARC via the Pi's `make_plan`, hindsight), billing |
| `tariffs.py` | Every rate above, with its source noted |
| `replay_nipsco.py` | Runs every dataset under every rate; writes `out/` |
| `out/summary.json` | Totals, ¢/kWh and credits per dataset |
| `out/<dataset>.csv` | One row per night, $ per scenario (`norway.csv` is not committed; rebuild it) |
| `data/miso-nipsco-2022-10-01-to-2026-11-29.json` | MISO hourly day-ahead and real-time prices at `NIPS.NIPS` |
