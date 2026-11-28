"""The nightly routine runs a real Tesla exactly as it runs the virtual car.

The schedule, the price plan and the owner's Charge now / Pause / End holds all come
from app_test, unchanged. Only the battery is different: it is the Tesla's last reading
instead of a simulated one, with that car's own size and charging power.

Pure functions: no clock, file or network. connections_service sends the commands,
through the same guarded path as a tap on Start or Stop.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
import math

from .app_test import AppTestControl, VIRTUAL_EFFICIENCY, smart_intervals, smart_plan_enabled, utc_string

UTC = timezone.utc
HOME_POWER_KW = 11.5  # a home Wall Connector; a measured charging power replaces it
DEFAULT_CAPACITY_KWH = 100.0
# Usable pack size by the model letter in the VIN (position 4).
CAPACITY_KWH = {'S': 100.0, 'X': 100.0, '3': 75.0, 'Y': 75.0, 'C': 123.0}
LOOK_MODELS = {'models': 'S', 'modelx': 'X', 'model3': '3', 'modely': 'Y', 'cybertruck': 'C',
               'lychee': 'S', 'tamarind': 'X'}
MODEL_NAMES = {'S': 'Model S', 'X': 'Model X', '3': 'Model 3', 'Y': 'Model Y', 'C': 'Cybertruck'}
RETRY_AFTER = timedelta(minutes=15)  # after a command the car or Tesla refused
TARGET_READ_SPACING = timedelta(minutes=3)


def model_letter(vehicle: dict | None) -> str | None:
    """S, X, 3, Y or C, from the car's reported type, else from its VIN."""
    vehicle = vehicle or {}
    look = (vehicle.get('look') or {}).get('carType')
    if isinstance(look, str) and look.lower() in LOOK_MODELS:
        return LOOK_MODELS[look.lower()]
    vin = vehicle.get('vin')
    if isinstance(vin, str) and len(vin) == 17 and vin[3] in CAPACITY_KWH:
        return vin[3]
    return None


def capacity_kwh(vehicle: dict | None) -> float:
    return CAPACITY_KWH.get(model_letter(vehicle), DEFAULT_CAPACITY_KWH)


def power_kw(reading: dict | None) -> float:
    """The car's measured charging power while it charges, else a home charger's."""
    reading = reading or {}
    measured = reading.get('powerKW')
    if reading.get('state') == 'charging' and type(measured) in (int, float) and math.isfinite(measured) and 1 <= measured <= 250:
        return float(measured)
    return HOME_POWER_KW


class TeslaRoutine(AppTestControl):
    """app_test's routine with one car's battery size and charging power."""

    def __init__(self, clock, pricing=None, *, capacity=DEFAULT_CAPACITY_KWH, power=HOME_POWER_KW):
        super().__init__(clock, pricing)
        self.capacity, self.power = float(capacity), float(power)

    def remaining_seconds(self, settings, now, battery):  # replaces app_test's simulated car constants
        from .app_test import schedule_goal
        goal = schedule_goal(settings, now)
        target = goal.target if goal else settings['weekly']['targetPercent']
        energy = max(0.0, target - battery) / 100 * self.capacity
        return energy / (self.power * VIRTUAL_EFFICIENCY) * 3600


def car_model(reading: dict | None) -> dict:
    """The routine's car model, from a Tesla reading. An unknown cable state never blocks the routine;
    the car itself still refuses to charge unplugged."""
    reading = reading or {}
    battery = reading.get('batteryPercent')
    battery = float(battery) if type(battery) in (int, float) and math.isfinite(battery) else 0.0
    return {'batteryPercent': min(100.0, max(0.0, battery)), 'pluggedIn': reading.get('pluggedIn') is not False,
            'energyKWh': 0.0, 'cost': 0.0, 'immediateCost': 0.0}


def working_settings(settings: dict, reading: dict | None) -> dict:
    return dict(settings, virtualCarEnabled=True, virtualCarState=car_model(reading))


def desired(routine: TeslaRoutine, settings: dict, now: datetime, reading: dict | None):
    """(state, goal) the routine wants for this car now: 'charging' means the car should charge."""
    state, goal = routine.state_at(working_settings(settings, reading), now)
    held, until = routine.control_state(settings)
    if state == 'waiting' and held == 'charging' and (until is None or now < until):
        # The routine keeps the virtual car inside its window even after Charge now. A real car the owner
        # just told to charge keeps charging (to the target), whatever the window.
        state = 'charging'
    return state, goal


def shown_state(routine: TeslaRoutine, settings: dict, now: datetime, reading: dict | None) -> str:
    """What the screens show, from what the car is really doing."""
    reading = reading or {}
    state, goal = desired(routine, settings, now, reading)
    target = goal.target if goal else settings['weekly']['targetPercent']
    held, until = routine.control_state(settings)
    if until is not None and now >= until:
        held = None
    if reading.get('pluggedIn') is False or reading.get('state') == 'unplugged':
        return 'unplugged'
    if reading.get('state') == 'charging':
        return 'charging'
    if reading.get('state') == 'complete' or car_model(reading)['batteryPercent'] >= target - 1e-8:
        return 'complete'
    if held == 'paused':
        return 'paused'
    return 'waiting'


def minutes_to(routine: TeslaRoutine, settings: dict, now: datetime, reading: dict | None) -> int:
    seconds = routine.remaining_seconds(settings, now, car_model(reading)['batteryPercent'])
    return int(math.ceil(seconds / 60))


def target_reached_at(routine: TeslaRoutine, settings: dict, now: datetime, reading: dict | None) -> datetime | None:
    """When a charging car should reach the routine's target, from its last reading."""
    reading = reading or {}
    if reading.get('state') != 'charging':
        return None
    try:
        observed = datetime.fromisoformat(str(reading['updatedAt']).replace('Z', '+00:00')).astimezone(UTC)
    except (KeyError, ValueError):
        return None
    return observed + timedelta(seconds=routine.remaining_seconds(settings, now, car_model(reading)['batteryPercent']))


def snapshot_fields(routine: TeslaRoutine, settings: dict, now: datetime, reading: dict | None) -> dict:
    """The routine's part of the Tesla snapshot, in the same fields as the virtual car's."""
    state, goal = desired(routine, settings, now, reading)
    shown = shown_state(routine, settings, now, reading)
    target = goal.target if goal else settings['weekly']['targetPercent']
    ready = goal.ready_by if goal else now
    start = max(now, goal.window_start if goal else now)
    remaining = routine.remaining_seconds(settings, now, car_model(reading)['batteryPercent'])
    result = {'targetPercent': target, 'readyBy': utc_string(ready), 'windowStart': utc_string(start),
              'windowEnd': utc_string(start + timedelta(seconds=remaining)),
              'remainingMinutes': 0 if shown == 'complete' else min(10080, int(math.ceil(remaining / 60))),
              'scheduleAvailable': True, 'manualOnly': False, 'routine': True}
    if smart_plan_enabled(settings, now):
        plan = settings.get('smartChargePlan') or {}
        pending = [(begins, finishes) for begins, finishes in smart_intervals(settings) if finishes > now]
        result.update({'smartCharging': True, 'plannerReason': plan.get('reason', 'Awaiting first plan'),
                       'plannerFeasible': plan.get('feasible', True),
                       'plannedFinishAt': utc_string(pending[-1][1]) if pending else None,
                       'nextChargeAt': utc_string(max(now, pending[0][0])) if pending else None})
        if pending:
            result['windowStart'] = utc_string(max(now, pending[0][0]))
            result['windowEnd'] = utc_string(pending[-1][1])
    return result


HOLDS = {'charge_now': 'charge_now', 'resume': 'resume', 'pause': 'pause', 'end': 'end'}


def hold_for(operation: str, command: str) -> str | None:
    """The app_test hold an owner's tap sets, so the routine never undoes it.

    A Start from a phone is Charge now; a Stop is End: no more automatic charging until the morning."""
    if operation in HOLDS:
        return HOLDS[operation]
    if operation == 'tesla_command':
        return {'charge_start': 'charge_now', 'charge_stop': 'end'}.get(command)
    return None
