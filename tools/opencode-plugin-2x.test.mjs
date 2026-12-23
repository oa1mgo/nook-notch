// Verification harness for the opencode 2.x compatibility layer in
// Nook/Resources/opencode-plugin/index.js.
//
// Feeds the recorded 2.x fixtures (docs/specs/fixtures/opencode-2x/) through
// the plugin's setup(ctx) entry and asserts the translated 1.x/compat payloads
// against docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md §4.1
// (acceptance items 1, 2, 5, 7, 8).
//
// Run: node tools/opencode-plugin-2x.test.mjs

import net from "node:net";
import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const PLUGIN_SRC = path.join(ROOT, "Nook/Resources/opencode-plugin/index.js");
const FIXTURES = path.join(ROOT, "docs/specs/fixtures/opencode-2x");

const ID = `${process.pid}-${Date.now()}`;
const TMP = `/tmp/nook-v2test-${ID}`;
fs.mkdirSync(TMP, { recursive: true });
const HOOK_SOCK = `${TMP}/nook.sock`;
const CMD_SOCK = `${TMP}/nook-command.sock`;
const DEBUG_LOG = `${TMP}/plugin-debug.log`;

// Patch only the transport paths of a temp copy; the translation logic is
// exercised verbatim from the repo file.
let src = fs.readFileSync(PLUGIN_SRC, "utf8");
src = src.replace('const SOCKET_PATH = "/tmp/nook.sock";', `const SOCKET_PATH = ${JSON.stringify(HOOK_SOCK)};`);
src = src.replace(
  "const COMMAND_SOCKET_PATH = `/tmp/nook-command-${INSTANCE_PID}.sock`;",
  `const COMMAND_SOCKET_PATH = ${JSON.stringify(CMD_SOCK)};`,
);
src = src.replace('const DEBUG_LOG = "/tmp/nook-plugin-debug.log";', `const DEBUG_LOG = ${JSON.stringify(DEBUG_LOG)};`);
const PATCHED = path.join(TMP, "index.mjs");
fs.writeFileSync(PATCHED, src);

const plugin = (await import(pathToFileURL(PATCHED).href)).default;
assert.equal(plugin.id, "nook", "default export must be the dual-form definition object");
assert.equal(typeof plugin.setup, "function", "2.x entry: setup(ctx)");
assert.equal(typeof plugin.server, "function", "1.x entry: server(input)");

// --- Hook socket (Nook's receive side) --------------------------------------
const received = [];
const hookServer = net.createServer((socket) => {
  let buf = "";
  socket.on("data", (c) => { buf += c.toString(); });
  socket.on("end", () => {
    for (const line of buf.split("\n")) {
      const t = line.trim();
      if (!t) continue;
      try { received.push(JSON.parse(t)); } catch {}
    }
  });
});
await new Promise((r) => hookServer.listen(HOOK_SOCK, r));

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function settle() {
  let last = -1;
  for (let i = 0; i < 40; i++) {
    await sleep(30);
    if (received.length === last && received.length > 0) return;
    last = received.length;
  }
}

function rowToEvent(row) {
  if (row.payload && typeof row.payload === "object") {
    // Pool A rows: {ts, type, payload: <properties envelope>}
    return { type: row.type, properties: row.payload };
  }
  // Pool B rows: flat {ts, type, location?, data}
  return row;
}

function loadFixture(name) {
  return fs.readFileSync(path.join(FIXTURES, name), "utf8")
    .split("\n")
    .filter((l) => l.trim().length > 0)
    .map((l) => rowToEvent(JSON.parse(l)));
}

function makeCtx(directory, events) {
  const calls = { permissionReply: [], formReply: [], formCancel: [], prompt: [] };
  const ctx = {
    location: { directory },
    permission: { reply: async (args) => { calls.permissionReply.push(args); } },
    session: {
      form: {
        reply: async (args) => { calls.formReply.push(args); },
        cancel: async (args) => { calls.formCancel.push(args); },
      },
      prompt: async (args) => { calls.prompt.push(args); },
    },
    event: {
      subscribe: async function* ({ signal }) {
        for (const ev of events) yield ev;
        await new Promise((resolve) => signal?.addEventListener("abort", resolve));
      },
    },
  };
  return { ctx, calls };
}

function sendCommand(cmd) {
  return new Promise((resolve) => {
    const s = new net.Socket();
    s.connect(CMD_SOCK, () => { s.end(JSON.stringify(cmd)); });
    s.on("error", () => resolve());
    s.on("close", () => resolve());
  });
}

async function waitFor(predicate, label) {
  for (let i = 0; i < 60; i++) {
    if (predicate()) return;
    await sleep(25);
  }
  throw new Error(`timeout waiting for ${label}`);
}

const byType = (type) => received.filter((p) => p.type === type);
const cleanups = [];

// ============================================================================
// 1) Pool A baseline — full vocabulary translation
// ============================================================================
{
  received.length = 0;
  const dir = "/private/tmp/oc-spike";
  const events = loadFixture("poolA-baseline-2026-12-16.jsonl");
  const { ctx } = makeCtx(dir, events);
  cleanups.push(await plugin.setup(ctx));
  await settle();

  const sessionId = "ses_d81daa4d9ffeBuZhYi0gQdSqJU";

  // capabilities must be the very first payload, before any compatible event
  assert.equal(received[0]?.type, "opencode.capabilities", "capabilities must precede the first event");
  assert.deepEqual(
    {
      sessionID: received[0].properties.sessionID,
      cwd: received[0].properties.cwd,
      protocol: received[0].properties.protocol,
      commandSocketOnly: received[0].properties.commandSocketOnly,
      formReply: received[0].properties.formReply,
      pid: received[0].properties.pid,
    },
    {
      sessionID: sessionId,
      cwd: dir,
      protocol: 2,
      commandSocketOnly: true,
      formReply: true,
      pid: process.pid,
    },
    "capabilities payload",
  );
  assert.equal(byType("opencode.capabilities").length, 1, "capabilities is sent once per session");
  assert.ok(received.every((p) => p.origin === "opencode"), "every payload carries origin=opencode");

  // session.created / renamed
  const created = byType("session.created")[0];
  assert.equal(created?.properties.sessionID, sessionId);
  assert.equal(created?.properties.info?.directory, dir, "info.directory from data.location");
  const renamed = byType("session.updated")[0];
  assert.equal(renamed?.properties.info?.directory, dir, "renamed keeps info.directory");
  assert.equal(renamed?.properties.info?.title, "Echo spike-permission command");

  // user prompt: message.updated then text part
  const userMsg = byType("message.updated").find((p) => p.properties.info?.role === "user");
  assert.equal(userMsg?.properties.info?.id, "msg_27e255b2d001ZWvPC50BGCqzC1");
  const promptPart = byType("message.part.updated").find(
    (p) => p.properties.part?.type === "text"
      && p.properties.part?.messageID === "msg_27e255b2d001ZWvPC50BGCqzC1",
  );
  assert.equal(promptPart?.properties.part?.text, "Run the bash command: echo spike-permission");

  // step-* events must not synthesize step-start parts; busy once per execution
  assert.equal(
    byType("session.status").filter((p) => p.properties.status?.type === "busy").length,
    byType("session.execution.started").length || events.filter((e) => e.type === "session.execution.started").length,
    "one busy per execution.started (steps do not re-send)",
  );
  assert.ok(!byType("message.part.updated").some((p) => p.properties.part?.type === "step-start"));

  // streaming text / reasoning
  const textDelta = byType("message.part.delta").find((p) => p.properties.field === "text");
  assert.equal(textDelta?.properties.messageID, "msg_27e256191001U5U5Qi0spnuRdz");
  assert.ok(textDelta?.properties.delta.length > 0);
  const reasoningDelta = byType("message.part.delta").find((p) => p.properties.field === "reasoning");
  assert.equal(reasoningDelta?.properties.messageID, "msg_27e255b9d0010Cnfvic6ODcwNW");
  const reasoningPart = byType("message.part.updated").find(
    (p) => p.properties.part?.type === "reasoning" && p.properties.part?.text?.length > 0,
  );
  assert.equal(reasoningPart?.properties.part?.text, "The user wants to run a bash command. Let me do it.");
  const finalText = byType("message.part.updated").find(
    (p) => p.properties.part?.type === "text"
      && p.properties.part?.messageID === "msg_27e256191001U5U5Qi0spnuRdz"
      && p.properties.part?.text?.length > 0,
  );
  assert.ok(finalText?.properties.part?.text.startsWith("命令被权限系统拒绝了"));

  // step.ended → message.updated(assistant, finish)
  const finishMsg = byType("message.updated").find((p) => p.properties.info?.role === "assistant");
  assert.ok(finishMsg, "step.ended must synthesize assistant message.updated");
  assert.equal(finishMsg.properties.messageID, finishMsg.properties.info?.id);

  // tool: shell normalized to bash, running → error (fixture's tool failed)
  const toolParts = byType("message.part.updated").filter((p) => p.properties.part?.type === "tool");
  const running = toolParts.find((p) => p.properties.part.state?.status === "running");
  const failed = toolParts.find((p) => p.properties.part.state?.status === "error");
  assert.equal(running?.properties.part.tool, "bash", "shell → bash normalization");
  assert.equal(running?.properties.part.callID, "call_00_p186ldh2ujdxda3de1i9l7w7");
  assert.deepEqual(running?.properties.part.state.input, { command: "echo spike-permission" });
  assert.equal(failed?.properties.part.tool, "bash", "tool name persists from input.started cache");
  assert.equal(failed?.properties.part.state.status, "error");
  assert.ok(failed?.properties.part.state.error.includes("non-interactive run"));

  // permission.asked flattened + normalized
  const perm = byType("permission.asked")[0];
  assert.equal(perm?.properties.id, "per_27e25617c001LWaqhQH9xlxCkB");
  assert.equal(perm?.properties.permission, "bash", "permission action shell → bash");
  assert.deepEqual(perm?.properties.patterns, ["echo spike-permission"]);
  assert.deepEqual(perm?.properties.always, ["echo *"]);
  assert.deepEqual(perm?.properties.metadata, { command: "echo spike-permission" });
  assert.deepEqual(perm?.properties.tool, { callID: "call_00_p186ldh2ujdxda3de1i9l7w7" });

  // permission.replied flat
  const permReply = byType("permission.replied")[0];
  assert.equal(permReply?.properties.requestID, "per_27e25617c001LWaqhQH9xlxCkB");
  assert.equal(permReply?.properties.reply, "reject");

  // execution.succeeded → status idle then legacy session.idle, in order
  const idleIdx = received.findIndex((p) => p.type === "session.status" && p.properties.status?.type === "idle");
  const legacyIdleIdx = received.findIndex((p) => p.type === "session.idle");
  assert.ok(idleIdx >= 0 && legacyIdleIdx > idleIdx, "status idle must precede session.idle");

  // location.shutdown → interrupted{reason:shutdown}, never sessionRemoved
  const shutdown = byType("opencode.execution.interrupted").filter((p) => p.properties.reason === "shutdown");
  assert.equal(shutdown.length, 1);
  assert.equal(shutdown[0].properties.sessionID, sessionId);
  assert.equal(byType("opencode.sessionRemoved").length, 0, "decision B: shutdown never removes");
}

// ============================================================================
// 2) Shared-service broadcast: a second location's ctx must not re-forward
// ============================================================================
{
  const countBefore = received.length;
  const events = loadFixture("poolA-baseline-2026-12-16.jsonl");
  const { ctx: otherCtx } = makeCtx("/private/tmp/some-other-project", events);
  cleanups.push(await plugin.setup(otherCtx));
  await settle();
  assert.equal(received.length, countBefore, "other location must not duplicate forwarded events");
  // Notice: the per-session state is process-level; the other ctx's subscribe
  // sees the same events but the ownership filter drops them before sending.
}

// ============================================================================
// 3) Pool B: failure / interruption / form flows
// ============================================================================
{
  received.length = 0;
  const dir = "/private/tmp/nook-verify/work";

  // failure
  {
    received.length = 0;
    const { ctx } = makeCtx(dir, loadFixture("poolB-events-fail1.jsonl"));
    const stop = await plugin.setup(ctx);
    await settle();
    const failed = byType("opencode.execution.failed")[0];
    assert.equal(failed?.properties.error?.type, "provider.no-route");
    assert.equal(failed?.properties.sessionID, "ses_d7d49c7fdffePx7O33sUg1tzHl");
    assert.equal(byType("session.idle").length, 0, "failed execution must not emit idle");
    stop();
  }

  // interruption (user)
  {
    received.length = 0;
    const { ctx } = makeCtx(dir, loadFixture("poolB-events-intr.jsonl"));
    const stop = await plugin.setup(ctx);
    await settle();
    const intr = byType("opencode.execution.interrupted")[0];
    assert.equal(intr?.properties.reason, "user");
    assert.equal(intr?.properties.sessionID, "ses_d7d49e117ffeZSOQ3KnGji08BU");
    stop();
  }

  // multiselect + two-field form, then command reply maps label→value
  {
    received.length = 0;
    const rows = loadFixture("poolB-events-multir.jsonl");
    const formCreated = rows.find((e) => e.type === "form.created");
    assert.ok(formCreated, "fixture must contain form.created");
    const { ctx, calls } = makeCtx(dir, [formCreated]);
    const stop = await plugin.setup(ctx);
    await settle();

    const asked = byType("question.asked")[0];
    assert.ok(asked, "form.created(kind=question) → question.asked");
    const form = formCreated.data.form;
    assert.equal(asked.properties.id, form.id, "form.id doubles as requestId");
    assert.equal(asked.properties.sessionID, form.sessionID);
    assert.equal(asked.properties.tool?.callID, form.metadata.tool.id);
    assert.equal(asked.properties.tool?.messageID, form.metadata.tool.messageID);
    assert.equal(asked.properties.questions.length, 2);
    assert.equal(asked.properties.questions[0].multiple, true, "multiselect → multiple");
    assert.equal(asked.properties.questions[0].custom, true);
    assert.deepEqual(asked.properties.questions[0].options.map((o) => o.label), ["Rust", "Go"]);
    assert.equal(asked.properties.questions[1].multiple, false);
    assert.equal(asked.properties.questions[0].question, "Which languages do you use?");
    assert.equal(asked.properties.questions[0].header, "Languages");

    await waitFor(() => fs.existsSync(CMD_SOCK), "command socket");
    await sendCommand({
      cmd: "question.reply",
      sessionId: form.sessionID,
      requestId: form.id,
      answers: [["Rust"], ["probe-answer"]],
      directory: dir,
    });
    await waitFor(() => calls.formReply.length > 0, "ctx.session.form.reply call");
    assert.deepEqual(calls.formReply[0], {
      sessionID: form.sessionID,
      formID: form.id,
      answer: { q0: ["Rust"], q1: "probe-answer" },
    }, "answers map to {fieldKey: value}; multiselect stays an array");
    stop();
  }

  // form.replied / form.cancelled → question.replied / question.rejected
  {
    received.length = 0;
    const rows = loadFixture("poolB-events-formr.jsonl");
    const replied = rows.find((e) => e.type === "form.replied");
    assert.ok(replied);
    const { ctx } = makeCtx(dir, [replied]);
    const stop = await plugin.setup(ctx);
    await settle();
    const q = byType("question.replied")[0];
    assert.equal(q?.properties.id, replied.data.id);
    assert.equal(q?.properties.sessionID, replied.data.sessionID);
    stop();
  }
  {
    received.length = 0;
    const rows = loadFixture("poolB-events-cancel.jsonl");
    const created = rows.find((e) => e.type === "form.created");
    const cancelled = rows.find((e) => e.type === "form.cancelled");
    assert.ok(created && cancelled);
    const { ctx, calls } = makeCtx(dir, [created, cancelled]);
    const stop = await plugin.setup(ctx);
    await settle();
    const q = byType("question.rejected")[0];
    assert.equal(q?.properties.id, cancelled.data.id);
    assert.equal(q?.properties.sessionID, cancelled.data.sessionID);

    // question.cancel command → ctx.session.form.cancel
    await sendCommand({
      cmd: "question.cancel",
      sessionId: created.data.form.sessionID,
      requestId: created.data.form.id,
      message: "cancelled by user",
      directory: dir,
    });
    await waitFor(() => calls.formCancel.length > 0, "ctx.session.form.cancel call");
    assert.deepEqual(calls.formCancel[0], {
      sessionID: created.data.form.sessionID,
      formID: created.data.form.id,
      message: "cancelled by user",
    });
    stop();
  }
}

// ============================================================================
// 4) Command socket: permission.reply (with and without sessionId), session.prompt
// ============================================================================
{
  received.length = 0;
  const dir = "/private/tmp/nook-verify/perm-test";
  const events = [
    {
      type: "permission.asked",
      location: { directory: dir },
      data: {
        id: "per_test_1",
        sessionID: "ses_perm_test",
        action: "shell",
        resources: ["echo hi"],
        save: ["echo *"],
        source: { type: "tool", messageID: "msg_1", id: "call_1" },
      },
    },
  ];
  const { ctx, calls } = makeCtx(dir, events);
  const stop = await plugin.setup(ctx);
  await settle();
  assert.equal(byType("permission.asked").length, 1);
  await waitFor(() => fs.existsSync(CMD_SOCK), "command socket");

  // new Nook: carries sessionId
  await sendCommand({
    cmd: "permission.reply",
    sessionId: "ses_perm_test",
    requestId: "per_test_1",
    reply: "once",
    directory: dir,
  });
  await waitFor(() => calls.permissionReply.length > 0, "ctx.permission.reply call");
  assert.deepEqual(calls.permissionReply[0], {
    sessionID: "ses_perm_test",
    requestID: "per_test_1",
    decision: "once",
  });

  // old Nook without sessionId: cached (requestId → sessionID) fallback
  await sendCommand({
    cmd: "permission.reply",
    requestId: "per_test_1",
    reply: "reject",
    directory: dir,
  });
  await waitFor(() => calls.permissionReply.length >= 2, "fallback ctx.permission.reply call");
  assert.equal(calls.permissionReply[1].decision, "reject");
  assert.equal(calls.permissionReply[1].sessionID, "ses_perm_test");

  // session.prompt → ctx.session.prompt({ sessionID, text })
  await sendCommand({
    cmd: "session.prompt",
    sessionId: "ses_perm_test",
    text: "hello from nook",
    directory: dir,
  });
  await waitFor(() => calls.prompt.length > 0, "ctx.session.prompt call");
  assert.deepEqual(calls.prompt[0], { sessionID: "ses_perm_test", text: "hello from nook" });
  stop();
}

// ============================================================================
// 5) session.deleted: active session gets interrupted first, then removed
// ============================================================================
{
  received.length = 0;
  const dir = "/private/tmp/nook-verify/deleted-test";
  const events = [
    {
      type: "session.execution.started",
      properties: { id: "evt_del_1", location: { directory: dir }, data: { sessionID: "ses_del_test" } },
    },
    {
      type: "session.deleted",
      properties: { id: "evt_del_2", location: { directory: dir }, data: { sessionID: "ses_del_test" } },
    },
  ];
  const { ctx } = makeCtx(dir, events);
  const stop = await plugin.setup(ctx);
  await settle();
  const intr = byType("opencode.execution.interrupted");
  const removed = byType("opencode.sessionRemoved");
  assert.equal(intr.length, 1, "active session is interrupted before removal");
  assert.equal(removed.length, 1);
  assert.equal(removed[0].properties.reason, "deleted");
  assert.ok(
    received.indexOf(intr[0]) < received.indexOf(removed[0]),
    "interrupted must precede sessionRemoved",
  );
  stop();
}

// ============================================================================
// 6) 30s busy heartbeat keeps long retry / compaction windows past the 90s
//    quiet expiry (§4.1 session.retry.scheduled / compaction, §4.5 item 1)
// ============================================================================
{
  const realSetInterval = globalThis.setInterval;
  const realClearInterval = globalThis.clearInterval;
  const realDateNow = Date.now;
  let now = 1_700_000_000_000;
  const intervals = [];
  Date.now = () => now;
  globalThis.setInterval = (fn, ms) => {
    const handle = { fn, ms, cleared: false };
    intervals.push(handle);
    return handle;
  };
  globalThis.clearInterval = (h) => { if (h && typeof h === "object") h.cleared = true; };

  try {
    // --- retry.scheduled with `at` 5 minutes out ---
    received.length = 0;
    const dir = "/private/tmp/nook-verify/heartbeat-test";
    const retryAt = now + 300_000;
    const { ctx } = makeCtx(dir, [{
      type: "session.retry.scheduled",
      location: { directory: dir },
      data: { sessionID: "ses_hb_retry", attempt: 1, at: retryAt },
    }]);
    const stop = await plugin.setup(ctx);
    await settle();

    assert.equal(byType("session.status").length, 1, "retry scheduled emits one status");
    assert.equal(byType("session.status")[0].properties.status.type, "retry");
    assert.equal(intervals.length, 1, "a heartbeat interval is registered");
    assert.equal(intervals[0].ms, 30000, "heartbeat interval is 30s");

    for (let i = 1; i <= 4; i++) {
      now += 30000;
      intervals[0].fn();
      await settle();
      const busy = byType("session.status").filter((p) => p.properties.status.type === "busy");
      assert.equal(busy.length, i, `heartbeat #${i} emits busy after ${i * 30}s`);
      assert.equal(intervals[0].cleared, false, "heartbeat stays alive before `at`");
    }

    // past `at`: the heartbeat must stop on its own and emit nothing more.
    const busyBefore = byType("session.status").filter((p) => p.properties.status.type === "busy").length;
    now = retryAt;
    intervals[0].fn();
    await settle();
    assert.equal(intervals[0].cleared, true, "heartbeat clears itself at `at`");
    assert.equal(
      byType("session.status").filter((p) => p.properties.status.type === "busy").length,
      busyBefore,
      "no busy after `at`",
    );
    stop();

    // --- compaction.started: immediate busy + 30s heartbeat ---
    received.length = 0;
    intervals.length = 0;
    now = 1_700_000_500_000;
    const dir2 = "/private/tmp/nook-verify/compaction-test";
    const { ctx: ctx2 } = makeCtx(dir2, [{
      type: "session.compaction.started",
      location: { directory: dir2 },
      data: { sessionID: "ses_hb_compact" },
    }]);
    const stop2 = await plugin.setup(ctx2);
    await settle();
    assert.equal(byType("session.status").length, 1, "compaction start refreshes liveness");
    assert.equal(byType("session.status")[0].properties.status.type, "busy");
    assert.equal(intervals.length, 1, "compaction starts a heartbeat");
    assert.equal(intervals[0].ms, 30000);

    for (let i = 2; i <= 3; i++) {
      now += 30000;
      intervals[0].fn();
      await settle();
      assert.equal(byType("session.status").length, i, `compaction heartbeat #${i - 1} emits busy`);
    }
    intervals[0].cleared = true; // release the timer before restoring the clock
    stop2();
  } finally {
    Date.now = realDateNow;
    globalThis.setInterval = realSetInterval;
    globalThis.clearInterval = realClearInterval;
  }
}

// ============================================================================
// 7) Shared-service broadcast: a non-owner subscription must not consume the
//    replay guard before the owning location sees the same event
// ============================================================================
{
  received.length = 0;
  const tag = `${Date.now()}-${Math.floor(Math.random() * 1e6)}`;
  const dirOwner = `${TMP}/owner-${tag}`;
  const dirOther = `${TMP}/other-${tag}`;
  fs.mkdirSync(dirOwner, { recursive: true });
  fs.mkdirSync(dirOther, { recursive: true });
  // On macOS TMP is /tmp/... while opencode's real event headers use the
  // resolved /private/tmp/... path; ownership matching must see through it.
  const realOwner = fs.realpathSync(dirOwner);
  assert.notEqual(realOwner, dirOwner, "test expects /tmp vs /private/tmp alias");

  const makeQueueCtx = (directory) => {
    const calls = { permissionReply: [], formReply: [], formCancel: [], prompt: [] };
    let queue = [];
    let wake = null;
    const ctx = {
      location: { directory },
      permission: { reply: async (a) => calls.permissionReply.push(a) },
      session: {
        form: { reply: async (a) => calls.formReply.push(a), cancel: async (a) => calls.formCancel.push(a) },
        prompt: async (a) => calls.prompt.push(a),
      },
      event: {
        subscribe: async function* ({ signal }) {
          while (!signal?.aborted) {
            if (queue.length === 0) {
              await new Promise((resolve) => {
                wake = resolve;
                signal?.addEventListener("abort", () => resolve(), { once: true });
              });
              wake = null;
            }
            while (queue.length > 0) yield queue.shift();
          }
        },
      },
    };
    return { ctx, calls, push: (ev) => { queue.push(ev); if (wake) wake(); } };
  };

  const owner = makeQueueCtx(dirOwner);
  const other = makeQueueCtx(dirOther);
  const stopOwner = await plugin.setup(owner.ctx);
  const stopOther = await plugin.setup(other.ctx);
  await waitFor(() => fs.existsSync(CMD_SOCK), "command socket for queue test");

  const sessionId = `ses_broadcast_${tag}`;
  const createdEvent = {
    type: "session.created",
    properties: {
      id: `evt_created_${tag}`,
      location: { directory: realOwner },
      data: { sessionID: sessionId, title: "Broadcast test" },
    },
  };

  // Non-owner is served first; it must drop the event WITHOUT marking its id
  // seen, otherwise the real owner skips it as a duplicate.
  other.push(createdEvent);
  await sleep(60);
  assert.equal(byType("session.created").length, 0, "non-owner must not forward session.created");
  assert.equal(byType("opencode.capabilities").length, 0, "non-owner must not declare capabilities");

  owner.push(createdEvent);
  await waitFor(() => byType("session.created").length === 1, "owner session.created");
  assert.equal(byType("opencode.capabilities").length, 1, "owner emits capabilities");
  assert.ok(
    received.findIndex((p) => p.type === "opencode.capabilities")
      < received.findIndex((p) => p.type === "session.created"),
    "capabilities must precede the first compatible event",
  );
  assert.equal(byType("session.created")[0].properties.sessionID, sessionId);
  assert.equal(byType("session.created")[0].properties.info?.title, "Broadcast test");

  // Location-less follow-up, broadcast to both again (non-owner first):
  // ownership now resolves through sessionDir, so the owner still gets it.
  const inboxEvent = {
    type: "session.inbox.enqueued",
    properties: {
      id: `evt_inbox_${tag}`,
      data: {
        sessionID: sessionId,
        inboxID: `inbox_${tag}`,
        item: { type: "user", payload: { text: "hello after broadcast race" } },
      },
    },
  };
  other.push(inboxEvent);
  await sleep(60);
  assert.equal(byType("message.updated").length, 0, "non-owner must not forward inbox event");

  owner.push(inboxEvent);
  await waitFor(() => byType("message.updated").length === 1, "owner inbox message.updated");
  const userMsg = byType("message.updated")[0];
  assert.equal(userMsg.properties.info?.role, "user");
  assert.equal(userMsg.properties.info?.id, `inbox_${tag}`);
  const userText = byType("message.part.updated").find(
    (p) => p.properties.part?.type === "text" && p.properties.part?.messageID === `inbox_${tag}`,
  );
  assert.equal(userText?.properties.part?.text, "hello after broadcast race");

  stopOwner();
  stopOther();
}

// --- teardown ---------------------------------------------------------------
for (const stop of cleanups) {
  try { stop?.(); } catch {}
}
hookServer.close();
fs.rmSync(TMP, { recursive: true, force: true });
console.log("opencode-plugin-2x.test.mjs: all assertions passed");
process.exit(0);
