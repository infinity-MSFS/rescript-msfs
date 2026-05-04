// External SimVar store. This is the perf-critical core.
//
// Design goals (vs. the original FlyByWire useSimVar implementation):
//
//   1. NO per-frame React re-renders of an entire provider tree. The original
//      called `setCache` every frame inside the update event, which forced
//      every consumer of the context to re-render. We use the
//      useSyncExternalStore pattern instead: the store mutates an internal
//      Dict and only notifies subscribers whose value actually changed.
//
//   2. Per-key subscriber arrays. Each (name, unit, varType) tuple has its
//      own array of subscribers. When a poll updates value X, only X's
//      subscribers get notified.
//
//   3. Change detection. SimVars often return the same value frame after
//      frame; we only fire subscribers when the value actually changed.
//
//   4. Min-staleness tracking via incremental update. The smallest staleness
//      ever requested for a key wins.
//
//   5. Single global mutable Dict -- no immutable spreads, no
//      Object.entries allocations on the hot path.
//
//   6. Lazy first read. A var is fetched the first time someone reads it,
//      then polled thereafter. No "register and wait one frame" stall.

// ---------- Types ----------
//
// We use a record with mutable fields and an existentially-typed `value`
// field. SimVar values can be number/bool/string/object and we don't want
// to box them inside a variant on the hot path. The hooks recover the right
// type via `Obj.magic` -- they know what they read.
//
// To express "any value" in the type system, we declare an abstract type
// `anyValue` here. At runtime it's literally whatever the JS engine returns;
// the type is just a no-op label. We only ever read/write through Obj.magic.

type anyValue

type entry = {
  mutable value: anyValue,
  mutable lastUpdatedAgo: float,
  mutable threshold: float,
  mutable subscribers: array<unit => unit>,
  mutable listenerStaleness: array<float>,
  mutable hasValue: bool,
  name: string,
  unit: string,
  varType: int,
}

type t = {
  entries: dict<entry>,
  // Active = entries with at least one subscriber. Walked every frame.
  mutable active: array<entry>,
}

// ---------- Construction ----------

let make = (): t => {
  entries: Dict.make(),
  active: [],
}

let global: t = make()

// ---------- Key helpers ----------

@inline
let buildKey = (name: string, unit: string, varType: int): string =>
  switch varType {
  | 1 => "g\x00" ++ name ++ "\x00" ++ unit
  | 2 => "G\x00" ++ name ++ "\x00" ++ unit
  | _ => "s\x00" ++ name ++ "\x00" ++ unit
  }

// ---------- Internal helpers ----------

let recomputeThreshold = (entry: entry): unit => {
  let arr = entry.listenerStaleness
  let len = Array.length(arr)
  if len === 0 {
    entry.threshold = 0.0
  } else {
    let m = ref(arr->Array.getUnsafe(0))
    for i in 1 to len - 1 {
      let v = arr->Array.getUnsafe(i)
      if v < m.contents {
        m := v
      }
    }
    entry.threshold = m.contents
  }
}

let getOrCreate = (store: t, name: string, unit: string, varType: int): entry => {
  let key = buildKey(name, unit, varType)
  switch Dict.get(store.entries, key) {
  | Some(e) => e
  | None =>
    let e: entry = {
      value: %raw(`undefined`),
      lastUpdatedAgo: 0.0,
      threshold: 0.0,
      subscribers: [],
      listenerStaleness: [],
      hasValue: false,
      name,
      unit,
      varType,
    }
    Dict.set(store.entries, key, e)
    e
  }
}

@inline
let isActive = (e: entry): bool => Array.length(e.subscribers) > 0

let addToActive = (store: t, e: entry): unit => Array.push(store.active, e)

let removeFromActive = (store: t, e: entry): unit => {
  let arr = store.active
  let len = Array.length(arr)
  let out = []
  for i in 0 to len - 1 {
    let cur = arr->Array.getUnsafe(i)
    if cur !== e {
      Array.push(out, cur)
    }
  }
  store.active = out
}

// ---------- Public API ----------

@doc("
Read the current cached value, fetching from the sim on first access.
Used by useSyncExternalStore's getSnapshot.
")
let read = (store: t, name: string, unit: string, varType: int): 'a => {
  let e = getOrCreate(store, name, unit, varType)
  if e.hasValue {
    Obj.magic(e.value)
  } else {
    let v: 'a = SimBridge.readByType(varType, name, unit)
    e.value = Obj.magic(v)
    e.hasValue = true
    e.lastUpdatedAgo = 0.0
    v
  }
}

@doc("
Force a refresh from the sim, bypassing the cache. Notifies subscribers if
the value changed. Used by useInteractionSimVar on H-event.
")
let forceRefresh = (store: t, name: string, unit: string, varType: int): 'a => {
  let e = getOrCreate(store, name, unit, varType)
  let v: 'a = SimBridge.readByType(varType, name, unit)
  let changed = !e.hasValue || SimBridge.valueChanged(e.value, Obj.magic(v))
  e.value = Obj.magic(v)
  e.hasValue = true
  e.lastUpdatedAgo = 0.0
  if changed {
    let subs = e.subscribers
    for i in 0 to Array.length(subs) - 1 {
      (subs->Array.getUnsafe(i))()
    }
  }
  v
}

@doc("
Write a value back to the sim. Optionally writes through a 'proxy' SimVar
(used for K-events). Notifies subscribers immediately.
")
let write = (
  store: t,
  name: string,
  unit: string,
  ~proxy: option<string>=?,
  value: 'a,
): unit => {
  let e = getOrCreate(store, name, unit, 0)
  let writeName = switch proxy {
  | Some(p) => p
  | None => name
  }
  SimBridge.setSimVarValue(writeName, unit, value)
  let changed = !e.hasValue || SimBridge.valueChanged(e.value, Obj.magic(value))
  e.value = Obj.magic(value)
  e.hasValue = true
  e.lastUpdatedAgo = 0.0
  if changed {
    let subs = e.subscribers
    for i in 0 to Array.length(subs) - 1 {
      (subs->Array.getUnsafe(i))()
    }
  }
}

@doc("
Subscribe to a key. Returns an unsubscribe function. Registers a staleness
requirement so the poll loop knows how often to refresh.
")
let subscribe = (
  store: t,
  name: string,
  unit: string,
  varType: int,
  maxStaleness: float,
  notify: unit => unit,
): (unit => unit) => {
  let e = getOrCreate(store, name, unit, varType)
  let wasInactive = !isActive(e)
  Array.push(e.subscribers, notify)
  Array.push(e.listenerStaleness, maxStaleness)
  recomputeThreshold(e)
  if wasInactive {
    addToActive(store, e)
  }
  () => {
    // Remove the notify callback (first occurrence; identity match).
    let subs = e.subscribers
    let len = Array.length(subs)
    let outSubs = []
    let removed = ref(false)
    for i in 0 to len - 1 {
      let cur = subs->Array.getUnsafe(i)
      if !removed.contents && cur === notify {
        removed := true
      } else {
        Array.push(outSubs, cur)
      }
    }
    e.subscribers = outSubs

    // Remove the matching staleness entry (first match).
    let stales = e.listenerStaleness
    let slen = Array.length(stales)
    let outStales = []
    let removedStale = ref(false)
    for i in 0 to slen - 1 {
      let cur = stales->Array.getUnsafe(i)
      if !removedStale.contents && cur === maxStaleness {
        removedStale := true
      } else {
        Array.push(outStales, cur)
      }
    }
    e.listenerStaleness = outStales

    recomputeThreshold(e)
    if !isActive(e) {
      removeFromActive(store, e)
    }
  }
}

@doc("
Per-frame poll. Called by the Provider on every 'update' event with the
frame's deltaTime in ms. Hot path -- count every cycle.
")
let tick = (store: t, deltaTime: float): unit => {
  let active = store.active
  let len = Array.length(active)
  for i in 0 to len - 1 {
    let e = active->Array.getUnsafe(i)
    let nextElapsed = e.lastUpdatedAgo +. deltaTime
    if nextElapsed >= e.threshold {
      let v = SimBridge.readByType(e.varType, e.name, e.unit)
      let changed = !e.hasValue || SimBridge.valueChanged(e.value, Obj.magic(v))
      e.value = Obj.magic(v)
      e.hasValue = true
      // Carry leftover time so cadence doesn't drift.
      e.lastUpdatedAgo = if e.threshold > 0.0 {
        mod_float(nextElapsed, e.threshold)
      } else {
        0.0
      }
      if changed {
        let subs = e.subscribers
        let slen = Array.length(subs)
        for j in 0 to slen - 1 {
          (subs->Array.getUnsafe(j))()
        }
      }
    } else {
      e.lastUpdatedAgo = nextElapsed
    }
  }
}
