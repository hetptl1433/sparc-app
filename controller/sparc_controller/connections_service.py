"""Authenticated connection setup shared by the screen and paired apps.

Saving a setup never moves the running research campaign to real hardware.
Hardware probes are read-only; real relay actions are separate explicit calls.
"""
from copy import deepcopy
import asyncio
from datetime import datetime, timedelta, timezone
import ipaddress
import json
from pathlib import Path
import re
import socket

from .connection import normalize, updated, view
from .clients import control_state
from .shelly import ShellyClient, ShellyError, local_address

HOLD_HOURS = 12
ROUTINE_WAKES_PER_NIGHT = 3  # Tesla bills each wake; the routine needs one to start a paused charge
ROUTINE_LOG_SIZE = 200


async def resolve_shelly_address(value):
    """Resolve one safe mDNS label once, then persist only its private IPv4.

    Numeric addresses never use DNS. RPC connections always retain their fixed
    numeric-IP/port/path restrictions and independently verify the device.
    """
    if value in (None, ''):
        return None
    try:
        return local_address(value)
    except ValueError:
        pass
    if (not isinstance(value,str) or len(value)>64
            or re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.local',value,re.IGNORECASE) is None):
        raise ValueError('Enter a private local IP address or a single Shelly .local name.')
    try:
        answers = await asyncio.wait_for(asyncio.to_thread(
            socket.getaddrinfo,value.lower(),80,socket.AF_INET,socket.SOCK_STREAM),3)
    except (OSError, asyncio.TimeoutError):
        raise ValueError('The Shelly .local name could not be resolved. Try its private local IP address.') from None
    if isinstance(answers,(list,tuple)) and len(answers)<=64:
        for answer in answers:
            try:
                family,kind,_,_,address = answer
                candidate = address[0]
                if family != socket.AF_INET or kind != socket.SOCK_STREAM or ipaddress.ip_address(candidate).version != 4:
                    continue
                return local_address(candidate)
            except (ValueError,TypeError,IndexError):
                continue
    raise ValueError('The Shelly .local name did not resolve to a private local IPv4 address.')


class ConnectionServiceMixin:
    def init_connections(self, save):
        from .tesla import TeslaAdapter
        normalize(self.settings.get('connection'))
        self._connection_save = save
        # A reset reloads connections while holding this lock, so it is made only once.
        if not hasattr(self, '_connection_lock'): self._connection_lock = asyncio.Lock()
        active = self.settings.get('activeConnection', {'mode':'virtual'})
        if not isinstance(active,dict) or active.get('mode') not in ('virtual','tesla'):
            raise ValueError('The active connection setting needs review on the Pi.')
        self._connection_runtime = {'activeMode':active['mode'], 'smartPlug':{}}
        self._shelly_client = None
        self._shelly_address = None
        self._plug_demo_on = False
        # The routine's last refused command and when it may try again, its reason, and its last target check.
        self._routine_retry = None
        self._routine_note = None
        self._routine_target_read = None
        self._routine_read_at = None
        self._routine_wakes = None  # (night's sessionId, wakes the routine used that night)
        self.tesla = TeslaAdapter(self.state_dir, save=save, clock=self.clock)

    @property
    def plug_demo_following(self):
        return bool(normalize(self.settings.get('connection'))['smartPlug']['followVirtual']
                    and self.active_connection_mode == 'virtual' and self.virtual_car_enabled)

    async def sync_plug_demo(self):
        """Demo only: the verified plug follows the active virtual car's charging."""
        if self.plug_demo_following:
            async with self._lock:
                self.advance_virtual()
                want = self.app_test.state_at(self.settings, self.clock().astimezone(timezone.utc))[0] == 'charging'
        elif self._plug_demo_on:
            want = False
        else:
            return
        async with self._connection_lock:
            adapter = self._shelly_client
            address = normalize(self.settings.get('connection'))['smartPlug']['address']
            runtime = self._connection_runtime['smartPlug']
            if (adapter is None or address is None or self._shelly_address != address
                    or runtime.get('address') != address or runtime.get('status') != 'connected'):
                return
            if runtime.get('switchOn') is want:
                self._plug_demo_on = want
                return
            try:
                await adapter.set_power(want)
                status = await adapter.status()
            except (OSError, ValueError, asyncio.TimeoutError):
                return
            self._connection_runtime['smartPlug'] = {**status, 'address':address, 'status':'connected'}
            self._plug_demo_on = want

    @property
    def active_connection_mode(self):
        return self._connection_runtime['activeMode']

    def _active_tesla_selected(self):
        selected = self.tesla.public_status().get('vehicleId')
        return selected is not None and selected == self.settings.get('activeConnection',{}).get('vehicleId')

    def tesla_snapshot(self):
        """The Tesla in the same fields as the virtual car: its own measurements, the routine's plan."""
        now = self.clock().astimezone(timezone.utc)
        status = self.connections_view()['tesla']
        charge = status.get('chargeState') or {}
        available = (status['authorized'] and self._active_tesla_selected()
                     and charge.get('stale') is False and charge.get('timestampSource') == 'vehicle')
        stamp = now.isoformat().replace('+00:00','Z')
        result = {'state':charge.get('state','offline') if available else 'offline',
                'batteryPercent':int(charge.get('batteryPercent',0)),
                'targetPercent':charge.get('targetPercent',80), 'targetAvailable':'targetPercent' in charge,
                'readyBy':stamp,'windowStart':stamp,'windowEnd':stamp,
                'powerKW':charge.get('powerKW',0) if available else 0,
                'pluggedIn':charge.get('pluggedIn',False),
                'energyKWh':0,'remainingMinutes':charge.get('remainingMinutes',0) if available else 0,
                'monthlySavings':0,'currentRateCents':0,'estimatedCost':0,'sessionSavings':0,
                'updatedAt':charge.get('updatedAt',stamp), 'vehicleName':status.get('vehicleName') or 'Tesla',
                'virtualCar':False,'controlOnly':False,'manualOnly':True,'source':'TeslaFleetAPI',
                'telemetryStale':not available,'energyAvailable':False,'rateAvailable':False,
                'costAvailable':False,'costFinal':False,'savingsAvailable':False,'scheduleAvailable':False,
                'control':control_state(self.settings)}
        routine = self._tesla_routine(charge)
        if routine is None:
            return result
        from . import tesla_routine
        result.update(tesla_routine.snapshot_fields(routine, self.settings, now, charge))
        result['targetAvailable'] = True
        if self._routine_note:
            result['routineIssue'] = self._routine_note
        if available:
            result['state'] = tesla_routine.shown_state(routine, self.settings, now, charge)
        if self.pricing is not None:
            rate = self.pricing.state().get('rateCents')
            result.update(realPricing=True, rateAvailable=rate is not None, currentRateCents=rate or 0.0)
        # Energy and cost of the charge SPARC started, as the virtual car shows its own.
        session = self.history.tesla.current() if self.history is not None else None
        vehicle = status.get('vehicleId')
        if session and session['car']['vehicleId'] == vehicle and session.get('energyKWh') is not None:
            cost = session.get('costUSD')
            result.update(energyKWh=session['energyKWh'], energyAvailable=True,
                          estimatedCost=cost or 0.0, costAvailable=cost is not None and not session.get('unpricedEnergyKWh'),
                          costFinal=session.get('costFinal') is True)
        return result

    def _tesla_routine(self, reading=None):
        """The routine for the active Tesla; None without app_test (no routine to run)."""
        if self.app_test is None or self.active_connection_mode != 'tesla':
            return None
        from .tesla_routine import TeslaRoutine, capacity_kwh, power_kw
        status = self.tesla.public_status()
        vehicle = next((car for car in status.get('vehicles') or [] if car.get('id') == status.get('vehicleId')), None)
        return TeslaRoutine(self.clock, self.pricing, capacity=capacity_kwh(vehicle),
                            power=power_kw(reading if reading is not None else status.get('chargeState')))

    async def activate_connection(self,body,transport,client):
        if not isinstance(body,dict) or set(body) != {'mode'} or body['mode'] not in ('virtual','tesla'):
            raise ValueError('Choose an explicit Tesla or Virtual connection.')
        mode = body['mode']
        if mode == 'tesla':
            status = await self.tesla.check_readiness()
            if not status.get('commandsReady'):
                raise ValueError('Finish Tesla authorization, vehicle selection and virtual-key pairing before activating it.')
            self._observe_tesla(await self.tesla.charge_state())
            charge = self.connections_view()['tesla'].get('chargeState') or {}
            if charge.get('stale') is not False or charge.get('timestampSource') != 'vehicle':
                raise ValueError('Tesla data is stale. Wake the car in the Tesla app, then refresh before activating it.')
        async with self._lock:
            self.advance_virtual()
            if mode == 'tesla':
                old,prices,now = self.history_inputs()
                await asyncio.to_thread(self.history.capture,old,prices,now=now,force=True)
            candidate = deepcopy(self.settings)
            active = {'mode':mode,'activatedAt':self.clock().astimezone(timezone.utc).isoformat().replace('+00:00','Z')}
            if mode == 'tesla':
                active['vehicleId'] = self.tesla.public_status()['vehicleId']
            # The routine keeps running on whichever car is active; a hold set for the other car doesn't carry over.
            if self.app_test is not None and mode != self.active_connection_mode:
                candidate['appTestControl'] = {'manualState': None, 'manualUntil': None}
            candidate['activeConnection'] = active
            candidate = self.command_candidate(candidate,'activate_connection',transport,client)
            self._connection_save(self.state_dir/'settings.json',candidate)
            self.settings = candidate
            self._connection_runtime['activeMode'] = mode
            self._virtual_anchor = self.clock().astimezone(timezone.utc)
            self._routine_retry = self._routine_note = None
            # Plan the night for the car that now charges (its battery, size and power).
            self.refresh_weekly_window()
            self.refresh_smart_plan(force=True, cause='activeCarChanged')
        return {'storedOnly':True,**self.shared_state(client)}

    async def tesla_command(self,body,transport,client,operation='tesla_command',*,check=None):
        """Send one charging command. `check`, given the fresh reading, may refuse it (the routine's last look)."""
        if (not isinstance(body,dict) or set(body)-{'command','value'} or 'command' not in body
                or body['command'] not in ('charge_start','charge_stop','set_charge_limit')
                or (body['command'] == 'set_charge_limit' and (set(body) != {'command','value'}
                    or type(body['value']) is not int or not 50 <= body['value'] <= 100))
                or (body['command'] != 'set_charge_limit' and set(body) != {'command'})):
            raise ValueError('Choose Charge now, Stop, or a charge limit from 50 to 100 percent.')
        if self.active_connection_mode != 'tesla' or not self._active_tesla_selected():
            raise ValueError('Activate the selected Tesla before sending a charging command.')
        from .tesla import TeslaAsleep, command_problem
        # Read the car first, so a command that can't work is refused with the reason instead of sent.
        try:
            before = await self.tesla.charge_state()
        except TeslaAsleep:
            before = {'asleep':True}
        except (ValueError,OSError,asyncio.TimeoutError):
            # Start needs a fresh reading (cable, location). A failed read never blocks Stop or a new limit.
            if body['command'] == 'charge_start':
                raise
            before = {}
        if before.get('asleep'):
            if not self._can_wake():
                raise ValueError("Your Tesla is asleep. Open the Tesla app to wake it, or sign in with Tesla again "
                                 "and allow Vehicle Commands so SPARC can wake it.")
            if transport == 'routine':
                # Tesla bills each wake: the routine wakes the car only to start a planned charge, a few times a night.
                night = (self.settings.get('overnightRun') or {}).get('sessionId')
                used = self._routine_wakes[1] if self._routine_wakes and self._routine_wakes[0] == night else 0
                if used >= ROUTINE_WAKES_PER_NIGHT:
                    raise ValueError(f"Your Tesla is asleep, and SPARC already woke it {used} times tonight. "
                                     "Open the Tesla app to wake it.")
                self._routine_wakes = (night, used + 1)
                self._routine_log('wake', f'woke the car ({used + 1} of {ROUTINE_WAKES_PER_NIGHT} tonight) to {body["command"]}')
            before = await self.tesla.wake()
        problem = command_problem(body['command'],before,body.get('value')) or (check(before) if check else None)
        if problem:
            raise ValueError(problem)
        if body['command'] == 'charge_start':
            snapshot = self.tesla_snapshot()
            if snapshot['telemetryStale'] or not snapshot['pluggedIn']:
                raise ValueError('Refresh the Tesla and connect its charging cable before starting a charge.')
        result = await self.tesla.command(body['command'],body.get('value'))
        accepted_at = self.clock()
        # Vehicle acceptance cannot be undone if local auditing or read-back fails.
        # Never turn an accepted command into a generic retryable response.
        warning = None
        try:
            await self._connection_event(operation,transport,client,hold=self._owner_hold(operation,body['command']))
        except OSError:
            warning = 'Tesla accepted the command, but its local activity record could not be saved.'
        after = None
        try:
            after = await self.tesla.charge_state()
        except (ValueError,OSError,asyncio.TimeoutError):
            warning = 'Tesla accepted the command. Refresh to confirm its current charging state.'
        # Charging history reuses the reads above; it never adds a Tesla request.
        vehicle = self._tesla_vehicle()
        if vehicle is not None:
            sessions = self.history.tesla
            if body['command'] == 'charge_start':
                saved = self._record_tesla(sessions.open_session,vehicle,before,after,accepted_at)
            elif body['command'] == 'charge_stop':
                saved = self._record_tesla(sessions.stopped,vehicle['id'],after,accepted_at)
            else:
                saved = after is None or self._record_tesla(sessions.observe,vehicle['id'],after,self.clock())
            if not saved and warning is None:
                warning = 'Tesla accepted the command, but SPARC could not save it to charging history.'
        return {**self.tesla_snapshot(),**result,**self.shared_state(client), 'warning':warning}

    def _tesla_vehicle(self):
        status = self.tesla.public_status()
        if not status.get('authorized') or not status.get('vehicleId'):
            return None
        return {'id':status['vehicleId'],'name':status.get('vehicleName')}

    def _record_tesla(self,action,*args):
        """A history write never turns into a failed or retried vehicle command."""
        try:
            action(*args,pricing=self.history_pricing())
            return True
        except (OSError,ValueError,TypeError,KeyError):
            return False

    def _observe_tesla(self,reading=None):
        """Give an explicit read to an open session; close it if its car is no longer selected."""
        vehicle = self._tesla_vehicle()
        self._record_tesla(self.history.tesla.abandon,self.clock(),vehicle['id'] if vehicle else None)
        if vehicle is not None and reading is not None:
            self._record_tesla(self.history.tesla.observe,vehicle['id'],reading,self.clock())

    async def follow_tesla_routine(self):
        """Start and stop the active Tesla wherever the routine would charge the virtual car.

        Every command goes through tesla_command: a fresh reading first, never away from home or unplugged,
        and the car is woken only if the owner allowed it. SPARC only ever stops a charge it started, and never
        undoes the owner's Charge now, Pause or End (app_test holds). After a refusal it waits RETRY_AFTER.
        Returns the command sent, or None."""
        from . import tesla_routine as plan
        if self._tesla_routine() is None or not self._active_tesla_selected():
            return None
        status = self.tesla.public_status()
        now = self.clock().astimezone(timezone.utc)
        if status.get('authorized') and status.get('vehicleId') and status.get('keyPaired') is None:
            # After a restart SPARC hasn't asked Tesla about its key yet. Ask (a read: no command, no wake),
            # at most every RETRY_AFTER, so the routine runs without anyone opening the app.
            await self._routine_readiness(now)
            status = self.tesla.public_status()
        if not status.get('authorized') or not (status.get('commandsReady') or status.get('keyPaired')):
            return None
        reading = status.get('chargeState')
        if not reading:
            # After a restart SPARC hasn't seen the car: read it once, then plan with its battery.
            reading = await self._routine_read(now)
            if not reading:
                return None
            async with self._lock:
                self.refresh_smart_plan(force=True, cause='teslaFirstReading')
        routine = self._tesla_routine(reading)
        wanted, goal = plan.desired(routine, self.settings, now, reading)
        want = wanted == 'charging'
        session = self.history.tesla.current()
        owned = session is not None and session['car']['vehicleId'] == status.get('vehicleId')
        state = reading.get('state')
        # Right after Start, Tesla says "Starting" (waiting) for a while; SPARC's own charge counts as charging.
        charging = state == 'charging' or (owned and state == 'waiting')
        if want == charging:
            self._routine_retry = self._routine_note = None
            if charging and owned:
                await self._read_near_target(routine, now, reading)
            elif charging and self._routine_night(now):
                # A charge SPARC took over, or the reading taken just after SPARC's own Stop (Tesla still says
                # "charging" for a few seconds): look again every RETRY_AFTER so a stale reading can't hide a
                # car that has stopped. A read never wakes the car.
                await self._routine_read(now, reading)
            elif reading.get('pluggedIn') is False:
                # SPARC can't see the cable go in without asking the car. While the routine would charge it,
                # look again every RETRY_AFTER; the next minute acts on what it finds.
                plugged = dict(reading, pluggedIn=True, state='waiting')
                if plan.desired(routine, self.settings, now, plugged)[0] == 'charging':
                    await self._routine_read(now, reading)
            return None
        if not want and not owned and not self._routine_night(now):
            return None  # the owner started this charge outside SPARC, and no night of SPARC's is under way
        if not want and self._pause_cannot_resume(routine, now, reading, goal):
            note = ("SPARC isn't allowed to wake your Tesla, so it keeps charging instead of pausing for cheaper "
                    "hours. Sign in with Tesla again and allow Vehicle Commands to let SPARC pause and resume.")
            if self._routine_note != note:
                self._routine_log('kept_charging', f"plan paused at {int(plan.car_model(reading)['batteryPercent'])}%, "
                                                   "but SPARC can't wake the car to resume, so it keeps charging")
            self._routine_note = note
            return None
        command = 'charge_start' if want else 'charge_stop'
        retry = self._routine_retry
        if retry and retry[0] == command and now < retry[1]:
            return None

        def still_wanted(fresh):
            # The car's own reading has the last word: never charge past the routine's target.
            if plan.desired(self._tesla_routine(fresh), self.settings, self.clock().astimezone(timezone.utc), fresh)[0] != 'charging':
                return f"Your Tesla is at {int(plan.car_model(fresh)['batteryPercent'])}%, so the routine doesn't need to charge it now."
            return None

        try:
            async with self._connection_lock:
                if self.active_connection_mode != 'tesla' or not self._active_tesla_selected():
                    return None
                await self.tesla_command({'command':command}, 'routine', None,
                                         'routine_start' if want else 'routine_stop', check=still_wanted if want else None)
        except (ValueError, OSError, asyncio.TimeoutError) as error:
            self._routine_retry = (command, now + plan.RETRY_AFTER)
            self._routine_note = str(error) or 'Tesla did not answer.'
            self._routine_log(command + '_failed', self._routine_note)
            return None
        self._routine_retry = None
        self._routine_note = None
        fresh = self.tesla.public_status().get('chargeState') or reading
        self._routine_log(command, f"at {int(plan.car_model(fresh)['batteryPercent'])}%")
        return command

    def _can_wake(self):
        return (self.tesla.public_status().get('permissions') or {}).get('wake') is True

    def _pause_cannot_resume(self, routine, now, reading, goal):
        """True when the routine would pause a charge for cheaper hours that it couldn't restart: a Tesla falls
        asleep while paused, and SPARC may not wake it. Then the car keeps charging, so it's never left short.
        The owner's own Pause or Stop, the target, and the end of the night still stop it."""
        from . import tesla_routine as plan
        if self._can_wake() or not self._routine_night(now):
            return False
        held, until = routine.control_state(self.settings)
        if held is not None and (until is None or now < until):
            return False
        target = goal.target if goal else self.settings['weekly']['targetPercent']
        return plan.car_model(reading)['batteryPercent'] < target - 1e-8

    def _routine_log(self, event, detail):
        """What the Tesla routine did, kept on the Pi (last ROUTINE_LOG_SIZE events) for GET /api/routine-log."""
        entry = {'at': self.clock().astimezone(timezone.utc).isoformat(), 'event': event, 'detail': detail,
                 'night': (self.settings.get('overnightRun') or {}).get('sessionId')}
        log = (self.routine_log_view() + [entry])[-ROUTINE_LOG_SIZE:]
        self._routine_events = log
        try:
            self._connection_save(self.state_dir/'tesla-routine-log.json', {'events': log})
        except (OSError, TypeError, ValueError):
            pass  # the log never stops the routine

    def routine_log_view(self):
        if getattr(self, '_routine_events', None) is None:
            try:
                saved = json.loads((self.state_dir/'tesla-routine-log.json').read_text())
                events = saved.get('events') if isinstance(saved, dict) else None
                self._routine_events = [e for e in events if isinstance(e, dict)][-ROUTINE_LOG_SIZE:] if isinstance(events, list) else []
            except (OSError, ValueError):
                self._routine_events = []
        return list(self._routine_events)

    async def _routine_readiness(self, now):
        from .tesla_routine import RETRY_AFTER
        checked = getattr(self, '_routine_ready_at', None)
        if checked is not None and now - checked < RETRY_AFTER:
            return
        self._routine_ready_at = now
        async with self._connection_lock:
            try:
                await self.tesla.check_readiness()
            except (ValueError, OSError, asyncio.TimeoutError):
                pass

    def _routine_night(self, now):
        """True while a priced night SPARC plans (weekly routine, Apple Calendar or campaign) is under way.

        Then SPARC runs the car's charging even if the charge began without it: a Tesla starts charging by
        itself when it is plugged in. The owner's Charge now in SPARC still wins (desired() keeps it charging)."""
        from .app_test import smart_plan_enabled
        if not smart_plan_enabled(self.settings, now):
            return False
        try:
            start = datetime.fromisoformat(self.settings['overnightRun']['start']).astimezone(timezone.utc)
        except (KeyError, TypeError, ValueError):
            return False
        return start <= now

    async def _routine_read(self, now, reading=None):
        """One read for the routine, at most every RETRY_AFTER and never while the last reading is newer.
        It never wakes the car: an asleep car answers with its last report."""
        from .tesla_routine import RETRY_AFTER
        try:
            seen = datetime.fromisoformat(str(reading['updatedAt']).replace('Z','+00:00')) if reading else None
        except (KeyError, ValueError):
            seen = None
        if any(moment is not None and now - moment < RETRY_AFTER for moment in (self._routine_read_at, seen)):
            return None
        self._routine_read_at = now
        async with self._connection_lock:
            try:
                return await self.tesla.charge_state()
            except (ValueError, OSError, asyncio.TimeoutError):
                return None

    async def _read_near_target(self, routine, now, reading):
        """While SPARC's charge runs, read the car when it should reach the routine's target, so the routine
        stops it there rather than at the next 15-minute check."""
        from .tesla_routine import TARGET_READ_SPACING, target_reached_at
        due = target_reached_at(routine, self.settings, now, reading)
        last = self._routine_target_read
        if due is None or now < due or (last is not None and now - last < TARGET_READ_SPACING):
            return
        self._routine_target_read = now
        async with self._connection_lock:
            try:
                fresh = await self.tesla.charge_state()
            except (ValueError, OSError, asyncio.TimeoutError):
                return
            self._observe_tesla(fresh)

    async def poll_tesla_session(self):
        """Read the Tesla only while a charge SPARC started is open (see tesla_history)."""
        sessions = self.history.tesla
        due = sessions.poll_due(self.clock())
        if due is None:
            return False
        async with self._connection_lock:
            if sessions.poll_due(self.clock()) != due:
                return False  # a Start/Stop or refresh just read the car
            vehicle = self._tesla_vehicle()
            if vehicle is None or vehicle['id'] != due:
                self._record_tesla(sessions.abandon,self.clock())
                return False
            try:
                reading = await self.tesla.charge_state()
            except (ValueError,OSError,asyncio.TimeoutError):
                self._record_tesla(sessions.read_failed,due,self.clock())
                return True
            try:
                sessions.observe(due,reading,self.clock(),polled=True,pricing=self.history_pricing())
            except (OSError,ValueError,TypeError,KeyError):
                return True
            return True

    def connections_view(self):
        runtime = {**self._connection_runtime, 'tesla':self.tesla.public_status()}
        return view(self.settings, runtime, self.clock())

    async def refresh_connections(self):
        """Read the local meter; it never actuates or polls billable Tesla APIs."""
        async with self._connection_lock:
            address = normalize(self.settings.get('connection'))['smartPlug']['address']
            marker = self.state_dir/'smart-plug-secret.json'
            if not address or not marker.exists():
                return
            try:
                saved = json.loads(marker.read_text())
                if saved.get('address') != address:
                    return
                adapter = self._shelly_client
                if adapter is None or self._shelly_address != address:
                    adapter = ShellyClient(address, password=saved.get('password'))
                    result = await adapter.probe()
                    if saved.get('deviceId') != result['deviceId']:
                        raise ValueError('The saved plug changed.')
                    self._shelly_client, self._shelly_address = adapter, address
                else:
                    result = await adapter.status()
                self._connection_runtime['smartPlug'] = {**result,'address':address,'status':'connected'}
            except (OSError, ValueError, asyncio.TimeoutError):
                self._shelly_client = None
                self._connection_runtime['smartPlug'] = {'address':address,'status':'error',
                    'error':'The saved plug could not be read. Connect it again to verify its identity and meter.'}

    def virtual_profile_name(self):
        names = {'cybertruck':'Cybertruck', 'model_x':'Model X', 'model_3':'Model 3'}
        return names[normalize(self.settings.get('connection'))['virtual']['model']]

    async def _connection_event(self, operation, transport, client, hold=None):
        async with self._lock:
            candidate = self.settings
            if hold is not None:
                # The same hold Charge now, Pause and End set on the virtual car: the routine leaves the owner's choice alone.
                value = self.app_test.command_value(hold, candidate)
                if value.get('manualState') and value.get('manualUntil') is None:
                    # With no schedule to end it, a real car's hold lasts 12 hours, never until some later night.
                    until = self.clock().astimezone(timezone.utc) + timedelta(hours=HOLD_HOURS)
                    value['manualUntil'] = until.isoformat().replace('+00:00','Z')
                candidate = dict(candidate, appTestControl=value)
            candidate = self.command_candidate(candidate, operation, transport, client)
            self._connection_save(self.state_dir/'settings.json', candidate)
            self.settings = candidate

    def _owner_hold(self, operation, command):
        if self.app_test is None or operation.startswith('routine_'):
            return None
        from .tesla_routine import hold_for
        return hold_for(operation, command)

    def _saved_plug_password(self, address):
        path = self.state_dir/'smart-plug-secret.json'
        if not path.exists():
            return None
        try:
            saved = json.loads(path.read_text())
            if saved.get('address') == address:
                return saved.get('password')
        except (OSError, ValueError, AttributeError):
            raise ValueError('The saved local plug credential needs review on the Pi.') from None
        return None

    async def connection_dispatch(self, operation, body, transport, client):
        if not isinstance(body, dict):
            raise ValueError('Send connection settings as an object.')
        if operation == 'activate_connection':
            return await self.activate_connection(body,transport,client)
        if operation == 'tesla_command':
            return await self.tesla_command(body,transport,client)
        if operation == 'set_connection_settings':
            if (self.active_connection_mode == 'tesla' and isinstance(body.get('virtual'),dict)
                    and {'batteryPercent','pluggedIn'} & set(body['virtual'])):
                raise ValueError('Switch to Virtual before changing the simulated battery or cable.')
            body = deepcopy(body)
            plug = body.get('smartPlug')
            if isinstance(plug,dict) and 'address' in plug:
                plug['address'] = await resolve_shelly_address(plug['address'])
            async with self._lock:
                self.advance_virtual()
                candidate = updated(self.settings, body, self.clock(), last_writer_wins=True)
                if candidate.get('virtualCarState') != self.settings.get('virtualCarState'):
                    old, prices, now = self.history_inputs()
                    await asyncio.to_thread(self.history.capture, old, prices, now=now, force=True)
                candidate = self.command_candidate(candidate, operation, transport, client)
                if self.pricing is not None:
                    self.refresh_smart_plan(force=True, cause='connectionSettingsChanged', settings=candidate)
                # refresh_smart_plan can legitimately skip a completed session.
                if self.settings != candidate and self.settings.get('connection') != candidate.get('connection'):
                    self._connection_save(self.state_dir/'settings.json', candidate)
                    self.settings = candidate
                elif self.settings.get('controlState') != candidate.get('controlState'):
                    self._connection_save(self.state_dir/'settings.json', candidate)
                    self.settings = candidate
                return {'storedOnly':True, **self.shared_state(client)}

        if operation == 'check_smart_plug':
            if set(body)-{'password'}:
                raise ValueError('Send only the optional local plug password.')
            if 'password' in body and (not isinstance(body['password'],str) or len(body['password'].encode())>256):
                raise ValueError('Enter a valid local plug password.')
            address = normalize(self.settings.get('connection'))['smartPlug']['address']
            if address is None:
                raise ValueError('Save the Shelly plug local IP address first.')
            password = body.get('password') or self._saved_plug_password(address)
            adapter = ShellyClient(address, password=password)
            try:
                result = await adapter.probe()
            except (ValueError, asyncio.TimeoutError):
                self._shelly_client, self._shelly_address = None, None
                self._connection_runtime['smartPlug'] = {'address':address, 'status':'error',
                    'error':'The plug could not be verified. Check its Wi-Fi, local IP and password.'}
                raise ValueError('The plug could not be verified. Check its Wi-Fi, local IP and password.') from None
            async with self._lock:
                if normalize(self.settings.get('connection'))['smartPlug']['address'] != address:
                    raise ValueError('The selected plug changed. Connect the saved address again.')
                self._connection_save(self.state_dir/'smart-plug-secret.json',
                    {'address':address, 'password':password, 'deviceId':result['deviceId']})
                self._shelly_client, self._shelly_address = adapter, address
                self._connection_runtime['smartPlug'] = {**result, 'address':address, 'status':'connected'}
            return {'readOnlyProbe':True, **self.shared_state(client)}

        if operation == 'set_smart_plug_power':
            if set(body) != {'on'} or type(body['on']) is not bool:
                raise ValueError('Choose an explicit plug On or Off command.')
            address = normalize(self.settings.get('connection'))['smartPlug']['address']
            adapter = self._shelly_client
            if adapter is None or address != self._shelly_address:
                raise ValueError('Connect and verify the selected plug before controlling it.')
            result = await adapter.set_power(body['on'])
            await self._connection_event(operation, transport, client)
            try:
                status = await adapter.status()
                self._connection_runtime['smartPlug'] = {**status, 'address':address, 'status':'connected'}
            except (ValueError, asyncio.TimeoutError):
                self._connection_runtime['smartPlug'] = {'address':address, 'status':'error',
                    'error':'The command was accepted, but current relay status could not be read. Reconnect before retrying.'}
            return {**result, **self.shared_state(client)}

        if operation == 'tesla_authorize':
            if body:
                raise ValueError('Begin Tesla authorization without extra fields.')
            return await self.tesla.authorize_start(client.get('id') if client else None)
        if operation == 'tesla_complete_authorization':
            if set(body) != {'code','state'}:
                raise ValueError('Complete Tesla authorization with its code and state.')
            await self.tesla.complete(body['code'], body['state'], client.get('id') if client else None)
            await self._connection_event(operation, transport, client)
        elif operation == 'tesla_refresh':
            if body:
                raise ValueError('Refresh Tesla without extra fields.')
            await self.tesla.vehicles()
            self._observe_tesla()
            if self.tesla.public_status().get('vehicleId'):
                await self.tesla.check_readiness()
                self._observe_tesla(await self.tesla.charge_state())
        elif operation == 'tesla_wake':
            # Only on the owner's tap: a wake is billed, and Tesla allows three a minute.
            if body:
                raise ValueError('Wake the Tesla without extra fields.')
            self._observe_tesla(await self.tesla.wake())
        elif operation in ('tesla_set_home','tesla_clear_home'):
            if body:
                raise ValueError('Set or forget the Tesla home without extra fields.')
            if operation == 'tesla_set_home':
                await self.tesla.set_home()
            else:
                await self.tesla.clear_home()
            await self._connection_event(operation, transport, client)
        elif operation == 'tesla_select_vehicle':
            if set(body) != {'vehicleId'}:
                raise ValueError('Select a Tesla from the authorized vehicle list.')
            if self.active_connection_mode == 'tesla' and body['vehicleId'] != self.settings['activeConnection']['vehicleId']:
                raise ValueError('Switch to Virtual before selecting a different Tesla.')
            await self.tesla.select_vehicle(body['vehicleId'])
            self._observe_tesla()
            await self._connection_event(operation, transport, client)
            self._observe_tesla(await self.tesla.charge_state())
        elif operation == 'tesla_disconnect':
            account = body.get('accountId')
            if set(body)-{'accountId'} or ('accountId' in body and (not isinstance(account,str)
                    or re.fullmatch(r'[a-z0-9]{1,32}',account) is None)):
                raise ValueError('Disconnect Tesla, or one Tesla account, without extra fields.')
            # Home must never point at a car SPARC can no longer reach.
            if self.active_connection_mode == 'tesla':
                tesla = self.tesla.public_status()
                if account is None or account == tesla.get('accountId') or len(tesla.get('accounts') or []) <= 1:
                    raise ValueError('Switch to the virtual car before removing the Tesla account in use.')
            if account is None:
                await self.tesla.disconnect()
            else:
                await self.tesla.disconnect(account)
            self._observe_tesla()
            await self._connection_event(operation, transport, client)
        else:
            raise ValueError('Choose a supported connection action.')
        return self.shared_state(client)
