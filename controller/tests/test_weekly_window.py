"""The weekly routine plans each night with real prices, for the virtual car and a Tesla alike (fake Fleet API only)."""
from datetime import datetime, timedelta
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from sparc_controller.app_test import schedule_goal, smart_plan_enabled
from sparc_controller.history import HistoryStore
from sparc_controller.weekly_window import apply_window, next_window
import test_tesla_routine as routine_tests

at = routine_tests.at
FRIDAY_NIGHT = at('2026-11-27T21:00:00-06:00')


def settings(**weekly):
    return {'weekly': dict({'targetPercent': 80, 'departureMinutes': 420, 'days': [1, 2, 3, 4, 5], 'enabled': True,
                            'mode': 'smart', 'fixedStartMinutes': 1320}, **weekly),
            'today': None, 'virtualCarEnabled': True,
            'virtualCarState': {'batteryPercent': 40.0, 'pluggedIn': True, 'energyKWh': 5.0, 'cost': 0.3,
                                'immediateCost': 0.4, 'energyByHour': {'x': 5.0}},
            'appTestControl': {'manualState': 'paused', 'manualUntil': None}}


class WeeklyWindowTests(unittest.TestCase):
    def test_each_charging_day_is_a_night_that_ends_half_an_hour_before_you_leave(self):
        # Friday night, weekdays only: the next night is Sunday night, ready 6:30 for a Monday 7:00 departure.
        window = next_window(settings(), FRIDAY_NIGHT)
        self.assertEqual(window['sessionId'], 'weekly-2026-11-29')
        self.assertEqual(at(window['start']), at('2026-11-29T20:30:00-06:00'))
        self.assertEqual(at(window['departure']), at('2026-11-30T07:00:00-06:00'))
        self.assertEqual(window['target'], 80)
        # Every day: tonight, already open.
        tonight = next_window(settings(days=[1, 2, 3, 4, 5, 6, 7], targetPercent=90), FRIDAY_NIGHT)
        self.assertEqual((tonight['sessionId'], at(tonight['departure']), tonight['target']),
                         ('weekly-2026-11-27', at('2026-11-28T07:00:00-06:00'), 90))

    def test_a_one_time_leave_time_replaces_the_next_night(self):
        value = dict(settings(), today={'targetPercent': 100, 'departure': '2026-11-28T15:00:00+00:00'})
        window = next_window(value, FRIDAY_NIGHT)
        self.assertEqual((at(window['departure']), window['target']), (at('2026-11-28T09:00:00-06:00'), 100))

    def test_calendar_a_running_campaign_a_fixed_start_or_off_plan_no_weekly_night(self):
        for value in (settings(enabled=False), settings(mode='fixed'), settings(days=[]),
                      dict(settings(), sleepCalendar={'enabled': True}), dict(settings(), campaign={'enabled': True})):
            self.assertIsNone(next_window(value, FRIDAY_NIGHT))
        # A paused or finished campaign no longer plans nights.
        self.assertIsNotNone(next_window(dict(settings(), campaign={'enabled': False}), FRIDAY_NIGHT))

    def test_a_new_night_starts_its_own_ledger_and_clears_yesterdays_hold(self):
        value = settings(days=[1, 2, 3, 4, 5, 6, 7])
        armed = apply_window(value, FRIDAY_NIGHT, battery=40.0, car='virtual')
        night = armed['overnightRun']
        self.assertTrue(night['weeklyOwned'])
        self.assertEqual((night['strategy'], night['readyBufferMinutes'], night['initialBatteryPercent'], night['car']),
                         ('day_ahead_live', 30, 40.0, 'virtual'))
        self.assertEqual(armed['virtualCarState']['energyKWh'], 0.0)
        self.assertEqual(armed['virtualCarState']['batteryPercent'], 40.0)
        self.assertIsNone(armed['appTestControl']['manualState'])
        self.assertIs(apply_window(armed, FRIDAY_NIGHT + timedelta(minutes=5), battery=55.0, car='virtual'), armed)
        # The price plan takes this night: ready 30 minutes before you leave.
        self.assertTrue(smart_plan_enabled(armed, FRIDAY_NIGHT))
        goal = schedule_goal(armed, FRIDAY_NIGHT)
        self.assertEqual((goal.target, goal.ready_by), (80, at('2026-11-28T06:30:00-06:00')))

    def test_editing_tonight_keeps_its_starting_battery_and_the_owners_hold(self):
        armed = apply_window(settings(days=[1, 2, 3, 4, 5, 6, 7]), FRIDAY_NIGHT, battery=40.0, car='tesla')
        armed['appTestControl'] = {'manualState': 'paused', 'manualUntil': None}
        changed = apply_window(dict(armed, weekly=dict(armed['weekly'], targetPercent=90)), FRIDAY_NIGHT,
                               battery=55.0, car='tesla')
        self.assertEqual(changed['overnightRun']['targetBatteryPercent'], 90)
        self.assertEqual(changed['overnightRun']['initialBatteryPercent'], 40.0)
        self.assertEqual(changed['appTestControl']['manualState'], 'paused')

    def test_a_tesla_night_never_touches_the_virtual_car_or_its_history(self):
        value = settings(days=[1, 2, 3, 4, 5, 6, 7])
        armed = apply_window(value, FRIDAY_NIGHT, battery=62.0, car='tesla')
        self.assertEqual(armed['virtualCarState'], value['virtualCarState'])
        self.assertEqual(armed['overnightRun']['initialBatteryPercent'], 62.0)
        with tempfile.TemporaryDirectory() as folder:
            store = HistoryStore(Path(folder), log_root=Path(folder) / 'logs', clock=lambda: FRIDAY_NIGHT)
            self.assertIsNone(store._live(armed, FRIDAY_NIGHT, {}))
            self.assertIsNotNone(store._live(apply_window(value, FRIDAY_NIGHT, battery=40.0, car='virtual'), FRIDAY_NIGHT, {}))

    def test_turning_the_routine_off_removes_its_night(self):
        armed = apply_window(settings(days=[1, 2, 3, 4, 5, 6, 7]), FRIDAY_NIGHT, battery=40.0, car='virtual')
        armed['smartChargePlan'] = {'intervals': []}
        off = apply_window(dict(armed, weekly=dict(armed['weekly'], enabled=False)), FRIDAY_NIGHT, battery=40.0, car='virtual')
        self.assertNotIn('overnightRun', off)
        self.assertNotIn('smartChargePlan', off)

    def test_a_night_planned_another_way_keeps_tonight(self):
        calendar_night = {'calendarOwned': True, 'start': '2026-11-27T22:00:00-06:00', 'departure': '2026-11-28T06:00:00-06:00',
                          'targetBatteryPercent': 70, 'initialBatteryPercent': 40, 'strategy': 'day_ahead_live'}
        value = dict(settings(days=[1, 2, 3, 4, 5, 6, 7]), overnightRun=calendar_night)
        self.assertIs(apply_window(value, FRIDAY_NIGHT, battery=40.0, car='virtual'), value)
        # Once that night is over, the weekly routine plans the next one.
        later = at('2026-11-28T08:00:00-06:00')
        self.assertTrue(apply_window(value, later, battery=40.0, car='virtual')['overnightRun']['weeklyOwned'])


class WeeklyTeslaTests(unittest.IsolatedAsyncioTestCase):
    """The fixture's campaign runs night 1 (22:00 to 07:00 Chicago); the test starts at 23:00 that night."""
    make_service = routine_tests.TeslaRoutineTests.make_service
    make_channels = routine_tests.TeslaRoutineTests.make_channels
    request = routine_tests.TeslaRoutineTests.request
    body = routine_tests.TeslaRoutineTests.body
    ready_tesla = routine_tests.TeslaRoutineTests.ready_tesla
    asyncSetUp = routine_tests.TeslaRoutineTests.asyncSetUp
    use_tesla = routine_tests.TeslaRoutineTests.use_tesla
    commands = routine_tests.TeslaRoutineTests.commands

    def weekly(self, **changes):
        return dict({'targetPercent': 80, 'departureMinutes': 420, 'days': [1, 2, 3, 4, 5, 6, 7], 'enabled': True,
                     'mode': 'smart', 'fixedStartMinutes': 1320}, **changes)

    async def test_saving_the_weekly_routine_replaces_the_campaign_and_runs_the_tesla(self):
        await self.use_tesla()
        self.assertTrue(self.service.settings['campaign']['enabled'])
        saved = await self.request('a', 'set_weekly', self.weekly())
        self.assertTrue(saved['ok'], saved)
        self.assertFalse(self.service.settings['campaign']['enabled'])
        night = self.service.settings['overnightRun']
        self.assertEqual((night['weeklyOwned'], night['car'], night['targetBatteryPercent']), (True, 'tesla', 80))
        self.assertEqual(at(night['departure']), at('2026-11-06T07:00:00-06:00'))
        # Inside tonight's window the routine starts the car, and both screens show the weekly night.
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        snap = self.service.tesla_snapshot()
        self.assertEqual((snap['state'], snap['targetPercent'], snap['readyBy']), ('charging', 80, '2026-11-06T12:30:00Z'))
        self.assertEqual(self.service.display_state()['overnight']['sessionId'], 'weekly-2026-11-05')

    async def test_turning_the_weekly_routine_off_stops_only_sparcs_own_charge(self):
        await self.use_tesla()
        await self.request('a', 'set_weekly', self.weekly())
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        off = await self.request('a', 'set_weekly', self.weekly(enabled=False))
        self.assertTrue(off['ok'], off)
        self.assertNotIn('overnightRun', self.service.settings)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_stop')
        self.assertEqual(self.commands(), ['charge_start', 'charge_stop'])

    async def test_a_charge_already_running_when_the_routine_is_saved_is_run_by_the_routine(self):
        self.fleet.car = 'charging'  # plugged in before the routine was saved; the car began by itself
        await self.use_tesla()
        saved = await self.request('a', 'set_weekly', self.weekly())
        self.assertTrue(saved['ok'], saved)
        # The plan wants charging now, so the car just keeps charging.
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])
        # Once the routine no longer wants it (here: at the 80% target), SPARC stops the charge it took over.
        self.battery = 80
        await self.service.tesla.charge_state()
        self.now += timedelta(minutes=10)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_stop')
        self.assertEqual(self.commands(), ['charge_stop'])

    async def test_after_a_restart_the_routine_checks_the_key_and_reads_the_car_by_itself(self):
        await self.use_tesla()
        await self.request('a', 'set_weekly', self.weekly())
        fleet = self.fleet
        # A restart forgets Tesla's key answer and the last reading.
        fleet.state.update(commandsReady=False, keyPaired=None)
        fleet.state.pop('chargeState', None)
        original = fleet.check_readiness

        async def readiness():
            fleet.state['keyPaired'] = True
            return await original()
        fleet.check_readiness = readiness
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        self.assertIn(('check_readiness', None), fleet.calls)

    async def test_a_charge_outside_any_night_is_still_left_alone(self):
        self.fleet.car = 'charging'
        await self.use_tesla()
        await self.request('a', 'set_weekly', self.weekly())
        self.now = at('2026-11-06T09:00:00-06:00')  # after the morning's departure, before tonight's window
        self.battery = 80
        await self.service.tesla.charge_state()
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])

    def pause_for_cheaper_hours(self):
        """Make the plan pause now, as it does in pricier hours, keeping its real goal and the owner's holds."""
        from sparc_controller import tesla_routine
        real = tesla_routine.desired

        def paused(routine, settings, now, reading):
            state, goal = real(routine, settings, now, reading)
            held, _ = routine.control_state(settings)
            return (state if held else 'waiting'), goal
        changed = patch('sparc_controller.tesla_routine.desired', side_effect=paused)
        changed.start()
        self.addCleanup(changed.stop)
        return changed

    def wakes(self):
        return sum(name == 'wake' for name, _ in self.fleet.calls)

    async def test_without_permission_to_wake_the_car_the_routine_never_pauses_a_charge_it_cant_resume(self):
        await self.use_tesla()
        await self.request('a', 'set_weekly', self.weekly())
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        self.pause_for_cheaper_hours()
        self.now += timedelta(minutes=1)
        # A paused Tesla falls asleep and SPARC couldn't restart it, so it keeps charging and says why.
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), ['charge_start'])
        self.assertIn('Vehicle Commands', self.service.tesla_snapshot()['routineIssue'])
        self.assertEqual([e['event'] for e in self.service.routine_log_view()], ['charge_start', 'kept_charging'])
        self.assertTrue((self.service.state_dir/'tesla-routine-log.json').exists())
        # With the permission, the same plan pauses the car.
        self.fleet.state['permissions'] = {'location': False, 'wake': True}
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_stop')

    async def test_the_routine_wakes_a_sleeping_car_to_resume_and_at_most_three_times_a_night(self):
        self.fleet.state['permissions'] = {'location': False, 'wake': True}
        await self.use_tesla()
        await self.request('a', 'set_weekly', self.weekly())
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        pause = self.pause_for_cheaper_hours()
        self.now += timedelta(minutes=1)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_stop')
        pause.stop()
        # Paused, the car falls asleep. When the plan charges again SPARC wakes it once and starts it.
        self.fleet.asleep = True
        await self.fleet.charge_state()
        self.now += timedelta(minutes=30)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        self.assertEqual(self.wakes(), 1)
        self.assertEqual([e['event'] for e in self.service.routine_log_view()],
                         ['charge_start', 'charge_stop', 'wake', 'charge_start'])
        # The cap: after three wakes in one night SPARC asks the owner instead of waking again.
        self.fleet.car, self.fleet.asleep = 'paused', True
        await self.fleet.charge_state()
        self.service._routine_wakes = (self.service.settings['overnightRun']['sessionId'], 3)
        self.now += timedelta(minutes=20)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertIn('already woke it 3 times', self.service.tesla_snapshot()['routineIssue'])
        self.assertEqual(self.wakes(), 1)

    async def test_a_stale_charging_reading_after_sparcs_own_stop_is_read_again(self):
        self.fleet.state['permissions'] = {'location': False, 'wake': True}
        await self.use_tesla()
        await self.request('a', 'set_weekly', self.weekly())
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        pause = self.pause_for_cheaper_hours()
        self.now += timedelta(minutes=1)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_stop')
        pause.stop()
        # Tesla's answer right after Stop still said "charging"; the car has really stopped.
        self.fleet.state['chargeState']['state'] = 'charging'
        self.now += timedelta(minutes=1)
        self.assertIsNone(await self.service.follow_tesla_routine())
        # SPARC looks again once that reading is 15 minutes old, then restarts the car the next minute.
        self.now += timedelta(minutes=16)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.fleet.state['chargeState']['state'], 'paused')
        self.now += timedelta(minutes=1)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')

    async def test_the_app_is_told_whether_sparc_may_wake_the_car(self):
        self.fleet.state.update(permissions={'location': False, 'wake': True}, homeSet=False)
        await self.use_tesla()
        tesla = self.service.connections_view()['tesla']
        self.assertEqual((tesla['permissions'], tesla['homeSet']), ({'location': False, 'wake': True}, False))

    async def test_a_day_without_charging_sends_nothing(self):
        await self.use_tesla()
        # Thursday night, Monday to Wednesday only: the next night is Sunday, so nothing tonight.
        saved = await self.request('a', 'set_weekly', self.weekly(days=[1, 2, 3]))
        self.assertTrue(saved['ok'], saved)
        self.assertEqual(at(self.service.settings['overnightRun']['departure']), at('2026-11-09T07:00:00-06:00'))
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])


if __name__ == '__main__':
    unittest.main()
