// SimVarProvider component. Wires up the per-frame poll that drives the
// store's `tick`. Drop one of these at the root of your gauge.
//
// Frame source modes:
//
//   - `BaseInstrument`: listens for 'update' events on the gauge instrument
//     (the standard MSFS coherent-gauge pattern -- BaseInstrument dispatches
//     it via `Update()` from the C++ side).
//
//   - `Document`: listens for the FBW-style custom 'update' event on
//     `document` -- compatible with the original react-msfs setup.
//
//   - `RAF`: requestAnimationFrame loop, useful for dev/preview outside MSFS.
//
//   - `Manual`: no auto-driver. You call `Provider.tick(deltaTime)` yourself.
//     Useful if you already have a sim loop you'd rather drive from.
//
// The Provider does NOT use React Context for the store -- the store is
// global. It DOES mount the frame source and the H-event bridge. So you
// only need one provider per gauge.

type frameSource =
  | BaseInstrument
  | Document
  | RAF
  | Manual

// Manual tick. Call this from your own loop if mode = Manual.
let tick = (deltaTime: float): unit => Store.tick(Store.global, deltaTime)

// ---------- Frame source attachers ----------
//
// Each returns a teardown function the React effect uses on unmount. We
// implement each as a self-contained %raw block that closes over the store
// tick callback we pass in, so there are no "unused binding" warnings from
// names that are only referenced inside the raw JS string.

let tickStore = (deltaTime: float): unit => Store.tick(Store.global, deltaTime)

// Generic event-listener attach. Takes an element and returns a detach fn.
// Defining this as a top-level external (rather than inlining into each
// attacher) lets us pass the resolved Dom.element through cleanly without
// %raw blocks that capture local bindings the compiler can't see.
let _addUpdateListener: (Dom.element, float => unit) => (unit => unit) = %raw(`
  function(target, tick) {
    var handler = function(e) {
      var dt =
        (typeof e.detail === 'number')
          ? e.detail
          : (e.detail && typeof e.detail.deltaTime === 'number')
            ? e.detail.deltaTime
            : 16.6;
      tick(dt);
    };
    target.addEventListener('update', handler);
    return function() { target.removeEventListener('update', handler); };
  }
`)

let attachBaseInstrument = (): (unit => unit) => {
  // Prefer the canonical FBW mount (parent of #MSFS_REACT_MOUNT). Fall back
  // to a panel-element query for gauges that don't follow the convention,
  // and finally to document so we never crash the gauge on a misconfigured
  // mount.
  let target = switch RenderTarget.findRootElement() {
  | Some(el) => el
  | None => %raw(`
      document.querySelector('vcockpit-panel') ||
      document.getElementsByTagName('vcockpit')[0] ||
      document
    `)
  }
  _addUpdateListener(target, tickStore)
}

let attachDocument = (): (unit => unit) => {
  let doc: Dom.element = %raw(`document`)
  _addUpdateListener(doc, tickStore)
}

let attachRAF = (): (unit => unit) =>
  %raw(`(function() {
    var cancelled = false;
    var last = 0;
    var loop = function(t) {
      if (cancelled) return;
      var dt = (last === 0) ? 16.6 : (t - last);
      last = t;
      tickStore(dt);
      requestAnimationFrame(loop);
    };
    requestAnimationFrame(loop);
    return function() { cancelled = true; };
  })()`)

@doc("
The SimVarProvider component. Drop this at the root of your gauge tree to
start the per-frame poll loop. Example:

  <SimVarProvider source=BaseInstrument>
    <YourPanel />
  </SimVarProvider>

Most MSFS gauges should use `BaseInstrument` (the default).
")
@react.component
let make = (
  ~source: frameSource=BaseInstrument,
  ~children: React.element,
) => {
  React.useEffect1(() => {
    let detach = switch source {
    | BaseInstrument => attachBaseInstrument()
    | Document => attachDocument()
    | RAF => attachRAF()
    | Manual => () => ()
    }
    Some(detach)
  }, [source])

  children
}
