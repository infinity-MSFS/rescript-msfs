// H-event (interaction event) subscription manager.
//
// In MSFS gauges, H-events arrive as DOM events on `window` named with the
// "H:" prefix stripped. The original FlyByWire base hook used a custom
// `interactionEvent` document event with the H-event name in `event.detail`.
// Both patterns exist in the wild. We support a pluggable dispatcher so
// gauges that use either convention can wire it up via the Provider.
//
// We deduplicate listeners: many components may subscribe to the same H-event
// and we only want one underlying DOM listener per event name. This avoids
// quadratic listener counts on busy panels.
//
// Handlers are stored as `unit => unit`. Callers who care about the event
// payload can capture it from a closure -- but in practice H-events in MSFS
// are signal-only (the SimVar carries the actual value), so the unit
// signature is correct and saves us from universal-quantifier gymnastics.

type erasedHandler = unit => unit

type bucket = {
  mutable handlers: array<erasedHandler>,
  mutable detach: option<unit => unit>,
}

let buckets: dict<bucket> = Dict.make()

// Pluggable attach. The default attaches a `window` event listener for the
// bare event name -- matches the modern MSFS coherent-gauge convention.
type attachFn = (string, unit => unit) => (unit => unit)

// The raw JS factory: takes (eventName, fn) and returns a detach function.
// Defining it this way (rather than inlining inside `defaultAttach`) means
// the args appear used to the ReScript compiler.
let _attachWindowEvent: (string, unit => unit) => (unit => unit) = %raw(`
  function(eventName, fn) {
    var target = (typeof window !== 'undefined') ? window : globalThis;
    target.addEventListener(eventName, fn);
    return function() { target.removeEventListener(eventName, fn); };
  }
`)

let defaultAttach: attachFn = (eventName, fn) => _attachWindowEvent(eventName, fn)

let attachImpl: ref<attachFn> = ref(defaultAttach)

@doc("
Override the default attach function. Useful if your gauge dispatches H-events
through a custom mechanism (e.g. a single document-level 'interactionEvent'
fan-out instead of one DOM listener per event name).
")
let setAttach = (fn: attachFn): unit => {
  attachImpl := fn
}

let dispatch = (eventName: string): unit =>
  switch Dict.get(buckets, eventName) {
  | None => ()
  | Some(b) =>
    let hs = b.handlers
    let len = Array.length(hs)
    for i in 0 to len - 1 {
      (hs->Array.getUnsafe(i))()
    }
  }

let add = (eventName: string, fn: unit => unit): unit => {
  let b = switch Dict.get(buckets, eventName) {
  | Some(b) => b
  | None =>
    let nb: bucket = {handlers: [], detach: None}
    Dict.set(buckets, eventName, nb)
    nb
  }
  Array.push(b.handlers, fn)
  // Lazily attach the underlying listener on first handler.
  if Array.length(b.handlers) === 1 {
    let detach = (attachImpl.contents)(eventName, () => dispatch(eventName))
    b.detach = Some(detach)
  }
}

let remove = (eventName: string, fn: unit => unit): unit =>
  switch Dict.get(buckets, eventName) {
  | None => ()
  | Some(b) =>
    let hs = b.handlers
    let len = Array.length(hs)
    let out = []
    let removed = ref(false)
    for i in 0 to len - 1 {
      let cur = hs->Array.getUnsafe(i)
      if !removed.contents && cur === fn {
        removed := true
      } else {
        Array.push(out, cur)
      }
    }
    b.handlers = out
    if Array.length(out) === 0 {
      switch b.detach {
      | Some(d) => d()
      | None => ()
      }
      b.detach = None
      Dict.delete(buckets, eventName)
    }
  }
