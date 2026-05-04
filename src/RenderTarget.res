// Helpers for locating the gauge's React mount point and its update-event
// root in the DOM. Direct port of the FlyByWire react-msfs equivalents:
//
//   getRenderTarget()  -- the element React renders into (#MSFS_REACT_MOUNT)
//   getRootElement()   -- its parent, which receives 'update' events from
//                         BaseInstrument
//
// Differences from the JS original:
//
//   - Lookups are lazy and cached, not eager at module load. The JS version
//     grabs `document.getElementById(...)` at module evaluation time, which
//     fails if the module is imported before the DOM is ready (returns null
//     forever). Lazy resolution avoids that whole class of bug.
//
//   - Two flavors per lookup: a throwing one for the common case where you
//     know the element exists, and an option-returning one for code that
//     wants to handle absence gracefully.
//
//   - The default mount ID is `MSFS_REACT_MOUNT` to match the FBW
//     convention. Override with `setMountId` if your gauge uses a different
//     name.

// ---------- DOM bindings ----------

@val @scope("document")
external getElementById: string => Js.Nullable.t<Dom.element> = "getElementById"

@get external parentElement: Dom.element => Js.Nullable.t<Dom.element> = "parentElement"

// ---------- Configuration & cache ----------

let mountId: ref<string> = ref("MSFS_REACT_MOUNT")
let cachedTarget: ref<option<Dom.element>> = ref(None)

@doc("
Override the element ID used to find the React mount. Call this once before
your first `getRenderTarget` call if your gauge uses something other than
the default `MSFS_REACT_MOUNT`.
")
let setMountId = (id: string): unit => {
  mountId := id
  // Invalidate the cache -- the next lookup will re-query the DOM.
  cachedTarget := None
}

// ---------- Render target (the mount element) ----------

@doc("
Find the React mount element. Returns `None` if the DOM hasn't been parsed
yet or if the element isn't in the document. The result is cached on first
successful lookup; subsequent calls are a single ref read.
")
let findRenderTarget = (): option<Dom.element> =>
  switch cachedTarget.contents {
  | Some(_) as cached => cached
  | None =>
    switch getElementById(mountId.contents)->Js.Nullable.toOption {
    | Some(_) as found =>
      cachedTarget := found
      found
    | None => None
    }
  }

@doc("
Find the React mount element. Throws if it can't be found. Use this when
you're confident the gauge HTML is loaded -- typically inside a top-level
script that runs after the DOM is ready.
")
let getRenderTarget = (): Dom.element =>
  switch findRenderTarget() {
  | Some(el) => el
  | None =>
    raise(
      Failure(
        "RenderTarget.getRenderTarget: no element with id '" ++
        mountId.contents ++
        "' found in document",
      ),
    )
  }

// ---------- Root element (parent of the mount, receives 'update' events) ----------

@doc("
Find the parent of the React mount -- this is the element BaseInstrument
fires `update` events on. Returns `None` if either the mount or its parent
isn't reachable.
")
let findRootElement = (): option<Dom.element> =>
  switch findRenderTarget() {
  | None => None
  | Some(target) => target->parentElement->Js.Nullable.toOption
  }

@doc("
Find the root element. Throws if either the mount or its parent is missing.
")
let getRootElement = (): Dom.element =>
  switch findRootElement() {
  | Some(el) => el
  | None =>
    raise(
      Failure(
        "RenderTarget.getRootElement: render target '" ++
        mountId.contents ++
        "' has no parent (or wasn't found)",
      ),
    )
  }
