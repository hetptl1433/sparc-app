// Tesla's own picture of a car, from the image service behind tesla.com's design studio: the same
// picture the iPhone shows (ios/SPARC/Sources/Core/TeslaRender.swift; keep the two tables in step).
// The model and year come from the VIN; paint, wheels and trim from the car's last data read.
//
// The option codes per body generation follow MMM-Powerwall's compositor table
// (github.com/MikeBishop/MMM-Powerwall, compositor.js, MIT License, © Mike Bishop).
// The service is not documented: a car it can't draw keeps SPARC's own art.
(function (root) {
  'use strict';
  const SIZE = 1920;
  const MODEL_CODES = {models: 'ms', models2: 'ms', lychee: 'ms', model3: 'm3', modelx: 'mx', tamarind: 'mx',
    modely: 'my', cybertruck: 'ct'};
  const VIN_MODELS = {S: 'ms', '3': 'm3', X: 'mx', Y: 'my', C: 'ct'};
  const PAINTS = {
    white: 'PPSW', pearl: 'PPSW', pearlwhite: 'PPSW', pearlwhitemulticoat: 'PPSW', solidwhite: 'PBCW',
    black: 'PBSB', solidblack: 'PBSB', obsidianblack: 'PMBL', metallicblack: 'PMBL',
    midnightsilver: 'PMNG', midnightsilvermetallic: 'PMNG', steelgrey: 'PMNG', silver: 'PMSS', silvermetallic: 'PMSS',
    blue: 'PPSB', deepblue: 'PPSB', deepbluemetallic: 'PPSB', signatureblue: 'PPSB', metallicblue: 'PMMB',
    red: 'PPMR', redmulticoat: 'PPMR', signaturered: 'PPSR', brown: 'PMAB', metallicbrown: 'PMAB',
    titaniumcopper: 'PPTI', dolphingrey: 'PMTG', green: 'PMSG', metallicgreen: 'PMSG',
    quicksilver: 'PN00', stealthgrey: 'PN01', stealthgray: 'PN01', lunarsilver: 'PN02',
    midnightcherryred: 'PR00', ultrared: 'PR01', diamondblack: 'PX02', blackdiamond: 'PX02',
    frostblue: 'PB00', glacierblue: 'PB01', marineblue: 'PB02'
  };
  const wheel = (code, trim, trimAWD, interior) => ({code, trim, trimAWD, interior});
  const withCode = (w, code) => wheel(code, w.trim, w.trimAWD, w.interior);
  const gemini19 = wheel('WY19B', 'MTY09', null, 'INPB0');
  const aperture18 = wheel('WY18P', 'MTY61', 'MTY77', 'IBB3');
  const crossflow19 = wheel('WY19P', 'MTY60', 'MTY48', 'IPB12');
  const arachnid21 = wheel('WY21A', 'MTY70', null, 'IPB14');
  const aero18 = wheel('W38B'), sport19 = wheel('W39B'), performance20 = wheel('W32P'), gunpowder20 = wheel('W33D');
  const photon18 = wheel('W38A', 'MT369', null, 'IPB2');
  const nova19 = wheel('W39G', 'MT369', 'MT370', 'IPB2');
  const warp20 = wheel('W30A', 'MT371', null, 'IPB4');
  const slipstream19 = wheel('WT19'), aeroturbine19 = wheel('WTAS'), turbine21 = wheel('WTSG');
  const tempest19 = wheel('WS90', 'MTS13', null, 'IBE00');
  const aeroturbine20 = wheel('WT20'), slipstream20 = wheel('WTSC'), turbine22 = wheel('WT22'), onyx22 = wheel('WTUT');
  const cyberstream20 = wheel('WX00', 'MTX10', null, 'IBE00');
  const gen = (model, first, last, configurator, paints, wheels, defaultWheel) =>
    ({model, first, last, configurator, paints, wheels, defaultWheel});
  // Each body generation, oldest first. Wheel names match by prefix, longest first.
  const GENERATIONS = [
    gen('my', 2020, 2025, false, ['PPSW', 'PBSB', 'PMNG', 'PPSB', 'PPMR', 'PN00', 'PN01', 'PR00', 'PR01'],
      {gemini19, apollo19: gemini19, apollo19metallicshadow: withCode(gemini19, 'WY19C'),
        induction20: withCode(gemini19, 'WY20P'), uberturbine21: wheel('WY21P', 'MTY12', null, 'INPB0')}, gemini19),
    gen('my', 2025, null, true, ['PN01', 'PPSW', 'PX02', 'PN00', 'PR01', 'PB01', 'PB02', 'PPSB'],
      {aperture18, photon18: aperture18, crossflow19, helix20: withCode(crossflow19, 'WY20B'), arachnid21,
        uberturbine21: arachnid21}, crossflow19),
    gen('m3', 2017, 2023, false, ['PPSW', 'PBSB', 'PMNG', 'PPSB', 'PPMR', 'PMBL', 'PMSS'],
      {pinwheel18: aero18, aero18, pinwheelrefresh18: wheel('W40B'), stiletto19: sport19, sport19, sportwheel19: sport19,
        aeroturbine19: sport19, gemini19: sport19, stilettorefresh19: wheel('W41B'), stiletto20: performance20,
        stiletto20dark: wheel('W32D'), performance20, performancewheel20: performance20, uberturbine20: gunpowder20,
        zerog20: gunpowder20}, aero18),
    gen('m3', 2024, null, true, ['PN01', 'PPSW', 'PPSB', 'PBSB', 'PR01', 'PN00', 'PX02', 'PB02'],
      {prismata18: wheel('W38C', 'MT367', null, 'IBB4'), photon18, glider18: photon18, nova18: photon18, nova19,
        helix19: nova19, warp20, performance20: warp20}, photon18),
    gen('ms', 2012, 2020, false, ['PPSW', 'PBCW', 'PBSB', 'PMBL', 'PMNG', 'PMSS', 'PMTG', 'PPTI', 'PMAB', 'PMSG', 'PPSB', 'PMMB', 'PPMR', 'PPSR'],
      {base19: slipstream19, slipstream19, aero19: aeroturbine19, aeroturbine19, turbine19: aeroturbine19,
        arachnid21grey: turbine21, arachnid21black: turbine21, arachnid21silver: aeroturbine19, super21gray: turbine21,
        super21silver: wheel('WTSS'), silver21: wheel('WT21'), charcoal21: turbine21, twinturbine21: wheel('WTTB')}, slipstream19),
    gen('ms', 2021, 2025, true, ['PPSW', 'PBSB', 'PMNG', 'PPSB', 'PPMR', 'PN01', 'PR01', 'PN02'],
      {cardenio19: tempest19, tempest19, arachnid21: withCode(tempest19, 'WS11')}, tempest19),
    gen('ms', 2025, null, true, ['PN01', 'PPSW', 'PX02', 'PB00', 'PR01', 'PN02'], {}, wheel('WS93', 'MTS22', null, 'IBE01')),
    gen('mx', 2015, 2020, false, ['PPSW', 'PBCW', 'PBSB', 'PMBL', 'PMNG', 'PMSS', 'PPSB', 'PPMR'],
      {aeroturbine20, slipstream20, slipstream20silver: aeroturbine20, aeroturbine22: turbine22, turbine22,
        turbine22dark: onyx22, onyx22black: onyx22}, aeroturbine20),
    gen('mx', 2021, 2025, true, ['PPSW', 'PBSB', 'PMNG', 'PPSB', 'PPMR'],
      {cyberstream20, newturbine22: withCode(cyberstream20, 'WX20')}, cyberstream20),
    gen('mx', 2025, null, true, ['PN01', 'PPSW', 'PX02', 'PB00', 'PR01', 'PN02'], {}, wheel('WX02', 'MTX22', null, 'IBE01'))
  ];

  const normalize = (value) => String(value == null ? '' : value).toLowerCase().replace(/[^a-z0-9]/g, '');

  /** ms, m3, mx, my or ct: Tesla's own car type when known, otherwise the VIN's fourth character. */
  function model(carType, vin) {
    const known = MODEL_CODES[normalize(carType)];
    if (known) return known;
    return typeof vin === 'string' && vin.length === 17 ? VIN_MODELS[vin[3].toUpperCase()] || null : null;
  }

  /** The VIN's tenth character is the model year. */
  function modelYear(vin) {
    if (typeof vin !== 'string' || vin.length !== 17) return null;
    const code = vin[9].toUpperCase(), index = 'ABCDEFGHJKLMNPRSTVWXY'.indexOf(code);
    if (index >= 0) return 2010 + index;
    const digit = Number(code);
    return Number.isInteger(digit) && digit >= 1 && digit <= 9 ? 2030 + digit : null;
  }

  function pickGeneration(code, paint, wheelKey, year) {
    let candidates = GENERATIONS.filter((g) => g.model === code);
    if (year != null) {
      const ofYear = candidates.filter((g) => g.first <= year && (g.last == null || year <= g.last));
      if (ofYear.length) candidates = ofYear;
    }
    if (paint) {
      const painted = candidates.filter((g) => g.paints.includes(paint));
      if (painted.length) candidates = painted;
    }
    if (wheelKey) {
      for (const g of candidates) {
        const name = Object.keys(g.wheels).sort((a, b) => b.length - a.length).find((key) => wheelKey.startsWith(key));
        if (name) return [g, g.wheels[name]];
      }
    }
    const newest = candidates[candidates.length - 1];
    return newest ? [newest, newest.defaultWheel] : null;
  }

  function isDualMotor(badge) {
    const value = normalize(badge);
    return value.startsWith('p') || /\d+d$/.test(value);
  }

  function address(g, w, paint, badge) {
    const trim = w.trimAWD && isDualMotor(badge) ? w.trimAWD : w.trim;
    const codes = [trim, paint, w.code, w.interior].filter(Boolean);
    const query = [`model=${g.model}`, 'view=STUD_3QTR', `size=${SIZE}`, 'bkba_opt=1'];
    if (g.configurator) {
      query.push('context=design_studio_2', 'crop=0,0,0,0', 'overlay=0', 'options=' + codes.map((c) => '$' + c).join(','));
      return 'https://static-assets.tesla.com/configurator/compositor?' + query.join('&');
    }
    query.push('options=' + codes.join(','));
    return 'https://static-assets.tesla.com/v1/compositor/?' + query.join('&');
  }

  /** The exact car first, then its usual paint, then also its usual wheels. A Cybertruck keeps SPARC's art. */
  function urls(vehicle) {
    const car = vehicle || {}, look = car.look || {};
    const code = model(look.carType, car.vin);
    if (!code || code === 'ct') return [];
    const paint = PAINTS[normalize(look.exteriorColor)] || null;
    const picked = pickGeneration(code, paint, normalize(look.wheelType), modelYear(car.vin));
    if (!picked) return [];
    const [g, w] = picked;
    const chosen = paint && g.paints.includes(paint) ? paint : g.paints[0];
    const list = [address(g, w, chosen, look.trimBadging), address(g, w, g.paints[0], look.trimBadging),
      address(g, g.defaultWheel, g.paints[0], null)];
    return list.filter((value, index) => list.indexOf(value) === index);
  }

  // Framing, as on the iPhone (CarRenderView.frame): cut the empty canvas around the car and centre it in a
  // 3:2 frame, the shape of SPARC's Cybertruck art. Tesla's service allows any page to read its pictures.
  function frame(image) {
    const width = image.naturalWidth, height = image.naturalHeight;
    if (!width || !height || width * height > 12000000) return null;
    const source = document.createElement('canvas');
    source.width = width; source.height = height;
    const context = source.getContext('2d', {willReadFrequently: true});
    context.drawImage(image, 0, 0);
    const pixels = context.getImageData(0, 0, width, height).data;
    // The car is the rows and columns with several solid pixels; a few faint specks near the edges are not.
    const columns = new Uint32Array(width), rows = new Uint32Array(height);
    for (let y = 0; y < height; y++) {
      const row = y * width * 4;
      for (let x = 0; x < width; x++) if (pixels[row + x * 4 + 3] > 64) { columns[x]++; rows[y]++; }
    }
    const first = (list) => list.findIndex((count) => count >= 4);
    const last = (list) => { for (let i = list.length - 1; i >= 0; i--) if (list[i] >= 4) return i; return -1; };
    const minX = first(columns), maxX = last(columns), minY = first(rows), maxY = last(rows);
    if (minX < 0 || minY < 0 || maxX <= minX || maxY <= minY || (maxX - minX >= width - 2 && maxY - minY >= height - 2)) return null;
    const carWidth = maxX - minX + 1, carHeight = maxY - minY + 1;
    let canvasWidth = carWidth / 0.94, canvasHeight = canvasWidth / 1.5;
    if (carHeight > canvasHeight * 0.9) { canvasHeight = carHeight / 0.9; canvasWidth = canvasHeight * 1.5; }
    const framed = document.createElement('canvas');
    framed.width = Math.round(canvasWidth); framed.height = Math.round(canvasHeight);
    // The whole picture is drawn with the car centred, so its soft shadow stays.
    framed.getContext('2d').drawImage(image, framed.width / 2 - (minX + carWidth / 2), framed.height / 2 - (minY + carHeight / 2));
    return framed.toDataURL('image/webp', 0.9);
  }

  function fetchImage(url) {
    return new Promise((resolve) => {
      const image = new Image();
      image.crossOrigin = 'anonymous';
      image.decoding = 'async';
      const timer = setTimeout(() => { image.src = ''; resolve(null); }, 20000);
      image.onload = () => { clearTimeout(timer); resolve(image); };
      image.onerror = () => { clearTimeout(timer); resolve(null); };
      image.src = url;
    });
  }

  // Each framed picture is kept on the Pi screen, so it shows at once after a restart and without internet.
  const STORE = 'sparc.carRender.frame-2:';
  const loads = new Map();
  function stored(key) {
    try { return root.localStorage.getItem(STORE + key); } catch (error) { return null; }
  }
  function keep(key, value) {
    try {
      for (let i = root.localStorage.length - 1; i >= 0; i--) {
        const name = root.localStorage.key(i);
        if (name && name.startsWith(STORE) && name !== STORE + key) root.localStorage.removeItem(name);
      }
      root.localStorage.setItem(STORE + key, value);
    } catch (error) { /* a full or missing store only means the picture is fetched again next time */ }
  }

  /** The framed picture (a data URL) for these addresses, or null. The first address that answers wins;
   * a car that couldn't be fetched is tried again after ten minutes. */
  function load(list) {
    if (!Array.isArray(list) || !list.length) return Promise.resolve(null);
    const key = list.join('|');
    const saved = stored(key);
    if (saved) return Promise.resolve(saved);
    const pending = loads.get(key);
    if (pending && (pending.value !== null || Date.now() - pending.at < 600000)) return pending.promise;
    const entry = {at: Date.now(), value: undefined};
    entry.promise = (async () => {
      for (const url of list) {
        const image = await fetchImage(url);
        let framed = null;
        try { framed = image && frame(image); } catch (error) { framed = null; }
        if (framed) { keep(key, framed); entry.value = framed; return framed; }
      }
      entry.value = null; entry.at = Date.now();
      return null;
    })();
    loads.set(key, entry);
    return entry.promise;
  }

  root.TeslaRender = {model, modelYear, urls, load};
})(typeof window !== 'undefined' ? window : globalThis);
