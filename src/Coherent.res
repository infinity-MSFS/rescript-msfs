// Typed wrapper around the Coherent JS<->C++ bridge.
//
// Three primitives:
//
//   - `trigger(name, args)`  -- one-way notification to native
//   - `on(name, fn)`         -- subscribe to a native event; returns a handle
//                               with `.clear()` to unsubscribe
//   - `call(name, args)`     -- request/response; returns a promise
//
// We provide the same dedup-and-fanout pattern as CommBus so multiple
// components subscribing to the same Coherent event share one underlying
// listener.
//
// Hooks:
//
//   - `useCoherentEvent` -- subscribe for the component's lifetime
//   - `useCoherentEventValue` -- subscribe and store latest value as state
//   - `useCoherentTrigger` -- stable callback that fires Coherent.trigger
//   - `useCoherentCall` -- request/response

// ---------- One-way trigger ----------

@inline
let trigger0 = (name: string): unit => SimBridge.coherentTrigger0(name)

@inline
let trigger = (name: string, arg: 'a): unit => SimBridge.coherentTrigger(name, arg)

@inline
let trigger2 = (name: string, a: 'a, b: 'b): unit => SimBridge.coherentTrigger2(name, a, b)

@inline
let trigger3 = (name: string, a: 'a, b: 'b, c: 'c): unit =>
  SimBridge.coherentTrigger3(name, a, b, c)

// ---------- Request/response ----------

@inline
let call0 = (name: string): promise<'a> => SimBridge.coherentCall0(name)

@inline
let call = (name: string, arg: 'a): promise<'b> => SimBridge.coherentCall(name, arg)

@inline
let call2 = (name: string, a: 'a, b: 'b): promise<'c> => SimBridge.coherentCall2(name, a, b)

// ---------- Subscriptions with dedup ----------

// Callbacks are stored type-erased. We store them as `unit => unit` because
// that's a universally-valid function shape in JS terms; before calling we
// `Obj.magic` back to the actual `'a => unit` shape. Identity matches still
// work because `===` ignores the type-level fiction.
type evtBucket = {
  mutable callbacks: array<unit => unit>,
  mutable handle: option<SimBridge.coherentHandle>,
}

let evtBuckets: dict<evtBucket> = Dict.make()

let evtBucketFor = (name: string): evtBucket =>
  switch Dict.get(evtBuckets, name) {
  | Some(b) => b
  | None =>
    let b: evtBucket = {callbacks: [], handle: None}
    Dict.set(evtBuckets, name, b)
    b
  }

let attachEvtIfNeeded = (name: string, b: evtBucket): unit =>
  switch b.handle {
  | Some(_) => ()
  | None =>
    let dispatcher = (payload: 'a) => {
      let cbs = b.callbacks
      let len = Array.length(cbs)
      for i in 0 to len - 1 {
        let cb: 'a => unit = Obj.magic(cbs->Array.getUnsafe(i))
        cb(payload)
      }
    }
    let h = SimBridge.coherentOn(name, dispatcher)
    b.handle = Some(h)
  }

let detachEvtIfEmpty = (name: string, b: evtBucket): unit =>
  if Array.length(b.callbacks) === 0 {
    switch b.handle {
    | Some(h) =>
      SimBridge.coherentClear(h)
      b.handle = None
    | None => ()
    }
    Dict.delete(evtBuckets, name)
  }

@doc("
Subscribe to a Coherent event. Returns an unsubscribe function.
Multiple subscribers to the same event share one underlying Coherent.on slot.
")
let on = (name: string, fn: 'a => unit): (unit => unit) => {
  let b = evtBucketFor(name)
  let erased: unit => unit = Obj.magic(fn)
  Array.push(b.callbacks, erased)
  attachEvtIfNeeded(name, b)
  () => {
    let cbs = b.callbacks
    let len = Array.length(cbs)
    let out = []
    let removed = ref(false)
    for i in 0 to len - 1 {
      let cur = cbs->Array.getUnsafe(i)
      if !removed.contents && cur === erased {
        removed := true
      } else {
        Array.push(out, cur)
      }
    }
    b.callbacks = out
    detachEvtIfEmpty(name, b)
  }
}

// ---------- React hooks ----------

@doc("
Subscribe to a Coherent event for the lifetime of the component. The handler
is called with each event payload. Handler identity is captured in a ref so
re-renders don't force a re-subscription.
")
let useCoherentEvent = (name: string, handler: 'a => unit): unit => {
  let handlerRef = React.useRef(handler)
  React.useEffect1(() => {
    handlerRef.current = handler
    None
  }, [handler])
  React.useEffect1(() => {
    let off = on(name, v => handlerRef.current(v))
    Some(off)
  }, [name])
}

@doc("
Subscribe to a Coherent event and keep the latest payload in React state.
")
let useCoherentEventValue = (name: string, ~initial: 'a): 'a => {
  let (state, setState) = React.useState(() => initial)
  useCoherentEvent(name, v => setState(_ => v))
  state
}

@doc("
Stable callback that fires `Coherent.trigger(name, arg)`. With the React
Compiler enabled, this closure is memoized on `name`. Useful when passing as
an event handler to memoized children.
")
let useCoherentTrigger = (name: string): ('a => unit) =>
  arg => trigger(name, arg)

@doc("
Stable callback for `Coherent.call(name, arg)` returning a promise. Memoized
on `name` by the React Compiler.
")
let useCoherentCall = (name: string): ('a => promise<'b>) =>
  arg => call(name, arg)
