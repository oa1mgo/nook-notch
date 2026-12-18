import * as fs from "node:fs"
const OUT = "/tmp/oc-spike/events.jsonl"
const ctxdump = "/tmp/oc-spike/ctx.txt"
function rec(o) { try { fs.appendFileSync(OUT, JSON.stringify(o) + "\n") } catch {} }
export default {
  id: "nook-probe",
  async setup(ctx) {
    const dump = []
    dump.push("top: " + Object.keys(ctx).join(","))
    for (const k of ["session","permission","question","tool","event","storage","rpc"]) {
      const v = ctx[k]
      dump.push(`${k}: ${v == null ? "NULL" : Object.keys(v).join(",")}`)
    }
    dump.push("permission.reply arity: " + (ctx.permission?.reply ? ctx.permission.reply.length : "n/a"))
    dump.push("session.question keys: " + Object.keys(ctx.session?.question ?? {}).join(","))
    fs.writeFileSync(ctxdump, dump.join("\n"))
    const ctrl = new AbortController()
    void (async () => {
      try {
        for await (const ev of ctx.event.subscribe({ signal: ctrl.signal }))
          rec({ ts: Date.now(), type: ev.type, payload: ev.properties ?? ev })
      } catch (e) { rec({ ts: Date.now(), type: "SUBSCRIBE_ERROR", payload: String(e && e.message) }) }
    })()
    return () => ctrl.abort()
  },
}
