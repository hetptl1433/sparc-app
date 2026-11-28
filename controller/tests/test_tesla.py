import asyncio
import base64
import errno
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import socket
import ssl
import tempfile
import unittest
from urllib.error import URLError
from urllib.parse import parse_qs, urlsplit
import uuid

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

from sparc_controller import tesla as tesla_module
from sparc_controller.tesla import (AUDIENCES, HOME_RADIUS_M, OPTIONAL_SCOPES, PROXY_URL, REQUIRED_SCOPES, SCOPES, TOKEN_URL,
                                    TeslaAdapter, TeslaAsleep, TeslaError, TeslaUnreachable, _default_save, _never_sent,
                                    command_problem, https_transport)

VIN = '5YJ3E1EA7KF123456'
VIN2 = '7SAYGDEE5PF654321'
VIN3 = '5YJYGDEE1LF000003'


def jwt(subject,count):
    """An unsigned JWT shaped like Tesla's: only 'sub' matters to the adapter."""
    def part(value):
        return base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip('=')
    return part({'alg':'none'})+'.'+part({'sub':subject})+'.access-'+str(count)


class FakeTesla:
    """Fleet API stand-in with several Tesla users; `user` is whoever signs in next."""
    def __init__(self,clock):
        self.clock = clock
        self.calls = []
        self.token_count = 0
        self.fail_refresh = False
        self.offline = False
        self.reject_command = False
        self.paired = False
        self.online = True
        self.fail_charge_read = False
        self.user = 'user-1'
        self.cars = {'user-1':[{'id_s':'123456789','vin':VIN,'display_name':'My Tesla'}]}
        self.owner = {}
        self.rejected = set()
        self.reject_code = False
        # What Tesla grants on sign-in: charging only unless a test lets the owner allow location and wake.
        self.granted = ' '.join(REQUIRED_SCOPES)
        self.cached = True
        self.wakes_after = 0  # GET checks before an asleep car reports online after wake_up
        self.shift = None
        self.position = (41.88, -87.63)

    async def __call__(self,method,url,headers,data,timeout,context):
        self.calls.append((method,url,headers,data,context))
        await asyncio.sleep(0)
        if self.offline:
            raise TeslaUnreachable('Tesla could not be reached.')
        if url == TOKEN_URL:
            form = parse_qs(data.decode())
            if self.fail_refresh and form['grant_type']==['refresh_token']:
                raise OSError('raw-secret-error')
            if self.reject_code and form['grant_type']==['authorization_code']:
                return 401,b'raw-secret-error'
            user = self.owner.get(form['refresh_token'][0],self.user) if form['grant_type']==['refresh_token'] else self.user
            self.token_count += 1
            access,refresh = jwt(user,self.token_count),f'refresh-{self.token_count}'
            self.owner[access] = self.owner[refresh] = user
            value = {'access_token':access,'refresh_token':refresh,
                     'expires_in':3600,'scope':self.granted,'token_type':'Bearer'}
        elif url.endswith('/health'):
            return 200,b'OK'
        elif url.endswith('/fleet_status'):
            value = {'response':{'key_paired_vins':json.loads(data)['vins'] if self.paired else [],'unpaired_vins':[]}}
        elif '/command/' in url:
            if self.reject_command:
                return 401,b'raw-secret-error'
            value = {'response':{'result':True}}
        elif '/vehicle_data?' in url:
            if self.fail_charge_read or not self.online:
                return 408,b''
            drive = {'shift_state':self.shift,'speed':None,'location':'must-not-escape'}
            if 'location_data' in url and self.position:
                drive.update(latitude=self.position[0],longitude=self.position[1],heading=90)
            value = {'response':{'charge_state':{'battery_level':62,'charging_state':'Charging','charger_power':7,
                      'timestamp':int(self.clock().timestamp()*1000)},'drive_state':drive,
                      'vehicle_config':{'car_type':'modely','exterior_color':'StealthGrey','wheel_type':'Crossflow19',
                                        'trim_badging':'74d','vin_suffix':'must-not-escape','rhd':False}}}
        elif url.endswith('/vehicle_data_cached'):
            if not self.cached:
                return 404,b''
            value = {'response':{'charge_state':{'battery_level':58,'charging_state':'Disconnected','charger_power':0,
                      'charge_limit_soc':80,'timestamp':int((self.clock()-timedelta(hours=3)).timestamp()*1000)}}}
        elif url.endswith('/wake_up'):
            value = {'response':{'state':'asleep'}}
        elif '/api/1/vehicles/' in url:
            if not self.online and any(call[1].endswith('/wake_up') for call in self.calls):
                self.wakes_after -= 1
                self.online = self.wakes_after < 0
            value = {'response':{'state':'online' if self.online else 'asleep'}}
        else:
            user = self.owner.get(headers.get('Authorization','').removeprefix('Bearer '))
            if user in self.rejected:
                return 401,b'raw-secret-error'
            value = {'response':self.cars.get(user,[])}
        return 200,json.dumps(value).encode()


class TeslaAdapterTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.now = datetime(2026,11,6,17,tzinfo=timezone.utc)
        self.client = str(uuid.uuid4())
        self.other = str(uuid.uuid4())
        self.config = {'clientId':'687f9e0c-2855-4d0e-b617-780ebd52843a','clientSecret':'private-client-secret',
                       'redirectURI':'https://sparc.ipodeskai.com/auth/tesla/callback','audience':AUDIENCES[0],
                       'domain':'sparc.ipodeskai.com'}
        _default_save(self.root/'tesla-client.json',self.config)
        self.http = FakeTesla(lambda:self.now)
        self.adapter = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)

    async def authorize(self,client=None):
        started = await self.adapter.authorize_start(client)
        state = parse_qs(urlsplit(started['authorizationURL']).query)['state'][0]
        await self.adapter.complete('private-code',state,client)
        return state

    async def test_minimal_scopes_secret_free_authorize_url_and_state_bound_single_use(self):
        started = await self.adapter.authorize_start(self.client)
        query = parse_qs(urlsplit(started['authorizationURL']).query)
        self.assertEqual(query['scope'][0].split(),list(REQUIRED_SCOPES+OPTIONAL_SCOPES))
        for unneeded in ('user_data','energy_device_data','energy_cmds','vehicle_specs'):
            self.assertNotIn(unneeded,query['scope'][0])
        # Location and wake are asked for, but the owner may leave them out on Tesla's page.
        self.assertEqual(query['require_requested_scopes'],['false'])
        self.assertEqual(query['prompt_missing_scopes'],['true'])
        self.assertNotIn('private-client-secret',started['authorizationURL'])
        state = query['state'][0]
        self.assertEqual(len(state),64)
        for candidate,client in (('0'*64,self.client),(state,self.other)):
            with self.assertRaises(TeslaError):
                await self.adapter.complete('private-code',candidate,client)
        self.assertEqual(self.http.calls,[])
        await self.adapter.complete('private-code',state,self.client)
        with self.assertRaises(TeslaError):
            await self.adapter.complete('private-code',state,self.client)
        self.assertEqual(self.http.token_count,1)
        call = self.http.calls[0]
        self.assertEqual(call[1],TOKEN_URL)
        self.assertNotIn('private-code',call[1])
        self.assertIn('client_secret',parse_qs(call[3].decode()))
        self.assertEqual((self.root/'tesla-tokens.json').stat().st_mode & 0o777,0o600)

    async def test_display_oauth_completion_may_use_an_authenticated_app_and_expiry_is_enforced(self):
        started = await self.adapter.authorize_start(None)
        state = parse_qs(urlsplit(started['authorizationURL']).query)['state'][0]
        result = await self.adapter.complete('private-code',state,self.other)
        self.assertTrue(result['authorized'])
        started = await self.adapter.authorize_start(self.client)
        state = parse_qs(urlsplit(started['authorizationURL']).query)['state'][0]
        self.now += timedelta(minutes=10)
        with self.assertRaises(TeslaError):
            await self.adapter.complete('private-code',state,self.client)
        self.assertEqual(self.http.token_count,1)

    async def test_expired_access_refresh_is_serialized_and_rotated_token_survives_restart(self):
        await self.authorize()
        self.now += timedelta(hours=2)
        first,second = await asyncio.gather(self.adapter.vehicles(),self.adapter.vehicles())
        self.assertEqual(first,second)
        refresh_calls = [parse_qs(call[3].decode()) for call in self.http.calls if call[1]==TOKEN_URL]
        self.assertEqual(len(refresh_calls),2)  # one authorization + one refresh
        self.assertEqual(refresh_calls[1]['refresh_token'],['refresh-1'])
        tokens = json.loads((self.root/'tesla-tokens.json').read_text())
        self.assertEqual(tokens['refreshToken'],'refresh-2')
        fresh = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)
        self.assertTrue(fresh.public_status()['authorized'])
        self.assertFalse(fresh.public_status()['commandsReady'])
        self.assertNotIn('access-',json.dumps(fresh.public_status()))

    async def test_uncertain_refresh_token_is_not_reused_even_after_restart(self):
        await self.authorize()
        self.http.fail_refresh = True
        with self.assertRaises(TeslaError) as caught:
            await self.adapter.refresh()
        self.assertNotIn('raw-secret-error',str(caught.exception))
        count = len(self.http.calls)
        with self.assertRaises(TeslaError):
            await self.adapter.refresh()
        fresh = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)
        self.assertFalse(fresh.public_status()['authorized'])
        with self.assertRaises(TeslaError):
            await fresh.refresh()
        self.assertEqual(len(self.http.calls),count)

    async def test_a_refresh_that_never_left_an_offline_pi_keeps_the_sign_in(self):
        # Found on a real Pi with no internet: every Tesla account turned to "sign in again".
        await self.authorize()
        self.now += timedelta(hours=2)
        self.http.offline = True
        with self.assertRaises(TeslaError):
            await self.adapter.vehicles()
        status = self.adapter.public_status()
        self.assertTrue(status['authorized'])
        self.assertTrue(status['accounts'][0]['authorized'])
        self.assertEqual(status['accounts'][0]['error'],'This Tesla account could not be reached.')
        self.assertFalse(json.loads((self.root/'tesla-tokens.json').read_text())['refreshPending'])
        self.http.offline = False
        fresh = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)
        self.assertEqual(len(await fresh.vehicles()),1)
        refreshes = [parse_qs(call[3].decode()) for call in self.http.calls if call[1]==TOKEN_URL][1:]
        self.assertEqual({tuple(form['refresh_token']) for form in refreshes},{('refresh-1',)},
                         'the unspent token is the one used once the Pi is back online')
        self.assertTrue(fresh.public_status()['accounts'][0]['authorized'])

    def test_only_failures_before_anything_is_sent_count_as_never_sent(self):
        for reason in (socket.gaierror(-3,'Temporary failure in name resolution'),
                       OSError(errno.ENETUNREACH,'Network is unreachable'), ConnectionRefusedError(),
                       ssl.SSLCertVerificationError('certificate is not yet valid')):
            self.assertTrue(_never_sent(reason),reason)
        for reason in (ConnectionResetError(), BrokenPipeError(), TimeoutError(), ssl.SSLEOFError(), OSError('other')):
            self.assertFalse(_never_sent(reason),reason)

    async def test_https_transport_tells_an_unsent_request_from_an_uncertain_one(self):
        class Opener:
            def __init__(self,reason): self.reason = reason
            def open(self,*args,**kwargs): raise URLError(self.reason)
        original = tesla_module.build_opener
        self.addCleanup(setattr,tesla_module,'build_opener',original)
        tesla_module.build_opener = lambda *handlers: Opener(socket.gaierror(-3,'raw-secret-error'))
        with self.assertRaises(TeslaUnreachable) as caught:
            await https_transport('POST',TOKEN_URL,{},b'',8)
        self.assertNotIn('raw-secret-error',str(caught.exception))
        tesla_module.build_opener = lambda *handlers: Opener(ConnectionResetError('raw-secret-error'))
        with self.assertRaises(TeslaError) as caught:
            await https_transport('POST',TOKEN_URL,{},b'',8)
        self.assertNotIsInstance(caught.exception,TeslaUnreachable)

    async def test_refresh_save_failure_does_not_reuse_the_spent_refresh_token(self):
        await self.authorize()
        saves = []

        def fail_second_save(path,value):
            saves.append(value)
            if len(saves)==2:
                raise OSError('full disk')
            _default_save(path,value)

        fresh = TeslaAdapter(self.root,save=fail_second_save,clock=lambda:self.now,transport=self.http)
        with self.assertRaises(OSError):
            await fresh.refresh()
        self.assertTrue(json.loads((self.root/'tesla-tokens.json').read_text())['refreshPending'])
        count = len(self.http.calls)
        with self.assertRaises(TeslaError):
            await fresh.refresh()
        self.assertEqual(len(self.http.calls),count)
        self.assertFalse(fresh.public_status()['authorized'])

    async def test_failed_authorization_exchange_consumes_state_without_retrying_code(self):
        calls = []

        async def reject(*args):
            calls.append(args)
            return 500,b'raw-secret-error'

        self.adapter = TeslaAdapter(self.root,clock=lambda:self.now,transport=reject)
        started = await self.adapter.authorize_start(self.client)
        state = parse_qs(urlsplit(started['authorizationURL']).query)['state'][0]
        with self.assertRaises(TeslaError) as caught:
            await self.adapter.complete('private-code',state,self.client)
        self.assertNotIn('raw-secret-error',str(caught.exception))
        with self.assertRaises(TeslaError):
            await self.adapter.complete('private-code',state,self.client)
        self.assertEqual(len(calls),1)
        self.assertFalse((self.root/'tesla-tokens.json').exists())

    async def test_vehicle_selection_is_owned_charge_read_is_narrow_and_authorization_is_not_command_readiness(self):
        await self.authorize()
        vehicles = await self.adapter.vehicles()
        account = self.adapter.public_status()['accounts'][0]['id']
        self.assertEqual(vehicles,[{'id':'123456789','vin':VIN,'displayName':'My Tesla','accountId':account}])
        with self.assertRaises(TeslaError):
            await self.adapter.select_vehicle('999')
        state = await self.adapter.select_vehicle('123456789')
        self.assertTrue(state['authorized'])
        self.assertFalse(state['commandsReady'])
        charge = await self.adapter.charge_state()
        self.assertEqual(charge['source'],'TeslaFleetAPI')
        self.assertEqual((charge['batteryPercent'],charge['pluggedIn'],charge['powerKW']),(62,True,7))
        self.assertNotIn('must-not-escape',json.dumps(charge))
        self.assertTrue(any(call[1].endswith('/vehicle_data?endpoints=charge_state%3Bvehicle_config%3Bdrive_state') for call in self.http.calls),
                        'no location_data without the owner\'s location permission')
        self.assertIs(charge['parked'],True)
        self.assertNotIn('atHome',charge)
        # The same read tells the app how to draw the car, and nothing else from its configuration.
        car = self.adapter.public_status()['vehicles'][0]
        self.assertEqual(car['look'],{'carType':'modely','exteriorColor':'StealthGrey','wheelType':'Crossflow19','trimBadging':'74d'})
        self.assertNotIn('must-not-escape',json.dumps(self.adapter.public_status()))
        with self.assertRaises(TeslaError):
            await self.adapter.command('charge_start')
        self.assertFalse(any('/command/' in call[1] for call in self.http.calls))

    def test_car_look_keeps_only_short_plain_words(self):
        clean = TeslaAdapter._clean_look
        self.assertIsNone(clean(None))
        self.assertIsNone(clean({'exterior_color':'PearlWhite'}), 'No model, no picture')
        self.assertEqual(clean({'car_type':'model3','exterior_color':'x'*41,'wheel_type':'<script>'}),{'carType':'model3'})

    def proxy_files(self):
        private = ec.generate_private_key(ec.SECP256R1())
        key_path = self.root/'vehicle-key.pem'
        key_path.write_bytes(private.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()))
        key_path.chmod(0o600)
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,'localhost')])
        cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject).public_key(private.public_key())
                .serial_number(x509.random_serial_number()).not_valid_before(self.now-timedelta(days=1))
                .not_valid_after(self.now+timedelta(days=365)).add_extension(x509.BasicConstraints(ca=True,path_length=None),critical=True)
                .sign(private,hashes.SHA256()))
        ca_path = self.root/'proxy-ca.pem'
        ca_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
        self.config.update(commandProxyURL=PROXY_URL,commandProxyCA=str(ca_path),privateKeyPath=str(key_path))
        _default_save(self.root/'tesla-client.json',self.config)
        self.adapter = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)

    async def test_mock_signed_proxy_requires_trusted_tls_valid_key_and_fleet_pairing_and_never_retries(self):
        self.proxy_files()
        self.http.paired = True
        await self.authorize()
        state = await self.adapter.select_vehicle('123456789')
        self.assertTrue(state['commandsReady'])
        result = await self.adapter.command('set_charge_limit',80)  # mocked transport; no actual vehicle
        self.assertTrue(result['accepted'])
        commands = [call for call in self.http.calls if '/command/' in call[1]]
        self.assertEqual(len(commands),1)
        self.assertEqual(commands[0][1],PROXY_URL+'/api/1/vehicles/'+VIN+'/command/set_charge_limit')
        self.assertEqual(commands[0][4].verify_mode,ssl.CERT_REQUIRED)
        self.assertTrue(commands[0][4].check_hostname)
        self.http.reject_command = True
        with self.assertRaises(TeslaError) as caught:
            await self.adapter.command('charge_stop')
        self.assertNotIn('raw-secret-error',str(caught.exception))
        self.assertEqual(sum('/command/' in call[1] for call in self.http.calls),2)

    async def test_disconnect_removes_only_local_tokens_and_pending_state_not_client_setup(self):
        await self.authorize()
        await self.adapter.vehicles()
        started = await self.adapter.authorize_start(self.client)
        result = await self.adapter.disconnect()
        self.assertTrue(result['configured'])
        self.assertFalse(result['authorized'])
        self.assertTrue(result['disconnectedLocally'])
        self.assertFalse((self.root/'tesla-tokens.json').exists())
        self.assertTrue((self.root/'tesla-client.json').exists())
        state = parse_qs(urlsplit(started['authorizationURL']).query)['state'][0]
        with self.assertRaises(TeslaError):
            await self.adapter.complete('private-code',state,self.client)

    async def test_explicit_readiness_never_actuates_and_offline_commands_do_not_wake_or_retry(self):
        self.proxy_files()
        self.http.paired = True
        await self.authorize()
        await self.adapter.select_vehicle('123456789')
        state = await self.adapter.check_readiness()
        self.assertTrue(state['commandsReady'])
        self.assertFalse(any('/command/' in call[1] for call in self.http.calls))
        self.http.online = False
        with self.assertRaisesRegex(TeslaError,'asleep or offline'):
            await self.adapter.command('charge_start')
        self.assertFalse(any('/command/' in call[1] or 'wake_up' in call[1] for call in self.http.calls))

    async def test_key_answer_outlasts_the_five_minute_readiness_window(self):
        self.proxy_files()
        await self.authorize()
        self.assertIsNone(self.adapter.public_status()['keyPaired'])  # no car chosen, nothing asked yet
        state = await self.adapter.select_vehicle('123456789')
        self.assertIs(state['keyPaired'],False)
        self.assertFalse(state['commandsReady'])
        self.http.paired = True
        state = await self.adapter.check_readiness()
        self.assertIs(state['keyPaired'],True)
        self.assertTrue(state['commandsReady'])
        self.now += timedelta(minutes=6)
        state = self.adapter.public_status()
        self.assertFalse(state['commandsReady'])  # the live check lapses
        self.assertIs(state['keyPaired'],True)   # Tesla's last answer stays
        self.http.paired = False
        self.assertIs((await self.adapter.check_readiness())['keyPaired'],False)
        # A command names what is missing: the key goes to the Tesla app, the proxy stays on the Pi.
        with self.assertRaisesRegex(TeslaError,"virtual-key.*Approve SPARC in the Tesla app"):
            await self.adapter.command('charge_start')
        self.http.paired = True
        healthy = self.http.__class__.__call__
        async def proxy_down(method,url,*rest):
            return (503,b'') if url.endswith('/health') else await healthy(self.http,method,url,*rest)
        self.adapter._transport = proxy_down
        with self.assertRaisesRegex(TeslaError,'local proxy') as caught:
            await self.adapter.command('charge_start')
        self.assertNotIn('virtual-key',str(caught.exception))
        self.assertFalse(any('/command/' in call[1] for call in self.http.calls))

    async def test_failed_charge_read_marks_cached_data_unconfirmed_and_reauthorization_clears_it(self):
        await self.authorize()
        await self.adapter.select_vehicle('123456789')
        await self.adapter.charge_state()
        self.http.fail_charge_read = True
        self.http.cached = False  # and Tesla kept no report to fall back on
        with self.assertRaises(TeslaError):
            await self.adapter.charge_state()
        self.assertTrue(self.adapter.public_status()['chargeState']['readFailed'])
        self.assertEqual(self.adapter.public_status()['chargeState']['batteryPercent'],62)
        await self.authorize()
        self.assertNotIn('chargeState',self.adapter.public_status())

    async def test_unsafe_endpoints_or_open_private_files_fail_closed_without_network(self):
        self.config['audience']='https://example.com'
        _default_save(self.root/'tesla-client.json',self.config)
        bad = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)
        self.assertFalse(bad.public_status()['configured'])
        with self.assertRaises(TeslaError):
            await bad.authorize_start(self.client)
        self.assertEqual(self.http.calls,[])
        self.config['audience']=AUDIENCES[0]
        self.config['commandProxyURL']='https://example.com'
        _default_save(self.root/'tesla-client.json',self.config)
        self.assertFalse(TeslaAdapter(self.root).public_status()['configured'])
        self.config.pop('commandProxyURL')
        _default_save(self.root/'tesla-client.json',self.config)
        os.chmod(self.root/'tesla-client.json',0o644)
        self.assertFalse(TeslaAdapter(self.root).public_status()['configured'])

    async def test_non_charging_commands_and_unlisted_vehicle_identifiers_are_rejected(self):
        for command in ('door_unlock','wake_up','remote_start','charge_start/../../doors'):
            with self.subTest(command=command), self.assertRaises(TeslaError):
                await self.adapter.command(command)
        for limit in (True,49,101,80.1):
            with self.subTest(limit=limit), self.assertRaises(TeslaError):
                await self.adapter.command('set_charge_limit',limit)
        with self.assertRaises(TeslaError):
            await self.adapter.select_vehicle('../other')
        self.assertEqual(self.http.calls,[])

    async def sign_in(self,user):
        self.http.user = user
        await self.authorize()

    def account_files(self):
        return [self.root/'tesla-tokens.json',*sorted(self.root.glob('tesla-tokens-*.json'))]

    async def test_several_accounts_list_every_car_and_commands_go_through_the_owning_account(self):
        self.proxy_files()
        self.http.paired = True
        self.http.cars['user-2'] = [{'id_s':'222','vin':VIN2,'display_name':'Second Tesla'}]
        self.http.cars['user-3'] = [{'id_s':'333','vin':VIN3,'display_name':'Third Tesla'}]
        for user in ('user-1','user-2','user-3'):
            await self.sign_in(user)
        cars = await self.adapter.vehicles()
        self.assertEqual([car['id'] for car in cars],['123456789','222','333'])
        status = self.adapter.public_status()
        self.assertEqual([account['label'] for account in status['accounts']],['Tesla account 1','Tesla account 2','Tesla account 3'])
        self.assertEqual([account['vehicleCount'] for account in status['accounts']],[1,1,1])
        self.assertEqual(len({car['accountId'] for car in cars}),3)
        self.assertEqual(len(list(self.root.glob('tesla-tokens-*.json'))),2)
        for path in self.account_files():
            self.assertEqual(path.stat().st_mode & 0o777,0o600)
        state = await self.adapter.select_vehicle('222')
        self.assertEqual(state['accountId'],cars[1]['accountId'])
        self.assertTrue(state['commandsReady'])
        await self.adapter.command('charge_start')
        command = [call for call in self.http.calls if '/command/' in call[1]][-1]
        self.assertIn(VIN2,command[1])
        self.assertEqual(self.http.owner[command[2]['Authorization'].removeprefix('Bearer ')],'user-2')
        # Signing in again to another account leaves the chosen car ready to charge.
        await self.sign_in('user-3')
        self.assertTrue(self.adapter.public_status()['commandsReady'])
        self.assertEqual(self.adapter.public_status()['vehicleId'],'222')
        # Choosing a car from another account moves the choice; only one account keeps a chosen car.
        await self.adapter.select_vehicle('333')
        chosen = [json.loads(path.read_text()).get('vehicleId') for path in self.account_files()]
        self.assertEqual(sorted(value or '' for value in chosen),['','','333'])
        fresh = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)
        self.assertEqual(fresh.public_status()['vehicleId'],'333')
        self.assertEqual(len(fresh.public_status()['accounts']),3)
        self.assertEqual(len(fresh.public_status()['vehicles']),3)
        self.assertNotIn('access-',json.dumps(fresh.public_status()))
        self.assertNotIn('user-',json.dumps(fresh.public_status()))

    async def test_signing_in_again_to_an_account_renews_it_without_a_duplicate_or_losing_its_car(self):
        await self.sign_in('user-1')
        await self.adapter.select_vehicle('123456789')
        await self.sign_in('user-1')
        status = self.adapter.public_status()
        self.assertEqual(len(status['accounts']),1)
        self.assertEqual(status['vehicleId'],'123456789')
        self.assertEqual(list(self.root.glob('tesla-tokens-*.json')),[])
        self.assertEqual(json.loads((self.root/'tesla-tokens.json').read_text())['refreshToken'],'refresh-2')

    async def test_removing_one_account_keeps_the_others_and_the_next_sign_in_reuses_the_first_file(self):
        self.http.cars['user-2'] = [{'id_s':'222','vin':VIN2,'display_name':'Second Tesla'}]
        await self.sign_in('user-1')
        await self.sign_in('user-2')
        await self.adapter.select_vehicle('222')
        second = self.adapter.public_status()['accountId']
        first = next(account['id'] for account in self.adapter.public_status()['accounts'] if account['id'] != second)
        state = await self.adapter.disconnect(first)
        self.assertEqual([car['id'] for car in state['vehicles']],['222'])
        self.assertEqual(state['vehicleId'],'222')
        self.assertFalse((self.root/'tesla-tokens.json').exists())
        with self.assertRaises(TeslaError):
            await self.adapter.disconnect('missing')
        state = await self.adapter.disconnect(second)
        self.assertFalse(state['authorized'])
        self.assertIsNone(state['vehicleId'])
        self.assertEqual(state['accounts'],[])
        self.assertEqual(list(self.root.glob('tesla-tokens*.json')),[])
        await self.sign_in('user-1')
        self.assertTrue((self.root/'tesla-tokens.json').exists())

    async def test_one_failing_account_does_not_hide_the_others_and_a_shared_car_is_listed_once(self):
        self.http.cars['user-2'] = [{'id_s':'222','vin':VIN2,'display_name':'Second Tesla'},
                                    {'id_s':'123456789','vin':VIN,'display_name':'My Tesla'}]
        await self.sign_in('user-1')
        await self.sign_in('user-2')
        cars = await self.adapter.vehicles()
        self.assertEqual(sorted(car['id'] for car in cars),['123456789','222'])
        self.http.rejected.add('user-1')
        cars = await self.adapter.vehicles()
        self.assertEqual(sorted(car['id'] for car in cars),['123456789','222'])
        status = self.adapter.public_status()
        self.assertEqual([account['authorized'] for account in status['accounts']],[False,True])
        self.assertEqual(status['accounts'][0]['error'],'Sign in to this Tesla account again.')
        self.assertTrue(status['authorized'])
        self.assertNotIn('raw-secret-error',json.dumps(status))
        self.http.rejected.add('user-2')
        with self.assertRaises(TeslaError):
            await self.adapter.vehicles()
        self.assertFalse(self.adapter.public_status()['authorized'])
        self.http.rejected.clear()
        await self.sign_in('user-1')
        self.assertEqual([account['authorized'] for account in self.adapter.public_status()['accounts']],[True,False])

    async def test_a_rejected_sign_in_for_another_account_leaves_the_connected_one_working(self):
        await self.sign_in('user-1')
        await self.adapter.select_vehicle('123456789')
        self.http.reject_code = True
        with self.assertRaises(TeslaError):
            await self.sign_in('user-2')
        status = self.adapter.public_status()
        self.assertTrue(status['authorized'])
        self.assertEqual(len(status['accounts']),1)
        self.assertEqual(status['vehicleId'],'123456789')
        self.assertEqual(len(await self.adapter.vehicles()),1)

    async def test_a_pi_set_up_before_accounts_keeps_its_sign_in_and_can_add_another(self):
        legacy = {'schemaVersion':1,'accessToken':'legacy-access','refreshToken':'legacy-refresh',
                  'expiresAt':(self.now+timedelta(hours=1)).isoformat().replace('+00:00','Z'),
                  'scopes':list(REQUIRED_SCOPES),'refreshPending':False,
                  'vehicles':[{'id':'123456789','vin':VIN,'displayName':'My Tesla'}],'vehicleId':'123456789'}
        _default_save(self.root/'tesla-tokens.json',legacy)
        self.adapter = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)
        status = self.adapter.public_status()
        self.assertEqual(status['accounts'],[{'id':'primary','label':'Tesla account 1','authorized':True,'vehicleCount':1}])
        self.assertEqual(status['vehicleId'],'123456789')
        self.assertEqual(status['vehicles'][0]['accountId'],'primary')
        self.http.cars['user-2'] = [{'id_s':'222','vin':VIN2,'display_name':'Second Tesla'}]
        await self.sign_in('user-2')
        status = self.adapter.public_status()
        self.assertEqual([account['label'] for account in status['accounts']],['Tesla account 1','Tesla account 2'])
        self.assertEqual(status['vehicleId'],'123456789')
        self.assertEqual(json.loads((self.root/'tesla-tokens.json').read_text())['accessToken'],'legacy-access')


    # Sleep, location and wake. Every request below goes to the fake Fleet API; nothing reaches a real car.

    async def chosen(self,granted=REQUIRED_SCOPES,paired=False):
        self.http.granted = ' '.join(granted)
        if paired:
            self.proxy_files()
            self.http.paired = True
        await self.authorize()
        await self.adapter.select_vehicle('123456789')
        naps = []
        async def nap(seconds): naps.append(seconds)
        self.adapter._sleep = nap
        return naps

    async def test_an_asleep_car_shows_its_last_report_without_being_woken(self):
        await self.chosen()
        self.http.online = False
        reading = await self.adapter.charge_state()
        self.assertTrue(reading['asleep'])
        self.assertTrue(reading['parked'])
        self.assertEqual((reading['batteryPercent'],reading['pluggedIn'],reading['state'],reading['targetPercent']),(58,False,'unplugged',80))
        self.assertEqual(reading['updatedAt'],(self.now-timedelta(hours=3)).isoformat().replace('+00:00','Z'))
        self.assertFalse(any(call[1].endswith('/wake_up') for call in self.http.calls))
        self.assertTrue(any(call[1].endswith('/vehicles/'+VIN+'/vehicle_data_cached') for call in self.http.calls))
        # With no report kept by Tesla either, the read says the car is asleep.
        self.http.cached = False
        with self.assertRaisesRegex(TeslaAsleep,'asleep'):
            await self.adapter.charge_state()

    async def test_charging_only_sign_in_reports_what_is_missing(self):
        await self.chosen()
        status = self.adapter.public_status()
        self.assertEqual(status['permissions'],{'location':False,'wake':False})
        self.assertIs(status['homeSet'],False)
        with self.assertRaisesRegex(TeslaError,'Vehicle Location'):
            await self.adapter.set_home()
        self.http.online = False
        with self.assertRaisesRegex(TeslaError,'Vehicle Commands'):
            await self.adapter.wake()
        self.assertFalse(any(call[1].endswith('/wake_up') for call in self.http.calls))

    async def test_home_is_kept_on_the_pi_and_only_at_home_and_a_rounded_distance_leave_it(self):
        await self.chosen(SCOPES)
        self.assertEqual(self.adapter.public_status()['permissions'],{'location':True,'wake':True})
        reading = await self.adapter.charge_state()
        self.assertTrue(any(call[1].endswith('%3Bdrive_state%3Blocation_data') for call in self.http.calls))
        self.assertNotIn('atHome',reading, 'no home saved yet')
        status = await self.adapter.set_home()
        self.assertTrue(status['homeSet'])
        self.assertIs(status['chargeState']['atHome'],True)
        home = self.root/'tesla-home.json'
        self.assertEqual(home.stat().st_mode & 0o777,0o600)
        self.assertEqual(json.loads(home.read_text())['homes']['123456789']['latitude'],41.88)
        # A few metres off is still home; a few kilometres off is away, with the distance rounded.
        self.http.position = (41.8801, -87.6301)
        self.assertIs((await self.adapter.charge_state())['atHome'],True)
        self.http.position = (41.91, -87.63)
        away = await self.adapter.charge_state()
        self.assertIs(away['atHome'],False)
        self.assertEqual(away['homeDistanceMeters'],3300)
        text = json.dumps(self.adapter.public_status())
        for secret in ('41.9','87.63','must-not-escape'):
            self.assertNotIn(secret,text)
        # The saved home survives a restart; clearing it forgets it.
        fresh = TeslaAdapter(self.root,clock=lambda:self.now,transport=self.http)
        self.assertTrue(fresh.public_status()['homeSet'])
        status = await self.adapter.clear_home()
        self.assertFalse(status['homeSet'])
        self.assertNotIn('atHome',status['chargeState'])
        self.assertFalse(home.exists())

    async def test_home_needs_a_recent_position(self):
        await self.chosen(SCOPES)
        self.http.position = None
        with self.assertRaisesRegex(TeslaError,"couldn't read where"):
            await self.adapter.set_home()
        self.assertFalse((self.root/'tesla-home.json').exists())

    async def test_forgetting_the_sign_in_forgets_its_cars_home(self):
        await self.chosen(SCOPES)
        await self.adapter.set_home()
        await self.adapter.disconnect()
        self.assertFalse((self.root/'tesla-home.json').exists())

    async def test_a_command_wakes_an_asleep_car_once_when_allowed(self):
        naps = await self.chosen(SCOPES,paired=True)
        self.http.online = False
        self.http.wakes_after = 2
        result = await self.adapter.command('set_charge_limit',80)  # fake transport; no real car
        self.assertTrue(result['accepted'])
        self.assertEqual(sum(call[1].endswith('/wake_up') for call in self.http.calls),1)
        self.assertEqual(naps,[3,3,3])
        wake = next(call for call in self.http.calls if call[1].endswith('/wake_up'))
        self.assertEqual((wake[0],wake[1]),('POST',AUDIENCES[0]+'/api/1/vehicles/'+VIN+'/wake_up'))

    async def test_a_car_that_does_not_wake_in_time_gets_no_command(self):
        naps = await self.chosen(SCOPES,paired=True)
        self.http.online = False
        self.http.wakes_after = 99
        with self.assertRaisesRegex(TeslaAsleep,'still waking'):
            await self.adapter.command('charge_stop')
        self.assertEqual(len(naps),7)
        self.assertEqual(sum(call[1].endswith('/wake_up') for call in self.http.calls),1)
        self.assertFalse(any('/command/' in call[1] for call in self.http.calls))

    async def test_wake_reads_the_car_live_afterwards(self):
        await self.chosen(SCOPES)
        self.http.online = False
        reading = await self.adapter.wake()
        self.assertFalse(reading['asleep'])
        self.assertEqual(reading['batteryPercent'],62)

    async def test_a_refresh_without_a_scope_list_keeps_the_earlier_grant(self):
        await self.chosen(SCOPES)
        healthy = self.http.__class__.__call__
        async def no_scope(method,url,headers,data,*rest):
            status,body = await healthy(self.http,method,url,headers,data,*rest)
            if url == TOKEN_URL:
                value = json.loads(body); value.pop('scope'); body = json.dumps(value).encode()
            return status,body
        self.adapter._transport = no_scope
        await self.adapter.refresh()
        self.assertEqual(self.adapter.public_status()['permissions'],{'location':True,'wake':True})
        # A grant without charging is refused, whatever else it holds.
        self.http.granted = 'openid offline_access vehicle_device_data vehicle_location vehicle_cmds'
        self.adapter._transport = self.http
        with self.assertRaisesRegex(TeslaError,'charging permissions'):
            await self.adapter.refresh()

    def test_command_problems_name_what_is_wrong_and_unknowns_never_block(self):
        home = {'state':'waiting','pluggedIn':True,'atHome':True,'targetPercent':80}
        self.assertIsNone(command_problem('charge_start',home))
        self.assertIsNone(command_problem('charge_start',{}), 'nothing known, the car decides')
        self.assertIsNone(command_problem('charge_start',dict(home,atHome=None)))
        self.assertRegex(command_problem('charge_start',dict(home,pluggedIn=False,state='unplugged')),"isn't plugged in")
        self.assertRegex(command_problem('charge_start',dict(home,state='complete')),'already charged')
        self.assertRegex(command_problem('charge_start',dict(home,state='charging')),'already charging')
        self.assertRegex(command_problem('charge_start',dict(home,atHome=False)),"isn't at home")
        self.assertRegex(command_problem('charge_stop',dict(home,atHome=False,state='charging')),"isn't at home")
        self.assertIsNone(command_problem('charge_stop',dict(home,state='charging')))
        self.assertRegex(command_problem('charge_stop',dict(home,state='complete')),'nothing to stop')
        self.assertIsNone(command_problem('set_charge_limit',dict(home,atHome=False),90), 'a limit can change anywhere')
        self.assertRegex(command_problem('set_charge_limit',home,80),'already 80%')
        self.assertEqual(HOME_RADIUS_M,150)


if __name__ == '__main__':
    unittest.main()
