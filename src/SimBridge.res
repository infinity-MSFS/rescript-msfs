// Raw bindings to the MSFS JS environment. These are the lowest level we go --
// no wrapping, no allocations, just direct calls to globals. Everything in
// this module is `external` and compiles to a direct property access in the
// emitted JS, exactly as if you'd written it by hand.
//
// All functions here are "unsafe" in the sense that they trust the caller to
// pass valid SimVar names / units. Higher layers (Store, Hooks) sit on top of
// this and provide the safety net.

// ---------- SimVar object ----------
// In the MSFS WASM/coherent JS environment, `SimVar` is a global with these
// methods. We declare it as a recursive module so we can use `SimVar` as
// both the binding and the namespace.

@val external getSimVarValue: (string, string) => 'a = "SimVar.GetSimVarValue"
@val external setSimVarValue: (string, string, 'a) => unit = "SimVar.SetSimVarValue"
@val external getGlobalVarValue: (string, string) => 'a = "SimVar.GetGlobalVarValue"
@val external getGameVarValue: (string, string) => 'a = "SimVar.GetGameVarValue"

// SetSimVarValue with explicit return for chained promises (some K events
// return a promise in newer SDK versions; we ignore it but type it).
@val external setSimVarValueP: (string, string, 'a) => promise<unit> = "SimVar.SetSimVarValue"

// ---------- Update event registration ----------
// Gauges receive a per-frame update event. In coherent gauges, `Update` is
// dispatched on the gauge element. In standalone instruments, the FBW base
// hook uses a custom 'update' event on the document. We support both via a
// pluggable registrar configured by the Provider.
//
// We deliberately do NOT bind to a specific event source here -- that's the
// Provider's job. Here we just define the type.

type updateCallback = float => unit // deltaTime in ms

// ---------- Coherent ----------
// Coherent is the JS<->C++ bridge in MSFS. We expose the three core methods.

@val external coherentTrigger: (string, 'a) => unit = "Coherent.trigger"
@val external coherentTrigger0: string => unit = "Coherent.trigger"
@val external coherentTrigger2: (string, 'a, 'b) => unit = "Coherent.trigger"
@val external coherentTrigger3: (string, 'a, 'b, 'c) => unit = "Coherent.trigger"

// Coherent.on returns a handle that has .clear() to remove the listener.
type coherentHandle
@send external coherentClear: coherentHandle => unit = "clear"
@val external coherentOn: (string, 'a => unit) => coherentHandle = "Coherent.on"
@val external coherentOn2: (string, ('a, 'b) => unit) => coherentHandle = "Coherent.on"

// Coherent.call returns a thenable. We type it as a promise.
@val external coherentCall: (string, 'a) => promise<'b> = "Coherent.call"
@val external coherentCall0: string => promise<'b> = "Coherent.call"
@val external coherentCall2: (string, 'a, 'b) => promise<'c> = "Coherent.call"

// ---------- ViewListener / CommBus ----------
// The CommBus is exposed via RegisterViewListener("JS_LISTENER_COMM_BUS").
// The returned listener has .on(channel, cb), .off(channel, cb), and
// .call(channel, ...args) methods.

type viewListener
@val external registerViewListener: string => viewListener = "RegisterViewListener"
@send external listenerOn: (viewListener, string, 'a => unit) => unit = "on"
@send external listenerOff: (viewListener, string, 'a => unit) => unit = "off"
@send external listenerCall: (viewListener, string, 'a) => unit = "call"
@send external listenerCall0: (viewListener, string) => unit = "call"
@send external listenerCall2: (viewListener, string, 'a, 'b) => unit = "call"

// CommBus channel-style: in newer MSFS SDKs, RegisterViewListener provides a
// listener that supports raw string broadcast. We bind separately for clarity.
@val external getCommBus: unit => viewListener = "RegisterViewListener"

// ---------- Helpers used by the store ----------
// Inlined to avoid call overhead. The compiler will fold these into call sites.

@inline
let readByType = (varType: int, name: string, unit: string): 'a =>
  switch varType {
  | 1 => getGlobalVarValue(name, unit)
  | 2 => getGameVarValue(name, unit)
  | _ => getSimVarValue(name, unit)
  }

// Strict equality check that handles NaN as equal-to-itself for our purposes
// (avoids spurious notifications when MSFS returns NaN repeatedly for an
// unconfigured var).
@inline
let valueChanged = (a: 'a, b: 'a): bool => {
  // NaN !== NaN in JS; treat two NaNs as equal so we don't spam updates.
  // Ref-equality first (cheapest), then NaN check.
  if Obj.magic(a) === Obj.magic(b) {
    false
  } else {
    let aIsNaN = Obj.magic(a) !== Obj.magic(a)
    let bIsNaN = Obj.magic(b) !== Obj.magic(b)
    !(aIsNaN && bIsNaN)
  }
}
