#!/usr/bin/env node
// Offline renderer for the Sakuragaoka Station sound set.
//
// The Three.js original (src/core/audio.js) synthesizes every sound with WebAudio. Godot cannot
// run that live graph, so the same pure JS synthesis functions are evaluated here and the output
// is written as 16-bit mono 48 kHz WAV files under audio/.
//
// Usage:
//   node tools/export_audio.mjs                       # generate the added scene + gameplay keys
//   node tools/export_audio.mjs --only=ugu0,crow0     # generate selected keys
//   node tools/export_audio.mjs --all-synth           # regenerate every synth/music/gameplay key
//   node tools/export_audio.mjs --src=<path to audio.js> --out=<audio directory>
//
// Not regenerated here: wind.wav, town.wav and trainRoll.wav. They are renders of the original
// live loop graphs (buildWind/buildTown/buildTrain), not of a pure synth function; the first
// migration pass produced them with a separate offline capture that is not part of this repo.
// Keeping the shipped beds untouched avoids silently replacing them with a different render.
// The gameplay keys (dog/eating/ball/pat/shoji/room tone) are new content for the Godot project,
// not part of the Three.js source's sound set.

import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '..');
const DEFAULT_SRC = path.resolve(ROOT, '..', '樱花车站场景', 'sakuragaoka-station-main', 'src', 'core', 'audio.js');
const args = Object.fromEntries(process.argv.slice(2).map((a) => {
	const m = /^--([^=]+)(?:=(.*))?$/.exec(a);
	return m ? [m[1], m[2] === undefined ? true : m[2]] : [a, true];
}));
const SRC = args.src ? path.resolve(String(args.src)) : DEFAULT_SRC;
const OUT = args.out ? path.resolve(String(args.out)) : path.join(ROOT, 'audio');
const SR = 48000;

// Keys added after the initial 25-file pass.
const NEW_KEYS = ['trainBrakeA', 'trainBrakeB', 'ugu0', 'ugu1', 'crow0', 'crow1', 'carPass', 'mopedPass'];

// Pure synthKey() keys from src/core/audio.js (everything except the loop beds and music).
const SYNTH_KEYS = [
	'doorOpen', 'doorClose', 'airRel', 'bike', 'vending', 'clkHi', 'clkLo', 'bell0', 'bell1',
	'meow0', 'meow1', 'meow2', 'sp0', 'sp1', 'sp2', 'sp3', 'sp4', 'sp5',
	'ugu0', 'ugu1', 'crow0', 'crow1',
];

// Music / chime compositions assembled from cached note buffers (see synthKey `n:inst:midi`).
const MUSIC_KEYS = ['doorChime', 'announceChime', 'departMelody', 'cafeMusic'];

// New gameplay sounds (pets + the walkable house interior). These are original additions for the
// Godot project, not part of the source scene's sound set.
const GAMEPLAY_KEYS = [
	'dogBark0', 'dogBark1', 'dogWhine', 'dogSnore', 'eatCrunch', 'ballBounce', 'pawStep', 'pat',
	'shojiOpen', 'shojiClose', 'roomTone',
];

function loadSynth() {
	let code = fs.readFileSync(SRC, 'utf8');
	if (!code.includes('export function createAudio')) {
		throw new Error(`not the Sakuragaoka audio module: ${SRC}`);
	}
	code = code.replace('export function createAudio', 'function createAudio');
	// Expose the module-private pure functions and note tables to the renderer below.
	code += `
globalThis.__audio = {
  synthKey, synthNote, noiseLoop, noise, filt, norm, normRms, fadeEdges, mixIn, arr,
  sinT, sm, clamp, clamp01, prng, hashStr, airRelease, TAU,
  addSwept, addDamped, addFormant, burst, thump,
  DEPART, CHIME_NOTES, DOOR_NOTES, CAFE,
};
globalThis.__brake = function (sr, decelSec, key) {
  const r = prng(hashStr(key));
  const x = arr(sr, decelSec + 3.2);
  const vOf = (t) => Math.max(0, 8 * (1 - t / decelSec));

  // friction hiss: pink noise through a band-pass that follows speed (900 + 90 * v Hz)
  const pl = noiseLoop(sr, r, 5, 'pink');
  const fr = arr(sr, decelSec + 3.2);
  for (let i = 0; i < fr.length; i++) fr[i] = pl[i % pl.length];
  filt(fr, sr, 'bp', (t) => 900 + 90 * vOf(t), 0.6);
  for (let i = 0; i < fr.length; i++) {
    const t = i / sr, v = vOf(t);
    let g = v > 0.1 ? 0.05 + 0.08 * clamp01(v / 8) : 0;
    g *= clamp01((decelSec + 0.02 - t) / 0.06);
    fr[i] *= g;
  }
  mixIn(x, fr, sr, 0, 1);

  // brake squeal: 3.02 kHz fundamental + 6.23 kHz partial with slow flutter, only below ~4.6 m/s
  let ph1 = 0, ph2 = 0;
  for (let i = 0; i < x.length; i++) {
    const t = i / sr, v = vOf(t);
    const q = v < 4.6 && v > 0.08 ? sm((4.6 - v) / 2.4) : 0;
    const wob = 0.72 + 0.2 * Math.sin(TAU * 2.1 * t) + 0.08 * Math.sin(TAU * 5.3 * t + 1);
    const f = 3020 + 160 * (1 - clamp01(v / 4.6)) + 70 * Math.sin(TAU * 0.4 * t);
    ph1 += (f + 22 * Math.sin(TAU * 6.3 * t)) / sr;
    ph2 += (f * 2.012 + 44 * Math.sin(TAU * 6.3 * t)) / sr;
    const fade = clamp01((decelSec + 0.02 - t) / 0.06);
    x[i] += 0.08 * q * wob * fade * (sinT(ph1) + 0.22 * sinT(ph2));
  }

  // stopped: bogie clunk + long air release (airRel), same as the original brakeVoice ending
  mixIn(x, airRelease(sr, r), sr, decelSec - 0.02, 0.8);
  fadeEdges(x, sr, 0.001, 0.08);
  return norm(x, 0.85);
};`;
	const ctx = vm.createContext({ console });
	vm.runInContext(code, ctx, { filename: 'audio.js' });
	return ctx;
}

function writeWav(file, samples) {
	const data = Buffer.alloc(samples.length * 2);
	for (let i = 0; i < samples.length; i++) {
		const v = Math.max(-1, Math.min(1, samples[i]));
		data.writeInt16LE(Math.round(v * 32767), i * 2);
	}
	const h = Buffer.alloc(44);
	h.write('RIFF', 0);
	h.writeUInt32LE(36 + data.length, 4);
	h.write('WAVE', 8);
	h.write('fmt ', 12);
	h.writeUInt32LE(16, 16);
	h.writeUInt16LE(1, 20);       // PCM
	h.writeUInt16LE(1, 22);       // mono
	h.writeUInt32LE(SR, 24);
	h.writeUInt32LE(SR * 2, 28);
	h.writeUInt16LE(2, 32);
	h.writeUInt16LE(16, 34);
	h.write('data', 36);
	h.writeUInt32LE(data.length, 40);
	fs.mkdirSync(path.dirname(file), { recursive: true });
	fs.writeFileSync(file, Buffer.concat([h, data]));
}

// audio.js passBy(false): far car = low-passed pink noise + a little high band, 7 s fade in/out.
function renderCarPass(A) {
	const r = A.prng(A.hashStr('carPass'));
	const dur = 7.0;
	const x = A.arr(SR, dur);
	const pink = A.noiseLoop(SR, r, 5, 'pink');
	const s = A.arr(SR, dur);
	for (let i = 0; i < s.length; i++) s[i] = pink[i % pink.length];
	A.filt(s, SR, 'lp', 600, 0.6);
	const h = A.noise(SR, dur, r);
	A.filt(h, SR, 'bp', 2400, 0.8);
	for (let i = 0; i < x.length; i++) x[i] = s[i] + 0.1 * h[i];
	const fade = 1.2;
	for (let i = 0; i < x.length; i++) {
		const t = i / SR;
		x[i] *= Math.max(0, Math.min(1, t / fade, (dur - t) / fade));
	}
	return A.norm(x, 0.8);
}

// audio.js passBy(true): far moped = sawtooth 97 -> 84 Hz with 7 Hz wobble, low-passed at 750 Hz.
function renderMopedPass(A) {
	const dur = 7.0;
	const x = A.arr(SR, dur);
	let ph = 0;
	for (let i = 0; i < x.length; i++) {
		const t = i / SR;
		const f = 97 + (84 - 97) * (t / dur) + 2.5 * Math.sin(A.TAU * 7 * t);
		ph += f / SR;
		x[i] = 2 * (ph - Math.floor(ph + 0.5));
	}
	A.filt(x, SR, 'lp', 750, 0.9);
	const fade = 1.2;
	for (let i = 0; i < x.length; i++) {
		const t = i / SR;
		x[i] *= Math.max(0, Math.min(1, t / fade, (dur - t) / fade));
	}
	return A.norm(x, 0.8);
}

// ---------------------------------------------------------------- gameplay sounds (new content)
// Dog bark: a swept harmonic source through two formants plus a short breath-noise attack.
function renderDogBark(A, variant) {
	const dur = variant ? 0.38 : 0.32;
	const x = A.arr(SR, dur + 0.06);
	const f0 = (u, t) => (variant ? 205 - 85 * u : 240 - 100 * u) * (1 + 0.02 * Math.sin(A.TAU * 23 * t));
	const env = (u, t) => A.sm(u / 0.06) * Math.pow(1 - u, 1.25) * (0.85 + 0.15 * Math.sin(A.TAU * (variant ? 8 : 9) * t));
	const spec = (f) => Math.exp(-(((f - 760) / 270) ** 2)) + 0.7 * Math.exp(-(((f - 1450) / 500) ** 2))
		+ 0.22 * Math.exp(-(((f - 2600) / 850) ** 2)) + 0.025;
	A.addFormant(x, SR, 0, dur, f0, env, spec, 5200);
	const r = A.prng(A.hashStr('dogBark' + (variant ? 1 : 0)));
	const n = A.noise(SR, 0.14, r);
	A.filt(n, SR, 'bp', 1150, 0.75);
	for (let i = 0; i < n.length; i++) n[i] *= Math.pow(1 - i / n.length, 1.6) * Math.min(1, i / (0.004 * SR));
	A.mixIn(x, n, SR, 0.002, 0.32);
	A.fadeEdges(x, SR, 0.002, 0.04);
	return A.norm(x, 0.82);
}

// Soft rising/falling whine for being petted or greeting.
function renderDogWhine(A) {
	const dur = 0.95;
	const x = A.arr(SR, dur + 0.08);
	const f = (u, t) => 500 + 300 * A.sm(Math.min(1, u / 0.5)) - 170 * A.sm(Math.max(0, (u - 0.5) / 0.5)) + 20 * Math.sin(A.TAU * 6 * t);
	const env = (u) => A.sm(u / 0.1) * (1 - A.sm((u - 0.72) / 0.28)) * (0.75 + 0.25 * Math.sin(Math.PI * u));
	A.addSwept(x, SR, 0, dur, f, env, [1, 0.22, 0.08, 0.03]);
	A.addSwept(x, SR, 0, dur, (u, t) => f(u, t) * 2.02, (u) => env(u) * 0.08, [1, 0.15]);
	A.fadeEdges(x, SR, 0.002, 0.05);
	return A.norm(x, 0.75);
}

// Five-second sleeping loop: three slow breaths over filtered brown noise plus a low hum.
// All components complete an integer number of cycles in 5 s, so the file loops cleanly.
function renderDogSnore(A) {
	const dur = 5.0;
	const r = A.prng(A.hashStr('dogSnore'));
	const brown = A.noiseLoop(SR, r, 5, 'brown');
	const x = A.arr(SR, dur);
	for (let i = 0; i < x.length; i++) x[i] = brown[i % brown.length];
	A.filt(x, SR, 'lp', 380, 0.6);
	A.norm(x, 0.5);
	for (let i = 0; i < x.length; i++) {
		const t = i / SR;
		const b = 0.5 + 0.5 * Math.sin(A.TAU * 0.6 * t - Math.PI / 2);
		const env = 0.25 + 0.75 * Math.pow(b, 1.5);
		x[i] = x[i] * env * 0.9 + 0.03 * Math.sin(A.TAU * 55 * t) + 0.012 * Math.sin(A.TAU * 110 * t);
	}
	return x;
}

function renderEatCrunch(A) {
	const r = A.prng(A.hashStr('eatCrunch'));
	const x = A.arr(SR, 0.34);
	A.thump(x, SR, 0, 150, 78, 0.05, 0.4);
	A.burst(x, SR, r, 0.0, 0.09, 'bp', 1900, 0.8, 0.6, 0.018);
	A.burst(x, SR, r, 0.10, 0.06, 'bp', 2500, 1.0, 0.4, 0.012);
	A.burst(x, SR, r, 0.19, 0.06, 'bp', 1500, 0.9, 0.3, 0.016);
	A.fadeEdges(x, SR, 0.001, 0.03);
	return A.norm(x, 0.72);
}

function renderBallBounce(A) {
	const r = A.prng(A.hashStr('ballBounce'));
	const x = A.arr(SR, 0.5);
	A.thump(x, SR, 0, 150, 78, 0.055, 0.9);
	A.burst(x, SR, r, 0.0, 0.04, 'bp', 1300, 0.8, 0.25, 0.006);
	A.thump(x, SR, 0.16, 115, 68, 0.045, 0.4);
	A.burst(x, SR, r, 0.16, 0.035, 'bp', 1200, 0.8, 0.12, 0.006);
	A.thump(x, SR, 0.28, 95, 60, 0.035, 0.16);
	A.fadeEdges(x, SR, 0.001, 0.03);
	return A.norm(x, 0.75);
}

function renderPawStep(A) {
	const r = A.prng(A.hashStr('pawStep'));
	const x = A.arr(SR, 0.16);
	A.thump(x, SR, 0, 95, 62, 0.035, 0.55);
	const n = A.noise(SR, 0.1, r);
	A.filt(n, SR, 'lp', 520, 0.7);
	for (let i = 0; i < n.length; i++) n[i] *= Math.pow(1 - i / n.length, 1.8);
	A.mixIn(x, n, SR, 0.003, 0.22);
	A.fadeEdges(x, SR, 0.001, 0.025);
	return A.norm(x, 0.5);
}

function renderPat(A) {
	const r = A.prng(A.hashStr('pat'));
	const x = A.arr(SR, 0.26);
	for (const [t0, a] of [[0.0, 0.6], [0.10, 0.45]]) {
		const n = A.noise(SR, 0.07, r);
		A.filt(n, SR, 'bp', 1900, 0.75);
		for (let i = 0; i < n.length; i++) {
			n[i] *= Math.pow(1 - i / n.length, 1.5) * Math.min(1, i / (0.002 * SR));
		}
		A.mixIn(x, n, SR, t0, a);
		A.thump(x, SR, t0, 120, 80, 0.025, a * 0.15);
	}
	A.fadeEdges(x, SR, 0.001, 0.03);
	return A.norm(x, 0.5);
}

// Japanese sliding-door (shoji) slide: a band-limited noise swipe, plus a latch click opening or a
// wooden thud + small rattle closing. Matches home_w3.gd's 0.55 s slide.
function renderShoji(A, closing) {
	const key = closing ? 'shojiClose' : 'shojiOpen';
	const r = A.prng(A.hashStr(key));
	const dur = closing ? 0.95 : 0.8;
	const x = A.arr(SR, dur + 0.12);
	const low = A.noise(SR, dur, r);
	A.filt(low, SR, 'bp', 650, 0.8);
	const hi = A.noise(SR, dur, r);
	A.filt(hi, SR, 'bp', 2300, 0.7);
	for (let i = 0; i < x.length; i++) {
		const t = i / SR;
		const env = closing
			? A.sm(t / 0.08) * (1 - A.sm((t - (dur - 0.26)) / 0.26))
			: A.sm(t / 0.1) * (1 - A.sm((t - (dur - 0.22)) / 0.22));
		if (t < dur) x[i] = (low[i] * 0.55 + hi[i] * 0.15) * Math.max(0, env);
	}
	A.burst(x, SR, r, 0.008, 0.025, 'bp', 2500, 1.0, closing ? 0.12 : 0.22, 0.004);
	if (closing) {
		A.thump(x, SR, dur - 0.15, 120, 62, 0.065, 0.55);
		A.burst(x, SR, r, dur - 0.15, 0.04, 'lp', 1200, 0.7, 0.2, 0.008);
	} else {
		A.burst(x, SR, r, dur - 0.16, 0.025, 'bp', 1800, 0.9, 0.12, 0.004);
	}
	A.fadeEdges(x, SR, 0.002, 0.04);
	return A.norm(x, 0.75);
}

// Quiet indoor bed: filtered brown noise + 60/120 Hz hum, five seconds, seamless.
function renderRoomTone(A) {
	const dur = 5.0;
	const r = A.prng(A.hashStr('roomTone'));
	const brown = A.noiseLoop(SR, r, 5, 'brown');
	const x = A.arr(SR, dur);
	for (let i = 0; i < x.length; i++) x[i] = brown[i % brown.length];
	A.filt(x, SR, 'lp', 220, 0.6);
	A.norm(x, 0.32);
	for (let i = 0; i < x.length; i++) {
		const t = i / SR;
		const wob = 0.78 + 0.22 * Math.sin(A.TAU * 0.4 * t);
		x[i] = x[i] * wob + 0.02 * Math.sin(A.TAU * 60 * t) + 0.008 * Math.sin(A.TAU * 120 * t);
	}
	return x;
}

function renderKey(ctx, key) {
	if (key === 'trainBrakeA') return ctx.__brake(SR, 8 / 0.75, key);
	if (key === 'trainBrakeB') return ctx.__brake(SR, 8 / (2 * 11 / 36), key);
	if (key === 'carPass') return renderCarPass(ctx.__audio);
	if (key === 'mopedPass') return renderMopedPass(ctx.__audio);
	if (key === 'dogBark0') return renderDogBark(ctx.__audio, false);
	if (key === 'dogBark1') return renderDogBark(ctx.__audio, true);
	if (key === 'dogWhine') return renderDogWhine(ctx.__audio);
	if (key === 'dogSnore') return renderDogSnore(ctx.__audio);
	if (key === 'eatCrunch') return renderEatCrunch(ctx.__audio);
	if (key === 'ballBounce') return renderBallBounce(ctx.__audio);
	if (key === 'pawStep') return renderPawStep(ctx.__audio);
	if (key === 'pat') return renderPat(ctx.__audio);
	if (key === 'shojiOpen') return renderShoji(ctx.__audio, false);
	if (key === 'shojiClose') return renderShoji(ctx.__audio, true);
	if (key === 'roomTone') return renderRoomTone(ctx.__audio);
	if (SYNTH_KEYS.includes(key)) return ctx.__audio.synthKey(key, SR);
	const A = ctx.__audio;
	if (key === 'doorChime') return renderNotes(A, A.DOOR_NOTES, 2.0);
	if (key === 'announceChime') return renderNotes(A, A.CHIME_NOTES, 2.42);
	if (key === 'departMelody') return renderNotes(A, A.DEPART, 9.45);
	if (key === 'cafeMusic') return renderCafeLoop(A);
	throw new Error(`unknown audio key ${key}`);
}

// Mix note events onto a fixed-length buffer. Events are [timeSeconds, instrument, midi, velocity].
function renderNotes(A, events, seconds) {
	const out = new Float32Array(Math.round(seconds * SR));
	// The composition tables use either seconds (chimes/departure) or beats (cafe); the caller
	// normalizes cafe beats to seconds, so every time here is already in seconds.
	for (const [t, inst, midi, vel] of events) {
		const note = A.synthKey(`n:${inst}:${midi}`, SR);
		const start = Math.max(0, Math.round(t * SR));
		const n = Math.min(note.length, out.length - start);
		for (let i = 0; i < n; i++) out[start + i] += note[i] * vel;
	}
	return A.fadeEdges(A.norm(out, 0.9), SR, 0.001, 0.05);
}

// The café waltz is 16 bars (48 beats at 92 bpm). Rendering one pass plus its tail gives a
// 33.65 s file; looping that as-is would leave a ~2.3 s hole while the last note decays. Fold
// the tail back onto the start and keep exactly one pass so the Godot loop is continuous.
function renderCafeLoop(A) {
	const spb = 60 / 92;
	const loopSec = 48 * spb;
	const full = renderNotes(A, A.CAFE.map((e) => [e.b * spb, e.inst, e.midi, e.vel]), 33.65);
	const L = Math.round(loopSec * SR);
	const out = new Float32Array(L);
	for (let i = 0; i < L; i++) out[i] = full[i] + (i + L < full.length ? full[i + L] : 0);
	let peak = 0;
	for (let i = 0; i < out.length; i++) peak = Math.max(peak, Math.abs(out[i]));
	if (peak > 0.95) for (let i = 0; i < out.length; i++) out[i] *= 0.95 / peak;
	return out;
}

const ctx = loadSynth();
let keys;
if (args.only) keys = String(args.only).split(',').map((s) => s.trim()).filter(Boolean);
else if (args['all-synth']) keys = [...SYNTH_KEYS, ...MUSIC_KEYS, ...NEW_KEYS, ...GAMEPLAY_KEYS];
else keys = [...NEW_KEYS, ...GAMEPLAY_KEYS];

for (const key of keys) {
	const samples = renderKey(ctx, key);
	const file = path.join(OUT, `${key}.wav`);
	writeWav(file, samples);
	console.log(`${key.padEnd(14)} ${(samples.length / SR).toFixed(2)} s  ${file}`);
}
