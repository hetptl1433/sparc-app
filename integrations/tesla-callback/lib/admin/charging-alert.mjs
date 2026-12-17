import { createHash } from 'node:crypto';
import { chargingPhone, linkedOwner, notify } from './accounts.mjs';

const central = new Intl.DateTimeFormat('en-US', {
  timeZone: 'America/Chicago', month: 'short', day: 'numeric', year: 'numeric', weekday: 'short',
  hourCycle: 'h23', hour: 'numeric',
});

function alertText(kind, values, now) {
  const { year, month, day, hour, weekday } = Object.fromEntries(
    central.formatToParts(now).map(part => [part.type, part.value]));
  const date = month + ' ' + day;
  const period = date + ' ' + year;
  if (kind === 'advice') {
    const { observedAt, lowCents, batteryPercent, tomorrowPercent, canSkip, reservePercent } = values;
    const age = now - Date.parse(observedAt);
    if (+hour < 17 || +hour >= 23 || !(age >= 0 && age <= 1800000)
        || !Number.isFinite(lowCents) || lowCents < 2 || typeof canSkip !== 'boolean'
        || ![batteryPercent, tomorrowPercent, reservePercent].every(n => Number.isInteger(n) && n >= 0 && n <= 100)
        || reservePercent < 20 || (canSkip && batteryPercent - tomorrowPercent < reservePercent)) return null;
    const title = (canSkip ? 'Consider skipping tonight' : 'Keep tonight’s charge') + ' · ' + date;
    const reason = canSkip
      ? 'A typical drive leaves room for a ' + reservePercent + '% reserve. Keep your plan for longer trips.'
      : 'A longer drive could leave less than ' + reservePercent + '% in reserve.';
    const body = 'Battery ' + batteryPercent + '%. Estimated use tomorrow ' + tomorrowPercent +
      '%. Tonight’s forecast low is ' + lowCents.toFixed(1) + '¢/kWh. ' + reason + ' Your schedule still applies.';
    return { title, body, period };
  }
  const weekly = kind === 'weekly';
  if (+hour < 8 || +hour >= 12 || (weekly ? weekday !== 'Mon' : kind !== 'daily')) return null;
  const { energyKWh, costUSD, savedUSD, weeklyKWh } = values;
  if (!Number.isFinite(energyKWh) || energyKWh <= 0) return null;
  const title = (weekly ? 'Your last 7 nights' : 'Last night’s charge') + ' · ' + date;
  const details = [energyKWh.toFixed(1) + ' kWh added.'];
  if (Number.isFinite(costUSD)) {
    details.push('Supply cost $' + costUSD.toFixed(2) + '.');
    if (Number.isFinite(savedUSD)) {
      details.push('$' + Math.abs(savedUSD).toFixed(2) + (savedUSD >= 0 ? ' saved' : ' extra') + ' vs fixed supply.');
    }
  }
  if (weekly && Number.isFinite(weeklyKWh) && weeklyKWh >= 0) {
    details.push('Expect to replenish about ' + weeklyKWh.toFixed(1) + ' kWh this week.');
  }
  return { title, body: details.join(' '), period };
}

export async function chargingAlert(env, input, device, now, fetchImpl, deliver) {
  const { alert, values, sentAt, remoteBoxId, installation } = input ?? {};
  if (!values || !(Math.abs(now - Date.parse(sentAt)) <= 300000)
      || !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(remoteBoxId)) return 400;
  const note = alertText(alert, values, now);
  if (!note) return 400;
  const owner = await linkedOwner(env, device, remoteBoxId, fetchImpl);
  if (!owner) return 403;
  const recipient = await chargingPhone(env, owner, device, installation, fetchImpl);
  if (!recipient) return 403;
  // One inbox row claims the push even if two retries race or the box lost the acknowledgement.
  const digest = createHash('sha256').update([owner, device, installation, alert, note.period].join('|')).digest('hex');
  const id = [digest.slice(0, 8), digest.slice(8, 12), '5' + digest.slice(13, 16),
    'a' + digest.slice(17, 20), digest.slice(20, 32)].join('-');
  const delivery = await notify(env, { id, recipient, userId: owner, boxDevice: device, title: note.title, body: note.body,
    source: 'auto', expires: alert === 'advice' ? 0 : undefined }, fetchImpl, deliver);
  return delivery.saved ? 200 : 503;
}
