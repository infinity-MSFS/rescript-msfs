import { performance } from "node:perf_hooks";

let frameCounter = 0;
let changeStride = 0;

globalThis.SimVar = {
  GetSimVarValue(name, _unit) {
    const i = parseInt(name.split(":")[1], 10);
    if (changeStride === 0) return i;
    return Math.floor(frameCounter / changeStride) + i * 1000;
  },
  GetGlobalVarValue(name, unit) {
    return this.GetSimVarValue(name, unit);
  },
  GetGameVarValue(name, unit) {
    return this.GetSimVarValue(name, unit);
  },
  SetSimVarValue() {},
};

const { make, subscribe, read, tick } =
  await import("../lib/es6/src/Store.res.mjs");

function makeLegacyLikeProvider() {
  const listeners = {};
  let cache = {};
  const consumers = [];

  return {
    register(name, unit, maxStaleness, varType) {
      const key = `${varType}/${name}/${unit}`;
      if (!listeners[key]) listeners[key] = [];
      listeners[key].push(maxStaleness);
    },
    subscribe(name, unit, varType, fn) {
      // legacy does have per-key subscribers thus every consumer sees every context update
      consumers.push(fn);
    },
    tick(deltaTime) {
      const stateUpdates = {};
      for (const key in listeners) {
        const intervals = listeners[key];
        if (!intervals.length) continue;
        const threshold = Math.min(...intervals);
        const lastUpdatedAgo =
          (cache[key] ? cache[key].lastUpdatedAgo || 0 : 0) + deltaTime;
        if (lastUpdatedAgo >= threshold) {
          const [varType, name, unit] = key.split("/");
          let value;
          switch (varType) {
            case "1":
              value = SimVar.GetGlobalVarValue(name, unit);
              break;
            case "2":
              value = SimVar.GetGameVarValue(name, unit);
              break;
            default:
              value = SimVar.GetSimVarValue(name, unit);
          }
          stateUpdates[key] = {
            value,
            lastUpdatedAgo: lastUpdatedAgo % threshold,
          };
        } else {
          stateUpdates[key] = { lastUpdatedAgo };
        }
      }
      // Spread the entire cache (like react setState)
      const newCache = {};
      for (const k in stateUpdates)
        newCache[k] = { ...cache[k], ...stateUpdates[k] };
      cache = { ...cache, ...newCache };
      for (let i = 0; i < consumers.length; i++) consumers[i]();
    },
  };
}

const N_VARS = 50;
const SUBS_PER_VAR = 4;
const FRAMES = 10000;
const WARMUP = 200;

function runNew(label, stride) {
  changeStride = stride;
  frameCounter = 0;
  const store = make();
  let notifyCount = 0;
  for (let v = 0; v < N_VARS; v++) {
    const name = `VAR:${v}`;
    for (let s = 0; s < SUBS_PER_VAR; s++) {
      subscribe(store, name, "number", 0, 0, () => {
        notifyCount++;
      });
    }
    read(store, name, "number", 0);
  }
  for (let f = 0; f < WARMUP; f++) {
    frameCounter++;
    tick(store, 16.6);
  }
  notifyCount = 0;
  const t0 = performance.now();
  for (let f = 0; f < FRAMES; f++) {
    frameCounter++;
    tick(store, 16.6);
  }
  const t1 = performance.now();
  return { label, ms: t1 - t0, notifyCount };
}

function runLegacy(label, stride) {
  changeStride = stride;
  frameCounter = 0;
  const p = makeLegacyLikeProvider();
  let notifyCount = 0;
  for (let v = 0; v < N_VARS; v++) {
    const name = `VAR:${v}`;
    for (let s = 0; s < SUBS_PER_VAR; s++) {
      p.register(name, "number", 0, 0);
      p.subscribe(name, "number", 0, () => {
        notifyCount++;
      });
    }
  }
  for (let f = 0; f < WARMUP; f++) {
    frameCounter++;
    p.tick(16.6);
  }
  notifyCount = 0;
  const t0 = performance.now();
  for (let f = 0; f < FRAMES; f++) {
    frameCounter++;
    p.tick(16.6);
  }
  const t1 = performance.now();
  return { label, ms: t1 - t0, notifyCount };
}

function fmt(r) {
  const usPerFrame = (r.ms * 1000) / FRAMES;
  return `${r.label.padEnd(38)}  ${r.ms.toFixed(1).padStart(7)} ms total  ${usPerFrame.toFixed(2).padStart(6)} us/frame  ${String(r.notifyCount).padStart(8)} notifies`;
}

console.log(
  `\nScenario: ${N_VARS} vars, ${SUBS_PER_VAR} subscribers each (${N_VARS * SUBS_PER_VAR} total), ${FRAMES} frames\n`,
);

const scenarios = [
  ["A. Steady state (no values change)", 0],
  ["B. 1 var changes per frame", N_VARS],
  ["C. All vars change every frame", 1],
];

for (const [label, stride] of scenarios) {
  console.log(`-- ${label} --`);
  const newRuns = [
    runNew("infinity (this lib)", stride),
    runNew("infinity (this lib)", stride),
  ];
  const legacyRuns = [
    runLegacy("Legacy model", stride),
    runLegacy("Legacy model", stride),
  ];
  const best = (arr) => arr.reduce((a, b) => (a.ms < b.ms ? a : b));
  const n = best(newRuns),
    f = best(legacyRuns);
  console.log("  " + fmt(n));
  console.log("  " + fmt(f));
  const speedup = f.ms / n.ms;
  console.log(`  -> ${speedup.toFixed(1)}x faster\n`);
}
