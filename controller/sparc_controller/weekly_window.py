"""The weekly routine's next night, planned with real ComEd prices.

Each charging day becomes one window, the same way an Apple Calendar sleep event does. The window
opens WINDOW_HOURS before the car must be ready and the car must be ready 30 minutes before you
leave. Inside it the price planner picks the cheapest hours, for the virtual car or the active
Tesla alike. A one-time "leave at" (today) replaces the next weekly night.

Pure functions: no clock, file or network.
"""
from __future__ import annotations

from copy import deepcopy
from datetime import datetime, timedelta, timezone

from .app_test import CHICAGO, local_instant, smart_plan_enabled

WINDOW_HOURS = 10
READY_BUFFER_MINUTES = 30


def _instant(value) -> datetime:
    return datetime.fromisoformat(str(value).replace('Z', '+00:00')).astimezone(timezone.utc)


def planned_elsewhere(settings: dict) -> bool:
    """Apple Calendar or a running nightly campaign sets the nights instead of the weekly routine."""
    return bool((settings.get('sleepCalendar') or {}).get('enabled') or (settings.get('campaign') or {}).get('enabled'))


def next_departure(settings: dict, now: datetime):
    """(departure, target) of the next night the weekly routine plans, or None."""
    weekly = settings.get('weekly') or {}
    if not weekly.get('enabled') or weekly.get('mode') != 'smart' or not weekly.get('days') or planned_elsewhere(settings):
        return None
    today = settings.get('today')
    if isinstance(today, dict):
        try:
            departure = _instant(today['departure'])
            if departure > now:
                return departure, today['targetPercent']
        except (KeyError, TypeError, ValueError):
            pass
    first = now.astimezone(CHICAGO).date()
    for offset in range(9):
        day = first + timedelta(days=offset)
        if day.isoweekday() in weekly['days']:
            departure = local_instant(day, weekly['departureMinutes'])
            if departure > now:
                return departure, weekly['targetPercent']
    return None


def next_window(settings: dict, now: datetime) -> dict | None:
    found = next_departure(settings, now)
    if found is None:
        return None
    departure, target = found
    start = departure - timedelta(minutes=READY_BUFFER_MINUTES) - timedelta(hours=WINDOW_HOURS)
    night = start.astimezone(CHICAGO).date().isoformat()
    return {'sessionId': 'weekly-' + night, 'nightDate': night, 'target': target,
            'start': start.astimezone(CHICAGO).isoformat(), 'departure': departure.astimezone(CHICAGO).isoformat()}


def apply_window(settings: dict, now: datetime, *, battery: float, car: str) -> dict:
    """Return an updated copy only when the weekly routine's next night changes; otherwise `settings` itself.

    A night set another way (Apple Calendar, the campaign, or an edit of just tonight) keeps tonight.
    Turning the routine off removes the night it planned, so the routine stops charging."""
    now = now.astimezone(timezone.utc)
    old = settings.get('overnightRun') or {}
    owned = bool(old.get('weeklyOwned'))
    window = next_window(settings, now)
    if window is None:
        if not owned:
            return settings
        result = deepcopy(settings)
        result.pop('overnightRun', None)
        result.pop('smartChargePlan', None)
        return result
    if owned and (old.get('sessionId'), old.get('start'), old.get('departure'), old.get('targetBatteryPercent'), old.get('car')) \
            == (window['sessionId'], window['start'], window['departure'], window['target'], car):
        return settings
    if not owned and smart_plan_enabled(settings, now):
        return settings
    same = owned and old.get('sessionId') == window['sessionId']
    result = deepcopy(settings)
    if not same:
        # A new night: its own ledger, and yesterday's Pause or End no longer applies.
        if car == 'virtual' and isinstance(result.get('virtualCarState'), dict):
            result['virtualCarState'].update(energyKWh=0.0, cost=0.0, immediateCost=0.0, energyByHour={})
        result['appTestControl'] = {'manualState': None, 'manualUntil': None}
    result['overnightRun'] = {
        'weeklyOwned': True, 'sessionId': window['sessionId'], 'nightDate': window['nightDate'], 'car': car,
        'start': window['start'], 'departure': window['departure'], 'targetBatteryPercent': window['target'],
        'initialBatteryPercent': old.get('initialBatteryPercent', battery) if same else battery,
        'strategy': 'day_ahead_live', 'screenSleepMinutes': 5, 'readyBufferMinutes': READY_BUFFER_MINUTES,
        'updatedAt': now.isoformat()}
    result.pop('smartChargePlan', None)
    return result
