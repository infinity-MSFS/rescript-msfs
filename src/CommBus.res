// CommBus is the in-process JS<->WASM message bus exposed by MSFS via
// RegisterViewListener("JS_LISTENER_COMM_BUS"). It supports raw string
// channels and typed JSON channels.
//
// This module provides:
//
//   1. `Channel.t<'a>` -- a typed channel wrapping a string name and a
//      codec. Send/receive typed values without manual JSON.parse/stringify
//      everywhere.
//
//   2. `subscribe` -- listener registration with deduplication. Many
//      components subscribing to the same channel only consume one
//      underlying RegisterViewListener slot.
//
//   3. `request` -- request/response with promise-based correlation via
//      monotonically increasing request IDs. Mirrors the {requestId, payload}
//      envelope pattern.
//
//   4. `broadcast` -- fire-and-forget on a channel.
//
//   5. React hooks: `useChannel`, `useChannelValue`, `useRequest`.
//
// Wire format on typed channels: the listener serializes via JSON.stringify
// on send and JSON.parse on receive. The request/response envelope is:
//
//     { rid: number, payload: <user payload> }
//
// Responses are sent on a sibling channel formed by appending "::reply".

// ---------- Bus singleton ----------

type bus = {mutable inner: option<SimBridge.viewListener>}

let bus: bus = {inner: None}

let getBus = (): SimBridge.viewListener =>
  switch bus.inner {
  | Some(b) => b
  | None =>
    let b = SimBridge.registerViewListener("JS_LISTENER_COMM_BUS")
    bus.inner = Some(b)
    b
  }

// ---------- Channels ----------

module Channel = {
  type codec<'a> = {
    encode: 'a => string,
    decode: string => 'a,
  }

  type t<'a> = {
    name: string,
    codec: codec<'a>,
  }

  // Built-in codecs.
  let json: codec<'a> = {
    encode: v => Js.Json.stringifyAny(v)->Option.getOr(""),
    decode: s => s->Js.Json.parseExn->Obj.magic,
  }

  let string: codec<string> = {
    encode: s => s,
    decode: s => s,
  }

  @doc("
  Make a channel with an explicit codec. Use `makeJson` if you want the
  default JSON.stringify/parse behavior.
  ")
  let make = (name: string, codec: codec<'a>): t<'a> => {name, codec}

  @doc("
  Make a channel that uses JSON.stringify/parse for its payload. The most
  common case.
  ")
  let makeJson = (name: string): t<'a> => {
    name,
    codec: Obj.magic(json), // type-erased default codec
  }

  @doc("
  Make a string channel -- raw payloads pass through untouched.
  ")
  let makeString = (name: string): t<string> => {name, codec: string}
}

// ---------- Subscription dedup ----------
//
// Each channel is subscribed to the underlying listener at most once. Local
// callbacks fan out from a single dispatch.

type subBucket = {
  mutable callbacks: array<string => unit>,
  mutable attached: bool,
  mutable rawHandler: option<string => unit>,
}

let buckets: dict<subBucket> = Dict.make()

let bucketFor = (channel: string): subBucket =>
  switch Dict.get(buckets, channel) {
  | Some(b) => b
  | None =>
    let b: subBucket = {callbacks: [], attached: false, rawHandler: None}
    Dict.set(buckets, channel, b)
    b
  }

let attachIfNeeded = (channel: string, b: subBucket): unit =>
  if !b.attached {
    let handler = (raw: string) => {
      let cbs = b.callbacks
      let len = Array.length(cbs)
      for i in 0 to len - 1 {
        (cbs->Array.getUnsafe(i))(raw)
      }
    }
    b.rawHandler = Some(handler)
    SimBridge.listenerOn(getBus(), channel, handler)
    b.attached = true
  }

let detachIfEmpty = (channel: string, b: subBucket): unit =>
  if b.attached && Array.length(b.callbacks) === 0 {
    switch b.rawHandler {
    | Some(h) => SimBridge.listenerOff(getBus(), channel, h)
    | None => ()
    }
    b.rawHandler = None
    b.attached = false
    Dict.delete(buckets, channel)
  }

// ---------- Public subscribe / publish ----------

@doc("
Subscribe to a channel. Returns an unsubscribe function. The callback receives
decoded values typed by the channel's codec.
")
let subscribe = (channel: Channel.t<'a>, fn: 'a => unit): (unit => unit) => {
  let b = bucketFor(channel.name)
  let raw = (s: string) => fn(channel.codec.decode(s))
  Array.push(b.callbacks, raw)
  attachIfNeeded(channel.name, b)
  () => {
    let cbs = b.callbacks
    let len = Array.length(cbs)
    let out = []
    let removed = ref(false)
    for i in 0 to len - 1 {
      let cur = cbs->Array.getUnsafe(i)
      if !removed.contents && cur === raw {
        removed := true
      } else {
        Array.push(out, cur)
      }
    }
    b.callbacks = out
    detachIfEmpty(channel.name, b)
  }
}

@doc("
Broadcast a typed value on a channel. Fire-and-forget.
")
let broadcast = (channel: Channel.t<'a>, value: 'a): unit =>
  SimBridge.listenerCall(getBus(), channel.name, channel.codec.encode(value))

// ---------- Request/response ----------
//
// Envelope: { rid, payload }. Request goes on `<channel>`, reply on
// `<channel>::reply`. The server side (typically WASM) decodes the incoming
// envelope, computes the response, and broadcasts on the reply channel with
// the matching rid.

// Browser-style setTimeout / clearTimeout. We bind them as proper externals
// rather than inlining %raw so the compiler tracks usage cleanly.
@val external setTimeout: (unit => unit, int) => int = "setTimeout"
@val external clearTimeout: int => unit = "clearTimeout"

type pending = {resolve: string => unit, reject: exn => unit, timeoutId: option<int>}

let pendings: dict<pending> = Dict.make()

let nextRid: ref<int> = ref(1)

@inline
let allocRid = (): int => {
  let r = nextRid.contents
  nextRid := r + 1
  r
}

// Reply listener attachment is global per channel. We keep a Set of channels
// we've already attached the reply listener for.
let replyAttached: dict<bool> = Dict.make()

let attachReply = (channel: string): unit =>
  switch Dict.get(replyAttached, channel) {
  | Some(_) => ()
  | None =>
    let replyChannel = channel ++ "::reply"
    let handler = (raw: string) => {
      // Parse {rid, payload}; resolve the matching pending.
      let parsed: {"rid": int, "payload": Js.Json.t} = Obj.magic(Js.Json.parseExn(raw))
      let rid = parsed["rid"]
      let key = string_of_int(rid)
      switch Dict.get(pendings, key) {
      | None => () // unknown rid; ignore (timed out, or stray reply)
      | Some(p) =>
        Dict.delete(pendings, key)
        switch p.timeoutId {
        | Some(id) => clearTimeout(id)
        | None => ()
        }
        // Re-stringify just the payload to hand back to the codec.
        let payloadStr = Js.Json.stringifyAny(parsed["payload"])->Option.getOr("null")
        p.resolve(payloadStr)
      }
    }
    SimBridge.listenerOn(getBus(), replyChannel, handler)
    Dict.set(replyAttached, channel, true)
  }

@doc("
Request/response with timeout. The peer must reply on `<channel>::reply` with
{ rid, payload }. Default timeout is 5 seconds.
")
let request = (
  channel: Channel.t<'res>,
  ~requestCodec: Channel.codec<'req>,
  ~timeoutMs: int=5000,
  payload: 'req,
): promise<'res> => {
  attachReply(channel.name)
  let rid = allocRid()
  let key = string_of_int(rid)
  let envelope = `{"rid":${string_of_int(rid)},"payload":${requestCodec.encode(payload)}}`
  Promise.make((resolve, reject) => {
    // Schedule timeout. If it fires before a reply arrives, we drop the
    // pending entry and reject the promise.
    let onTimeout = () =>
      switch Dict.get(pendings, key) {
      | None => () // already resolved
      | Some(_) =>
        Dict.delete(pendings, key)
        reject(Failure("CommBus request timeout: " ++ channel.name))
      }
    let timeoutId = setTimeout(onTimeout, timeoutMs)
    let p: pending = {
      resolve: s => resolve(channel.codec.decode(s)),
      reject: e => reject(e),
      timeoutId: Some(timeoutId),
    }
    Dict.set(pendings, key, p)
    SimBridge.listenerCall(getBus(), channel.name, envelope)
  })
}

// ---------- React hooks ----------

@doc("
Subscribe to a channel for the lifetime of the component. The handler is
called with each typed message.
")
let useChannel = (channel: Channel.t<'a>, handler: 'a => unit): unit => {
  // Capture the latest handler in a ref so we don't tear down the underlying
  // subscription on every render -- only when the channel name changes.
  let handlerRef = React.useRef(handler)
  React.useEffect1(() => {
    handlerRef.current = handler
    None
  }, [handler])

  React.useEffect1(() => {
    let off = subscribe(channel, v => handlerRef.current(v))
    Some(off)
  }, [channel.name])
}

@doc("
Subscribe to a channel and store the most recent value as React state. Useful
when a channel acts as a 'broadcast variable'.
")
let useChannelValue = (channel: Channel.t<'a>, ~initial: 'a): 'a => {
  let (state, setState) = React.useState(() => initial)
  useChannel(channel, v => setState(_ => v))
  state
}

@doc("
Imperatively send a request and await the response. Suitable for one-off
RPCs from event handlers.
")
let useRequest = (
  channel: Channel.t<'res>,
  ~requestCodec: Channel.codec<'req>,
  ~timeoutMs: int=5000,
): ('req => promise<'res>) =>
  payload => request(channel, ~requestCodec, ~timeoutMs, payload)
