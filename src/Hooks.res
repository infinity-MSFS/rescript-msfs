// Public hooks. Each one is a thin shell around the external store; the
// heavy lifting is in Store.res.
//
// REACT 19 + REACT COMPILER REQUIRED.
//
// This file relies on the React Compiler to memoize the closures created in
// render. We do NOT call useMemo / useCallback by hand. The compiler must be
// configured to run over the .res.mjs output of this library -- if it isn't,
// `useStoreValue`'s subscribe/getSnapshot closures will be fresh every render
// and useSyncExternalStore will thrash the underlying subscription. See
// README.md "Build setup" for the Babel/Vite config.
//
// Compared to the original FlyByWire hooks, the API surface is intentionally
// the same so that porting from JS/TS to ReScript is mechanical:
//
//   const [v, setV] = useSimVar("L:FOO", "bool", 100)
//   let (v, setV) = Hooks.useSimVar("L:FOO", "bool", 100)
//
// The signatures use labeled args where the original used positionals because
// ReScript handles defaults much better with labels.

// ---------- Internals ----------

let useStoreValue = (
  name: string,
  unit: string,
  varType: int,
  maxStaleness: float,
): 'a => {
  let store = Store.global
  // The React Compiler memoizes these closures across renders based on their
  // captured-variable dependencies. Without the compiler, both would be fresh
  // every render and useSyncExternalStore would resubscribe constantly --
  // catastrophic for our store's active-entries bookkeeping.
  let subscribe = (notify: unit => unit) =>
    Store.subscribe(store, name, unit, varType, maxStaleness, notify)
  let getSnapshot = () => Store.read(store, name, unit, varType)
  React.useSyncExternalStore(~subscribe, ~getSnapshot)
}

// ---------- useSimVar ----------

@doc("
Read and write a SimVar. Returns a tuple of (value, setter), like useState.

Performance notes:
- The value is shared across all callers reading the same (name, unit) pair --
  there is exactly one cache entry and one poll per (name, unit) regardless
  of how many components subscribe.
- Components only re-render when the SimVar's value actually changes. Polls
  that return the same value are no-ops.
- The smallest maxStaleness across all subscribers wins; a slow subscriber
  riding on a fast subscriber's poll is free.

  let (v1, setV1) = Hooks.useSimVar(\"L:AIRLINER_V1_SPEED\", \"Knots\", ())
  let (lights, _) = Hooks.useSimVar(\"L:A32NX_OVHD_INTLT_ANN\", \"Bool\", ~maxStaleness=500.0, ())
")
let useSimVar = (
  name: string,
  unit: string,
  ~maxStaleness: float=0.0,
  (),
): ('a, 'a => unit) => {
  let value = useStoreValue(name, unit, 0, maxStaleness)
  let setter = (v: 'a) => Store.write(Store.global, name, unit, v)
  (value, setter)
}

@doc("
Setter variant accepting a function `(oldValue) => newValue`, like useState's
functional updater. Reads the current value at call time and writes the
result. Use only when you actually need read-modify-write -- the regular
setter is one less indirection.
")
let useSimVarUpdate = (
  name: string,
  unit: string,
  ~maxStaleness: float=0.0,
  (),
): ('a, ('a => 'a) => unit) => {
  let value = useStoreValue(name, unit, 0, maxStaleness)
  let setter = (updater: 'a => 'a) => {
    let cur = Store.read(Store.global, name, unit, 0)
    Store.write(Store.global, name, unit, updater(cur))
  }
  (value, setter)
}

// ---------- useGlobalVar ----------

@doc("
Read a GlobalVar. Read-only -- returns just the value.

  let zuluTime = Hooks.useGlobalVar(\"ZULU TIME\", \"seconds\", ~maxStaleness=100.0, ())
")
let useGlobalVar = (
  name: string,
  unit: string,
  ~maxStaleness: float=0.0,
  (),
): 'a =>
  useStoreValue(name, unit, 1, maxStaleness)

// ---------- useGameVar ----------

@doc("
Read a GameVar. Read-only -- returns just the value.

  let camPos = Hooks.useGameVar(\"CAMERA POS IN PLANE\", \"xyz\", ~maxStaleness=200.0, ())
")
let useGameVar = (
  name: string,
  unit: string,
  ~maxStaleness: float=0.0,
  (),
): 'a =>
  useStoreValue(name, unit, 2, maxStaleness)

// ---------- useInteractionSimVar ----------

@doc("
SimVar variant optimized for the case where an H-event fires on every change.
Polling can be much slower (default 500 ms) because the H-event drives an
immediate, forced re-read.

  let (toggle, setToggle) = Hooks.useInteractionSimVar(
    \"L:RMP_LEFT_TOGGLE\",
    \"bool\",
    [\"H:RMP_LEFT_TOGGLE\"],
    (),
  )
")
let useInteractionSimVar = (
  name: string,
  unit: string,
  events: array<string>,
  ~maxStaleness: float=500.0,
  (),
): ('a, 'a => unit) => {
  let value = useStoreValue(name, unit, 0, maxStaleness)

  // Subscribe to the H-events. On any of them, force-refresh from sim. The
  // H-event itself carries no useful payload here -- the SimVar is the
  // source of truth -- so we use a unit handler.
  React.useEffect3(() => {
    let handler = () => {
      let _: 'a = Store.forceRefresh(Store.global, name, unit, 0)
    }
    let len = Array.length(events)
    for i in 0 to len - 1 {
      InteractionEvent.add(events->Array.getUnsafe(i), handler)
    }
    Some(() => {
      for i in 0 to len - 1 {
        InteractionEvent.remove(events->Array.getUnsafe(i), handler)
      }
    })
  }, (name, unit, events))

  let setter = (v: 'a) => Store.write(Store.global, name, unit, v)
  (value, setter)
}

// ---------- useSplitSimVar ----------

@doc("
Read from one SimVar and write through another. Common pattern for K-events.

  let (freq, setFreq) = Hooks.useSplitSimVar(
    \"COM STANDBY FREQUENCY:2\", \"Hz\",
    \"K:COM_2_RADIO_SET_HZ\", (),
  )
")
let useSplitSimVar = (
  readName: string,
  readUnit: string,
  writeName: string,
  ~writeUnit: option<string>=?,
  ~maxStaleness: float=0.0,
  (),
): ('a, 'a => unit) => {
  let value = useStoreValue(readName, readUnit, 0, maxStaleness)
  let unitForWrite = switch writeUnit {
  | Some(u) => u
  | None => readUnit
  }
  let setter = (v: 'a) =>
    Store.write(Store.global, readName, unitForWrite, ~proxy=writeName, v)
  (value, setter)
}

// ---------- Lower-level: just the value, just the setter ----------

let useSimVarValue = (
  name: string,
  unit: string,
  ~maxStaleness: float=0.0,
  (),
): 'a =>
  useStoreValue(name, unit, 0, maxStaleness)

let useSimVarSetter = (
  name: string,
  unit: string,
  ~proxy: option<string>=?,
  (),
): ('a => unit) => {
  // Setter is a fresh closure per render without the compiler. With the
  // compiler, it's memoized on (name, unit, proxy). Either way it's safe --
  // unstable setters cost at most one extra render in consumer components,
  // unlike unstable subscribe callbacks which would thrash the store.
  (v: 'a) => Store.write(Store.global, name, unit, ~proxy?, v)
}
