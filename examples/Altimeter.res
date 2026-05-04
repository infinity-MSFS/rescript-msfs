// examples/Altimeter.res
//
// Tiny altimeter panel: reads SimVars (A:vars) and reads/writes LVars.
// A-vars are owned by the sim/WASM; JS just observes them. LVars are the
// JS<->WASM bridge — safe to write from the cockpit UI.

open InfinityMSFS

module Altimeter = {
  @react.component
  let make = () => {
    // ---- Reads (A:vars) ----
    let (alt, _) = useSimVar("INDICATED ALTITUDE", "feet", ())
    let (vs, _) = useSimVar("VERTICAL SPEED", "feet per minute", ~maxStaleness=100.0, ())

    // ---- LVars (read + write) ----
    // Local baro setting in inHg, owned by the WASM. Buttons nudge it
    // here; WASM observes the LVar and applies it to the A-var.
    let (baro, setBaro) = useSimVar("L:DC10_BARO_INHG", "number", ())

    // Test button toggle, also an LVar.
    let (lightsTest, setLightsTest) = useSimVar("L:LIGHTS_TEST", "bool", ())

    // Coherent broadcast from WASM (display-only).
    let efisMode = Coherent.useCoherentEventValue("EFIS_MODE_CHANGE", ~initial="ROSE_NAV")

    let formatVS = vs => {
      let absVs = Float.toString(Math.abs(vs))
      vs >= 0.0 ? `+${absVs}` : `-${absVs}`
    }

    <div className={lightsTest ? "altimeter test-mode" : "altimeter"}>
      <div className="alt-tape"> {React.string(`ALT ${Float.toString(alt)}`)} </div>
      <div className="vs-tape"> {React.string(`VS ${formatVS(vs)}`)} </div>
      <div className="qnh">
        {React.string(`BARO ${Float.toString(baro)}`)}
        <button onClick={_ => setBaro(baro +. 0.01)}> {React.string("+")} </button>
        <button onClick={_ => setBaro(baro -. 0.01)}> {React.string("-")} </button>
      </div>
      <div className="lights-test">
        <button onClick={_ => setLightsTest(Obj.magic(!lightsTest))}>
          {React.string(lightsTest ? "LIGHTS TEST: ON" : "LIGHTS TEST: OFF")}
        </button>
      </div>
      <div className="efis-mode"> {React.string(efisMode)} </div>
    </div>
  }
}

// ---------- Bootstrap ----------

@module("react-dom/client")
external createRoot: Dom.element => 'root = "createRoot"

@send external rootRender: ('root, React.element) => unit = "render"

let mount = (): unit => {
  let target = RenderTarget.getRenderTarget()
  let root = createRoot(target)
  rootRender(
    root,
    <InfinityMSFS.Provider>
      <Altimeter />
    </InfinityMSFS.Provider>,
  )
}
