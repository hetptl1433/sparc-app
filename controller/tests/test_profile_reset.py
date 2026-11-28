"""The SPARC box's name, disconnecting one phone, and resetting SPARC to new while it stays paired."""
import json
import unittest
from unittest.mock import patch

from sparc_controller.service import ControllerService, atomic_save
import test_connections_service as connections
import test_display
import test_multi_app_service as fixtures


class ProfileAndResetTests(unittest.IsolatedAsyncioTestCase):
    make_service = fixtures.MultiAppServiceTests.make_service
    make_channels = fixtures.MultiAppServiceTests.make_channels
    request = fixtures.MultiAppServiceTests.request
    asyncSetUp = connections.ConnectionsServiceTests.asyncSetUp
    save_plug = connections.ConnectionsServiceTests.save_plug
    demo_plug = connections.ConnectionsServiceTests.demo_plug
    sets = staticmethod(connections.ConnectionsServiceTests.sets)

    def registry(self):
        return json.loads((self.path/'paired-apps.json').read_text())['clients']

    async def test_the_box_is_called_sparc_until_renamed_and_every_phone_sees_its_name(self):
        self.assertEqual((await self.request('a', 'get_settings'))['body']['profile'], {'name': 'SPARC'})
        saved = await self.request('a', 'set_profile', {'name': '  Garage   SPARC '})
        self.assertTrue(saved['ok'], saved)
        self.assertEqual(saved['body']['profile'], {'name': 'Garage SPARC'})
        other = await self.request('b', 'get_settings')
        self.assertEqual(other['body']['profile'], {'name': 'Garage SPARC'})
        self.assertEqual(self.service.display_state()['profile'], {'name': 'Garage SPARC'})
        # It survives a restart.
        self.service = self.make_service()
        self.channels = self.make_channels()
        self.assertEqual((await self.request('a', 'get_settings'))['body']['profile'], {'name': 'Garage SPARC'})
        # Empty, or SPARC itself, puts the default back.
        for name in ('   ', 'SPARC'):
            self.assertTrue((await self.request('a', 'set_profile', {'name': 'Garage'}))['ok'])
            cleared = await self.request('b', 'set_profile', {'name': name})
            self.assertEqual(cleared['body']['profile'], {'name': 'SPARC'})
            self.assertNotIn('profile', json.loads((self.path/'settings.json').read_text()))

    async def test_a_bad_name_is_refused_and_nothing_changes(self):
        self.assertTrue((await self.request('a', 'set_profile', {'name': 'Garage'}))['ok'])
        before = (self.path/'settings.json').read_bytes()
        for body in ({'name': 'x' * 31}, {'name': 'Home\x07Garage'}, {'name': 'Home\u202eGarage'}, {'name': 7}, {}, {'name': 'Garage', 'extra': 1}):
            with self.subTest(body=body):
                refused = await self.request('a', 'set_profile', body)
                self.assertFalse(refused['ok'])
        self.assertEqual((self.path/'settings.json').read_bytes(), before)
        # Accents and emoji are names too; a pasted line break becomes a space.
        self.assertEqual((await self.request('a', 'set_profile', {'name': 'Casa ⚡️'}))['body']['profile'], {'name': 'Casa ⚡️'})
        self.assertEqual((await self.request('a', 'set_profile', {'name': 'Home\nGarage'}))['body']['profile'], {'name': 'Home Garage'})

    async def test_disconnecting_a_phone_removes_only_that_phone(self):
        await self.request('a', 'ping')
        await self.request('b', 'ping')
        self.assertEqual(set(self.registry()), {self.apps['a']['id'], self.apps['b']['id']})
        result = await self.request('a', 'forget_client')
        self.assertTrue(result['ok'], result)
        self.assertEqual(result['body'], {'forgotten': True, 'pairedCount': 1})
        self.assertEqual(set(self.registry()), {self.apps['b']['id']})
        self.assertFalse((await self.request('a', 'forget_client', {'extra': True}))['ok'])
        # The Pi's own screen has no phone to forget.
        with self.assertRaises(ValueError):
            await self.service.dispatch('forget_client', {}, 'display')

    async def fill_the_pi(self):
        await self.request('a', 'set_profile', {'name': 'Garage'})
        await self.request('b', 'ping')
        await self.save_plug()
        await self.request('a', 'check_smart_plug', {})
        self.assertTrue((self.path/'smart-plug-secret.json').exists())
        for name in ('tesla-tokens.json', 'tesla-tokens-b2.json', 'tesla-home.json'):
            (self.path/name).write_text('{"secret": true}')
        keep = {name: f'{{"{name}": 1}}' for name in ('tesla-client.json', 'comed-prices.json', 'savings-replay.json', 'live-decay.json')}
        for name, text in keep.items():
            (self.path/name).write_text(text)
        (self.path/'history').mkdir(exist_ok=True)
        (self.path/'history'/'kept.json').write_text('{}')
        return keep

    async def test_reset_erases_the_owners_choices_but_keeps_pairing_wifi_and_history(self):
        keep = await self.fill_the_pi()
        self.assertIsNotNone(self.service.settings.get('campaign'))
        sequence = self.service.shared_state()['control']['sequence']
        result = await self.request('a', 'reset_controller', {'confirm': 'reset'})
        self.assertTrue(result['ok'], result)
        body = result['body']
        self.assertTrue(body['reset'])
        self.assertEqual(body['profile'], {'name': 'SPARC'})
        self.assertEqual(body['connections']['activeMode'], 'virtual')
        self.assertIsNone(body['connections']['smartPlug']['address'])
        self.assertFalse(body['connections']['tesla']['authorized'])
        settings = json.loads((self.path/'settings.json').read_text())
        # Phones only apply settings whose change count moved forward, so the reset continues the count.
        self.assertEqual(body['control']['operation'], 'reset_controller')
        self.assertEqual(body['control']['sequence'], sequence + 1)
        self.assertNotIn('profile', settings)
        self.assertNotIn('campaign', settings)
        self.assertEqual(settings['virtualCarState'], self.service.app_test.initial_virtual_state())
        for name in ('campaign.json', 'smart-plug-secret.json', 'tesla-tokens.json', 'tesla-tokens-b2.json', 'tesla-home.json'):
            self.assertFalse((self.path/name).exists(), name)
        # Pairing, the Pi's Tesla app setup, prices and history stay.
        self.assertEqual((self.path/'identity.json').read_bytes(), self.identity_bytes)
        for name, text in keep.items():
            self.assertEqual((self.path/name).read_text(), text)
        self.assertTrue((self.path/'history'/'kept.json').exists())
        self.assertEqual(list(self.path.glob('.reset-*')), [])
        # Only the phone that reset is remembered; the other phone still works and is remembered again.
        self.assertEqual(set(self.registry()), {self.apps['a']['id']})
        self.assertTrue((await self.request('b', 'get_settings'))['ok'])
        self.assertEqual(set(self.registry()), {self.apps['a']['id'], self.apps['b']['id']})
        # A restart reads the same clean Pi, without bringing the old routine back.
        self.service = self.make_service()
        self.channels = self.make_channels()
        again = await self.request('a', 'get_settings')
        self.assertEqual(again['body']['profile'], {'name': 'SPARC'})
        self.assertNotIn('campaign', again['body'])

    async def test_reset_needs_its_confirmation_and_is_never_open_to_other_transports(self):
        await self.request('a', 'set_profile', {'name': 'Garage'})
        before = (self.path/'settings.json').read_bytes()
        for body in ({}, {'confirm': 'yes'}, {'confirm': 'reset', 'extra': 1}):
            with self.subTest(body=body):
                self.assertFalse((await self.request('a', 'reset_controller', body))['ok'])
        with self.assertRaises(ValueError):
            await self.service.dispatch('reset_controller', {'confirm': 'reset'}, 'internet')
        self.assertEqual((self.path/'settings.json').read_bytes(), before)

    async def test_a_reset_that_fails_part_way_puts_everything_back(self):
        await self.fill_the_pi()
        before = {path.name: path.read_bytes() for path in self.path.iterdir() if path.is_file()}
        settings = self.service.settings
        original = ControllerService._load_user_state
        calls = []

        def failing(service):
            calls.append(1)
            if len(calls) == 1:
                raise OSError('disk full')
            return original(service)

        with patch.object(ControllerService, '_load_user_state', failing):
            refused = await self.request('a', 'reset_controller', {'confirm': 'reset'})
        self.assertFalse(refused['ok'])
        after = {path.name: path.read_bytes() for path in self.path.iterdir() if path.is_file()}
        self.assertEqual(after, before)
        self.assertEqual(self.service.settings, settings)
        self.assertEqual(self.service.profile_view(), {'name': 'Garage'})
        self.assertEqual(list(self.path.glob('.reset-*')), [])

    async def test_reset_switches_off_a_plug_sparc_turned_on(self):
        plug = await self.demo_plug(True)
        await self.service.sync_plug_demo()
        self.assertEqual(self.sets(plug), [('set', True)])
        self.assertTrue((await self.request('a', 'reset_controller', {'confirm': 'reset'}))['ok'])
        self.assertEqual(self.sets(plug), [('set', True), ('set', False)])
        self.assertFalse(self.service._plug_demo_on)

    async def test_reset_sends_nothing_to_a_tesla(self):
        await self.request('a', 'set_profile', {'name': 'Garage'})
        self.assertTrue((await self.request('a', 'reset_controller', {'confirm': 'reset'}))['ok'])
        self.assertFalse(any(name in ('command', 'wake', 'charge_state') for name, _ in self.fleet.calls))


class ScreenProfileAndResetTests(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = test_display.DisplayTests.asyncSetUp
    asyncTearDown = test_display.DisplayTests.asyncTearDown
    serve = test_display.DisplayTests.serve
    request = test_display.DisplayTests.request
    post = test_display.DisplayTests.post
    state = test_display.DisplayTests.state

    async def test_the_pi_screen_renames_the_box_and_resets(self):
        self.assertEqual((await self.state())['profile'], {'name': 'SPARC'})
        status, reply = await self.post('/api/profile', {'name': 'Garage'})
        self.assertEqual(status, 200, reply)
        self.assertEqual(reply['profile'], {'name': 'Garage'})
        self.assertEqual((await self.state())['profile'], {'name': 'Garage'})
        self.assertEqual((await self.post('/api/profile', {'name': 'x' * 31}))[0], 400)
        self.assertEqual((await self.post('/api/reset', {}))[0], 400)
        self.assertEqual((await self.state())['profile'], {'name': 'Garage'})
        status, reply = await self.post('/api/reset', {'confirm': 'reset'})
        self.assertEqual(status, 200, reply)
        self.assertEqual(reply['actionResult'], {'reset': True})
        self.assertEqual(reply['profile'], {'name': 'SPARC'})
        # Another site can't reset the Pi through its screen.
        self.assertEqual((await self.post('/api/reset', {'confirm': 'reset'}, {'Origin': 'https://example.com'}))[0], 403)


if __name__ == '__main__':
    unittest.main()
