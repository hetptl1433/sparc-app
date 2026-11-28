"""The nightly routine runs the active Tesla exactly as it runs the virtual car (fake Fleet API only)."""
from datetime import timedelta
import unittest

from sparc_controller.connections_service import HOLD_HOURS
from sparc_controller import tesla_routine
import test_connections_service as connections
import test_multi_app_service as fixtures

at = fixtures.at


class TeslaRoutineTests(unittest.IsolatedAsyncioTestCase):
    """Night 1 of the routine runs 22:00 to 07:00 Chicago time with an 80% target; the test starts at 23:00."""
    make_service = fixtures.MultiAppServiceTests.make_service
    make_channels = fixtures.MultiAppServiceTests.make_channels
    request = fixtures.MultiAppServiceTests.request
    body = fixtures.MultiAppServiceTests.body
    ready_tesla = connections.ConnectionsServiceTests.ready_tesla

    async def asyncSetUp(self):
        await connections.ConnectionsServiceTests.asyncSetUp(self)
        self.battery = 62
        original = self.fleet.charge_state

        async def reading():
            result = await original()
            self.fleet.state['chargeState']['batteryPercent'] = self.battery
            return dict(result, batteryPercent=self.battery)
        self.fleet.charge_state = reading

    async def use_tesla(self):
        await self.ready_tesla()
        result = await self.request('a', 'activate_connection', {'mode': 'tesla'})
        self.assertTrue(result['ok'], result)

    def commands(self):
        return [value[0] for name, value in self.fleet.calls if name == 'command']

    def reads(self):
        return sum(name == 'charge_state' for name, _ in self.fleet.calls)

    async def test_the_routine_starts_the_tesla_in_its_window_once(self):
        await self.use_tesla()
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), ['charge_start'])
        control = self.service.settings['controlState']
        self.assertEqual((control['operation'], control['clientName']), ('routine_start', 'Nightly routine'))
        # The routine's own start is not an owner's hold.
        self.assertIsNone(self.service.settings['appTestControl']['manualState'])
        # Both screens get the virtual car's fields: the routine's target and deadline, the car's own battery.
        snap = self.service.tesla_snapshot()
        self.assertEqual((snap['state'], snap['batteryPercent'], snap['targetPercent']), ('charging', 62, 80))
        self.assertTrue(snap['scheduleAvailable'])
        self.assertFalse(snap['manualOnly'])
        self.assertEqual(snap['readyBy'], '2026-11-06T13:00:00Z')  # 07:00 in Chicago
        self.assertEqual(self.service.display_state()['snapshot']['state'], 'charging')

    async def test_nothing_is_sent_before_the_window_opens(self):
        self.now = at('2026-11-05T21:00:00-06:00')
        await self.use_tesla()
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])
        self.assertEqual(self.service.tesla_snapshot()['state'], 'waiting')
        self.now = at('2026-11-05T22:01:00-06:00')
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')

    async def test_the_routine_stops_its_own_charge_at_the_target(self):
        await self.use_tesla()
        await self.service.follow_tesla_routine()
        # SPARC reads the car when it should reach 80%, not 15 minutes later, then stops it.
        self.battery = 80
        self.now += timedelta(hours=3)
        before = self.reads()
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.reads(), before + 1)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_stop')
        self.assertEqual(self.commands(), ['charge_start', 'charge_stop'])
        self.assertEqual(self.service.tesla_snapshot()['state'], 'complete')
        self.now += timedelta(minutes=5)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), ['charge_start', 'charge_stop'])

    async def test_the_routine_stops_its_own_charge_when_the_morning_deadline_comes(self):
        await self.use_tesla()
        await self.service.follow_tesla_routine()
        self.now = at('2026-11-06T06:59:00-06:00')
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.now = at('2026-11-06T07:01:00-06:00')
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_stop')

    async def test_a_charge_the_owner_started_outside_sparc_is_left_alone(self):
        self.now = at('2026-11-06T09:00:00-06:00')  # after the night: the routine wants no charging
        self.fleet.car = 'charging'
        await self.use_tesla()
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])

    async def test_the_owners_stop_holds_until_the_morning_and_charge_now_is_never_undone(self):
        await self.use_tesla()
        await self.service.follow_tesla_routine()
        stopped = await self.request('a', 'tesla_command', {'command': 'charge_stop'})
        self.assertTrue(stopped['ok'], stopped)
        self.assertEqual(self.service.settings['appTestControl']['manualState'], 'waiting')
        for _ in range(3):
            self.now += timedelta(minutes=20)
            self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), ['charge_start', 'charge_stop'])
        # Before the window, Charge now holds charging; the routine doesn't stop it.
        self.now = at('2026-11-05T21:00:00-06:00')
        self.service.settings = dict(self.service.settings, appTestControl={'manualState': None, 'manualUntil': None})
        started = await self.request('a', 'charge_now')
        self.assertTrue(started['ok'], started)
        self.assertEqual(self.service.settings['appTestControl']['manualState'], 'charging')
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), ['charge_start', 'charge_stop', 'charge_start'])

    async def test_pause_and_resume_on_the_screen_follow_the_virtual_cars_rules(self):
        await self.use_tesla()
        await self.service.follow_tesla_routine()
        paused = await self.request('a', 'pause')
        self.assertTrue(paused['ok'], paused)
        self.assertEqual(self.service.tesla_snapshot()['state'], 'paused')
        self.assertIsNone(await self.service.follow_tesla_routine())
        # Resume hands charging back to the plan, which charges now, so the routine starts the car.
        resumed = await self.request('a', 'resume')
        self.assertTrue(resumed['ok'], resumed)
        self.assertIsNone(self.service.settings['appTestControl']['manualState'])
        self.assertEqual(self.commands(), ['charge_start', 'charge_stop', 'charge_start'])

    async def test_an_unplugged_car_is_checked_every_15_minutes_and_started_when_plugged_in(self):
        self.fleet.plugged = False
        await self.use_tesla()
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])
        self.assertEqual(self.service.tesla_snapshot()['state'], 'unplugged')
        reads = self.reads()
        self.now += timedelta(minutes=10)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.reads(), reads)      # the last reading is still new
        self.now += timedelta(minutes=6)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.reads(), reads + 1)  # one look at the cable: still unplugged
        self.fleet.plugged = True
        self.now += timedelta(minutes=10)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.reads(), reads + 1)  # not again for 15 minutes
        self.now += timedelta(minutes=6)
        self.assertIsNone(await self.service.follow_tesla_routine())  # this look sees the cable
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')

    async def test_a_refused_start_says_why_and_waits_15_minutes(self):
        await self.use_tesla()
        self.fleet.at_home = False
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])
        self.assertIn("isn't at home", self.service.tesla_snapshot()['routineIssue'])
        reads = self.reads()
        self.now += timedelta(minutes=10)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.reads(), reads)
        self.fleet.at_home = True
        self.now += timedelta(minutes=6)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')
        self.assertNotIn('routineIssue', self.service.tesla_snapshot())

    async def test_a_car_already_at_the_target_is_never_started(self):
        await self.use_tesla()  # SPARC last saw 62%
        self.battery = 85       # the owner charged it since
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])
        self.assertEqual(self.service.tesla_snapshot()['state'], 'complete')
        self.now += timedelta(minutes=20)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])

    async def test_after_a_restart_the_car_is_read_once_before_the_routine_decides(self):
        await self.use_tesla()
        self.fleet.state.pop('chargeState')
        self.fleet.fail_read = True
        self.assertIsNone(await self.service.follow_tesla_routine())
        reads = self.reads()
        self.now += timedelta(minutes=1)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.reads(), reads)
        self.fleet.fail_read = False
        self.now += timedelta(minutes=15)
        self.assertEqual(await self.service.follow_tesla_routine(), 'charge_start')

    async def test_without_a_schedule_an_owners_hold_lasts_12_hours(self):
        self.now = at('2026-11-06T09:00:00-06:00')
        await self.use_tesla()
        started = await self.request('a', 'tesla_command', {'command': 'charge_start'})
        self.assertTrue(started['ok'], started)
        control = self.service.settings['appTestControl']
        self.assertEqual(control['manualState'], 'charging')
        self.assertEqual(at(control['manualUntil']), self.now + timedelta(hours=HOLD_HOURS))

    async def test_the_routine_never_touches_the_virtual_car_or_a_tesla_without_its_key(self):
        await self.ready_tesla()
        self.assertIsNone(await self.service.follow_tesla_routine())  # the virtual car is active
        self.fleet.state.update(commandsReady=False)
        await self.use_tesla()
        self.fleet.state.update(commandsReady=False)
        self.assertIsNone(await self.service.follow_tesla_routine())
        self.assertEqual(self.commands(), [])

    async def test_the_routine_and_tonight_can_be_edited_while_the_tesla_charges(self):
        await self.use_tesla()
        car = dict(self.service.settings['virtualCarState'])
        saved = await self.request('a', 'set_campaign', self.body(targetBatteryPercent=90))
        self.assertTrue(saved['ok'], saved)
        self.assertEqual(self.service.tesla_snapshot()['targetPercent'], 90)
        self.assertEqual(self.service.settings['virtualCarState'], car)

    async def test_switching_cars_clears_the_other_cars_hold(self):
        await self.use_tesla()
        await self.service.follow_tesla_routine()
        await self.request('a', 'end')
        self.assertEqual(self.service.settings['appTestControl']['manualState'], 'waiting')
        back = await self.request('a', 'activate_connection', {'mode': 'virtual'})
        self.assertTrue(back['ok'], back)
        self.assertIsNone(self.service.settings['appTestControl']['manualState'])


class TeslaRoutinePlanTests(unittest.TestCase):
    def test_model_and_battery_size_come_from_the_car(self):
        self.assertEqual(tesla_routine.capacity_kwh({'vin': '7SAYGDEE5PF000000'}), 75.0)
        self.assertEqual(tesla_routine.capacity_kwh({'vin': '7G2CEHED0RA000000'}), 123.0)
        self.assertEqual(tesla_routine.capacity_kwh({'vin': 'x', 'look': {'carType': 'cybertruck'}}), 123.0)
        self.assertEqual(tesla_routine.capacity_kwh(None), tesla_routine.DEFAULT_CAPACITY_KWH)
        self.assertEqual(tesla_routine.power_kw({'state': 'charging', 'powerKW': 7.6}), 7.6)
        self.assertEqual(tesla_routine.power_kw({'state': 'paused', 'powerKW': 0}), tesla_routine.HOME_POWER_KW)

    def test_an_owners_tap_maps_to_the_virtual_cars_hold(self):
        self.assertEqual(tesla_routine.hold_for('tesla_command', 'charge_start'), 'charge_now')
        self.assertEqual(tesla_routine.hold_for('tesla_command', 'charge_stop'), 'end')
        self.assertEqual(tesla_routine.hold_for('pause', 'charge_stop'), 'pause')
        self.assertIsNone(tesla_routine.hold_for('tesla_command', 'set_charge_limit'))


if __name__ == '__main__':
    unittest.main()
