import net from "node:net";
import fs from "node:fs";

/// Path to Nook's Unix domain socket, hard-coded to match HookSocketServer.
const SOCKET_PATH = "/tmp/nook.sock";

/// Path to the command socket — Nook connects here to send commands
/// (e.g. permission replies) back to the plugin.
/// Pid-scoped so multiple opencode instances don't contend for a single
/// socket (kernel load-balances new connections across listeners, so a
/// reply could land on the wrong instance → PermissionNotFoundError).
const INSTANCE_PID = process.pid;
const COMMAND_SOCKET_PATH = `/tmp/nook-command-${INSTANCE_PID}.sock`;

/// Debug log for plugin-side troubleshooting.
const DEBUG_LOG = "/tmp/nook-plugin-debug.log";

function logDebug(message) {
  try {
    fs.appendFileSync(DEBUG_LOG, `[${new Date().toISOString()}] pid=${INSTANCE_PID} ${message}\n`);
  } catch {}
}

/// Send-failure logging is throttled: when Nook isn't running every send fails,
/// and `message.part.delta` alone fires dozens of times a minute. logDebug uses
/// appendFileSync, so un-throttled logging would mean one synchronous disk write
/// per token. Delta is skipped entirely; other types log at most once per 5s.
const SEND_FAILURE_LOG_INTERVAL_MS = 5000;
const sendFailureLoggedAt = new Map();
let sendFailureTotal = 0;

function logSendFailure(payload, err) {
  sendFailureTotal += 1;
  const type = payload?.type ?? "-";
  if (type === "message.part.delta") return;
  const now = Date.now();
  if (now - (sendFailureLoggedAt.get(type) ?? 0) < SEND_FAILURE_LOG_INTERVAL_MS) return;
  sendFailureLoggedAt.set(type, now);
  const sessionId = payload?.properties?.sessionID ?? "-";
  logDebug(
    `send failed type=${type} session=${sessionId} total=${sendFailureTotal}: ${err.message}`,
  );
}

/// Send a payload to Nook's Unix socket.
/// Failures never crash the plugin; they are logged (throttled) via logSendFailure.
/// Resolves to whether the socket accepted the payload, so callers can retry
/// state that must not be declared optimistically.
function send(payload) {
  return new Promise((resolve) => {
    let connected = false;
    try {
      const socket = new net.Socket();
      socket.connect(SOCKET_PATH, () => {
        connected = true;
        socket.end(JSON.stringify(payload) + "\n");
      });
      socket.on("error", (err) => {
        logSendFailure(payload, err);
        resolve(false);
      });
      socket.on("close", () => resolve(connected));
    } catch {
      resolve(false);
    }
  });
}

/// Create the command socket server so Nook can send commands to us.
/// Commands are JSON objects with a `cmd` field. The only command today
/// is `permission.reply`, which carries `requestId` and `reply`
/// ("once" | "always" | "reject").
function startCommandServer(input) {
  try {
    // Clean up any stale socket from a previous run.
    try { fs.unlinkSync(COMMAND_SOCKET_PATH); } catch {}
  } catch {}

  // Remove our pid-scoped socket on exit so /tmp doesn't accumulate.
  process.on("exit", () => {
    try { fs.unlinkSync(COMMAND_SOCKET_PATH); } catch {}
  });

  const server = net.createServer((socket) => {
    let buffer = "";
    socket.on("data", (chunk) => { buffer += chunk.toString(); });
    socket.on("end", () => {
      handleCommand(buffer, input);
    });
    socket.on("error", () => {});
  });

  server.on("error", (err) => {
    logDebug(`command server error: ${err.message}`);
  });

  server.listen(COMMAND_SOCKET_PATH, () => {
    logDebug(`command server listening on ${COMMAND_SOCKET_PATH}`);
  });
}

/// Handle a single command line from Nook.
async function handleCommand(rawLine, input) {
  let cmd;
  try {
    cmd = JSON.parse(rawLine);
  } catch (err) {
    logDebug(`handleCommand parse error: ${err.message}`);
    return;
  }

  logDebug(`handleCommand cmd=${JSON.stringify(cmd)}`);

  if (cmd.cmd === "permission.reply") {
    const requestId = cmd.requestId;
    const reply = cmd.reply; // "once" | "always" | "reject"
    if (!requestId || !reply) {
      logDebug("handleCommand missing requestId or reply");
      return;
    }

    try {
      const client = input?.client;
      // opencode 1.17.20 exposes the HTTP client on `client._client`
      // (HeyApi Client). The v2 permission reply route is
      // POST /permission/{requestID}/reply. When opencode runs without a
      // serverUrl (TUI mode), `client._client` is configured with an
      // in-process fetch that hits opencode's own app — so we don't need
      // a real HTTP listener on port 4096.
      const heyApiClient = client?._client;
      if (!heyApiClient || typeof heyApiClient.post !== "function") {
        logDebug("reply FAILED: no client._client.post available");
        return;
      }

      // opencode v1 permission reply body: { reply: "once" | "always" | "reject" }
      // Nook's reply values map 1:1 — no transformation needed.
      //
      // directory query: InstanceState pending-map is sharded by directory.
      // A long-lived opencode --port process can load this plugin once per
      // InstanceContext; the last startCommandServer() wins the pid socket,
      // so input.client's x-opencode-directory header may name the WRONG
      // project → PermissionNotFoundError. WorkspaceRouting prefers
      // ?directory= over the header — Nook sends session.cwd with the command.
      const res = await heyApiClient.post({
        url: "/permission/{requestID}/reply",
        path: { requestID: requestId },
        body: { reply },
        ...(cmd.directory ? { query: { directory: cmd.directory } } : {}),
      });

      logDebug(`reply OK res=${JSON.stringify(res)}`);
    } catch (err) {
      logDebug(`reply FAILED: ${err.message}\n${err.stack || ""}`);
    }
  }
  else if (cmd.cmd === "question.reply") {
    const requestId = cmd.requestId;
    const sessionId = cmd.sessionId;
    const answers = cmd.answers; // string[][] — one array per question, of selected labels/free text
    if (!requestId || !sessionId || !answers) {
      logDebug("question.reply missing requestId, sessionId, or answers");
      return;
    }
    try {
      const client = input?.client;
      const heyApiClient = client?._client;
      if (!heyApiClient || typeof heyApiClient.post !== "function") {
        logDebug("question.reply FAILED: no client._client.post available");
        return;
      }
      // opencode question reply route. Body: { answers: Array<Array<string>> }
      // URL verified against SDK gen/types.gen.d.ts: QuestionReplyData uses
      // url "/question/{requestID}/reply" with path { requestID } only —
      // NO session prefix (matches permission.reply pattern).
      // Earlier code used "/session/{sessionID}/question/{requestID}/reply"
      // which returned the opencode SPA HTML page; opencode's internal state
      // machine then timed out and fired question.rejected.
      const res = await heyApiClient.post({
        url: "/question/{requestID}/reply",
        path: { requestID: requestId },
        body: { answers },
        ...(cmd.directory ? { query: { directory: cmd.directory } } : {}),
      });
      logDebug(`question.reply OK res=${JSON.stringify(res)}`);
    } catch (err) {
      logDebug(`question.reply FAILED: ${err.message}\n${err.stack || ""}`);
    }
  }
}

const PLUGIN_VERSION = "1.6.0";

/// OpenCode 1.x plugin entry point.
/// opencode calls `server(input, options)` directly with the plugin input
/// (including `client`). We capture `input` in the closure so the command
/// socket handler can use it later for permission replies.
///
/// The module's default export is a dual-form definition object
/// (`{ id, setup, server }`): 1.x calls the `server` property, 2.x calls
/// `setup(ctx)` (see the 2.x section at the bottom of this file).
function v1Server(input) {
  logDebug(`nook plugin v${PLUGIN_VERSION} loaded serverUrl=${input?.serverUrl?.toString() ?? "undefined"} argv=${JSON.stringify(process.argv ?? [])}`);
  // Start listening for commands from Nook as soon as the plugin loads.
  startCommandServer(input);

  // Mirror opencode's own "external server" detection (tui.ts:233-249):
  // a real TCP listener exists only when --port/--hostname/--mdns is given.
  // Without those flags opencode uses an in-process transport and binds
  // nothing; PluginInput.serverUrl then fabricates http://localhost:4096
  // (opencode issue #39561), so the URL alone is not a reliable signal.
  // Fall back on serverUrl.hostname as a sanity check for the common
  // `opencode --port` case (default hostname 127.0.0.1).
  const hasExternalServer = () => {
    try {
      const argv = process.argv ?? [];
      if (argv.includes("--port") || argv.includes("--hostname") || argv.includes("--mdns")) {
        return true;
      }
      const host = input?.serverUrl?.hostname;
      return !!host && host !== "localhost" && host !== "opencode.internal";
    } catch {
      return false;
    }
  };

  // Get the actual server port from input.serverUrl (provided by OpenCode).
  // serverUrl is set after the HTTP server starts, so it may be undefined briefly.
  // URL.port returns a string (e.g. "4096") — coerce to a number so Nook's
  // Int parsing doesn't drop the event.
  // Returns null when opencode is running without a real HTTP server
  // (TUI mode without --port). Callers must treat null as "no server".
  const getServerPort = () => {
    try {
      if (!hasExternalServer()) return null;
      const raw = input?.serverUrl?.port;
      if (raw === undefined || raw === null || raw === "") return null;
      const port = Number(raw);
      return Number.isFinite(port) && port > 0 ? port : null;
    } catch {
      return null;
    }
  };

  // Send server port to Nook. Retry until Nook's socket is ready.
  // Nook might not be listening on /tmp/nook.sock when the plugin first loads.
  let retryCount = 0;
  const maxRetries = 30; // 30 * 2s = 60s
  const sendServerPort = () => {
    if (retryCount >= maxRetries) return;
    retryCount++;
    const port = getServerPort();
    // port 0 signals "no HTTP server" so Nook doesn't treat it as real.
    const reportedPort = port ?? 0;
    logDebug(`sending serverPort=${reportedPort}${port === null ? " (no serverUrl)" : ""} (attempt ${retryCount})`);
    send({
      origin: "opencode",
      type: "serverPort",
      properties: { port: reportedPort, pid: INSTANCE_PID },
    }).then(() => {
      if (retryCount < maxRetries) {
        setTimeout(sendServerPort, 2000);
      }
    });
  };
  // Initial attempt + retries every 2s
  sendServerPort();

  // Self-heal: when opencode resumes a pre-existing session it never emits
  // session.created/updated on the bus, so Nook would never register the
  // session and would drop all its events. Proactively report the current
  // session (via the in-process client) so Nook can self-heal.
  const extractSessionId = (status) => {
    if (!status || typeof status !== "object") return null;
    // Direct field: { sessionID: "ses_xxx" }
    if (typeof status.sessionID === "string" && status.sessionID.startsWith("ses_")) {
      return status.sessionID;
    }
    let obj = status;
    if (status.data && typeof status.data === "object") obj = status.data;
    if (typeof obj.sessionID === "string" && obj.sessionID.startsWith("ses_")) {
      return obj.sessionID;
    }
    const keys = Object.keys(obj).filter((k) => typeof k === "string" && k.startsWith("ses_"));
    return keys.length > 0 ? keys[0] : null;
  };
  // Fallback when status() returns empty (opencode v1.18.x server/port mode).
  // List all sessions and pick the most recently updated one.
  const listAndPickSession = async () => {
    try {
      const client = input?.client;
      if (!client || typeof client.session?.list !== "function") return null;
      const res = await client.session.list();
      const sessions = res?.data || res;
      if (!Array.isArray(sessions) || sessions.length === 0) return null;
      const sorted = [...sessions].sort((a, b) => {
        const ta = a.time?.updated ?? a.time?.created ?? 0;
        const tb = b.time?.updated ?? b.time?.created ?? 0;
        return tb - ta;
      });
      const top = sorted[0];
      return top?.id || null;
    } catch (err) {
      logDebug(`listAndPickSession error: ${err.message}`);
      return null;
    }
  };

  const reportCurrentSession = async () => {
    const client = input?.client;
    if (!client || typeof client.session?.status !== "function") {
      logDebug("reportCurrentSession: no session.status available");
      return false;
    }
    try {
      const status = await client.session.status();
      logDebug(`reportCurrentSession status=${JSON.stringify(status)}`);
      var sessionId = extractSessionId(status);
      // Fallback: status() returned empty — try listing sessions and pick
      // the most-recent one. opencode v1.18.x server mode returns empty status().
      // The guessed id is tagged source=list-fallback so Nook can treat the
      // registration as provisional: in `--port` connect mode the TUI often
      // creates a NEW session instead of resuming the guessed one, and Nook
      // drops the inactive provisional entry when that happens.
      var source;
      if (!sessionId) {
        logDebug("reportCurrentSession: status empty, falling back to session.list()");
        sessionId = await listAndPickSession();
        if (sessionId) source = "list-fallback";
      }
      if (!sessionId) {
        logDebug("reportCurrentSession: no current session yet");
        return false;
      }
      const cwd = input?.directory || process.cwd();
      await send({
        origin: "opencode",
        type: "session.started",
        properties: {
          sessionID: sessionId,
          cwd,
          pid: INSTANCE_PID,
          ...(source ? { source } : {}),
        },
      });
      logDebug(`reportCurrentSession sent session.started sessionID=${sessionId} cwd=${cwd}${source ? ` source=${source}` : ""}`);
      return true;
    } catch (err) {
      logDebug(`reportCurrentSession FAILED: ${err.message}\n${err.stack || ""}`);
      return false;
    }
  };
  let reportAttempts = 0;
  const maxReportAttempts = 30;
  const tryReportCurrentSession = async () => {
    if (reportAttempts >= maxReportAttempts) return;
    reportAttempts++;
    try {
      const ok = await reportCurrentSession();
      if (ok) {
        logDebug("reportCurrentSession succeeded, stopping retries");
        return;
      }
    } catch (err) {
      logDebug(`tryReportCurrentSession error: ${err.message}`);
    }
    if (reportAttempts < maxReportAttempts) {
      setTimeout(tryReportCurrentSession, 2000);
    }
  };
  tryReportCurrentSession();

  // opencode's working directory for this plugin instance. Injected into every
  // forwarded event so Nook can self-heal session registration immediately
  // (see ensureSessionRegistered), without waiting for session.created/
  // session.updated or the plugin's delayed session.started probe.
  const instanceCwd = input?.directory || process.cwd();

  return {
    event: async ({ event }) => {
      if (event.type === "permission.asked") {
        logDebug(`permission.asked pid=${INSTANCE_PID} props=${JSON.stringify(event.properties)}`);
      }
      // Merge pid + cwd into forwarded properties so Nook can route per-instance
      // (permission replies, serverPort association) and register the session
      // on first sighting even before opencode emits session.created/updated.
      const props = (typeof event.properties === "object" && event.properties !== null)
        ? { ...event.properties, pid: INSTANCE_PID, cwd: instanceCwd }
        : { pid: INSTANCE_PID, cwd: instanceCwd };
      await send({
        origin: "opencode",
        type: event.type,
        properties: props,
      });
    },
  };
}

// ============================================================================
// opencode 2.x compatibility layer
// ============================================================================
//
// opencode 2.x loads a default definition object `{ id, setup(ctx) }` and
// renamed its event vocabulary wholesale. This section translates the 2.x
// vocabulary back into the 1.x event surface Nook already consumes, and emits
// four compat events for what 1.x cannot express (capabilities,
// execution.failed, execution.interrupted, sessionRemoved).
//
// Contract: docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md §4.1.
//
// Shared-service note (§4.5 #6): one service process hosts several locations,
// loads one module instance per location, and broadcasts every bus event to
// every subscription. Process-level coordination (the command socket, the
// session→directory map, caches, dedupe) therefore lives on globalThis rather
// than in module scope.

const V2_HEARTBEAT_INTERVAL_MS = 30000;
const V2_HEARTBEAT_MIN_GAP_MS = 30000;
const V2_SEEN_EVENT_TTL_MS = 5 * 60 * 1000;
const V2_SEEN_EVENT_MAX = 4000;
const V2_REGISTRY_KEY = "__nookOpencodeV2Registry__";

const V2_TOOL_ALIASES = { shell: "bash", subagent: "task" };

/// 2.x tool name → 1.x tool name. Missing names fall back to "tool".
function normalizeToolName(name) {
  if (typeof name !== "string" || name.length === 0) return "tool";
  return V2_TOOL_ALIASES[name] ?? name;
}

function v2Registry() {
  if (!globalThis[V2_REGISTRY_KEY]) {
    globalThis[V2_REGISTRY_KEY] = {
      contexts: new Map(),           // directory -> ctx (latest setup for that dir)
      sessionDir: new Map(),         // sessionID -> directory
      activeSessions: new Set(),     // sessionID with a live execution
      lastBusyAt: new Map(),         // sessionID -> ms of last session.status busy
      capabilitiesSent: new Set(),   // sessionID
      nookSocketIno: undefined,      // inode of /tmp/nook.sock when last seen
      toolInputs: new Map(),         // `${sessionID}:${toolID}` -> {name, inputText}
      formFields: new Map(),         // formID -> fields[]
      permissionSessions: new Map(), // requestID -> sessionID
      heartbeats: new Map(),         // sessionID -> timer
      seenEventIds: new Map(),       // bus event id -> ms
      ignoredLogged: new Set(),      // event types already debug-logged once
      commandServer: null,
    };
  }
  return globalThis[V2_REGISTRY_KEY];
}

function v2Common(sessionId, cwd) {
  return { sessionID: sessionId, cwd, pid: INSTANCE_PID };
}

/// True when both paths refer to the same directory (macOS `/tmp` vs
/// `/private/tmp` aliases resolve via realpath).
function v2SameDir(a, b) {
  if (!a || !b) return false;
  if (a === b) return true;
  try {
    return fs.realpathSync(a) === fs.realpathSync(b);
  } catch {
    return false;
  }
}

/// Split a 2.x bus event into { type, payload, data }.
///
/// The subscribe stream has carried both an envelope with `properties` and a
/// flat `{ type, location, data }` shape across 2.x releases — accept both.
function v2EventParts(ev) {
  const type = (typeof ev?.type === "string" && ev.type) || ev?.payload?.type || "";
  const payload = ev && typeof ev.properties === "object" && ev.properties !== null
    ? ev.properties
    : ev && typeof ev.payload === "object" && ev.payload !== null
      ? ev.payload
      : ev && typeof ev === "object"
        ? ev
        : {};
  const data = payload && typeof payload.data === "object" && payload.data !== null ? payload.data : {};
  return { type, payload, data };
}

function v2PruneSeen(reg, now) {
  if (reg.seenEventIds.size <= V2_SEEN_EVENT_MAX) {
    for (const [id, ts] of reg.seenEventIds) {
      if (now - ts > V2_SEEN_EVENT_TTL_MS) reg.seenEventIds.delete(id);
      else break;
    }
  } else {
    for (const [id, ts] of reg.seenEventIds) {
      if (reg.seenEventIds.size <= V2_SEEN_EVENT_MAX) break;
      if (now - ts > V2_SEEN_EVENT_TTL_MS || reg.seenEventIds.size > V2_SEEN_EVENT_MAX) {
        reg.seenEventIds.delete(id);
      }
    }
  }
}

/// Forget every capability declaration when Nook itself restarts.
///
/// Nook unlinks and rebinds /tmp/nook.sock on launch, so the socket inode
/// changes across a restart while our process keeps running. Without this the
/// process-lifetime `capabilitiesSent` flag would leave re-registered sessions
/// on the 1.x path (input disabled for commandSocketOnly sessions).
function v2ForgetCapabilitiesIfNookRestarted() {
  const reg = v2Registry();
  try {
    const ino = fs.statSync(SOCKET_PATH).ino;
    if (reg.nookSocketIno === undefined) {
      reg.nookSocketIno = ino;
    } else if (reg.nookSocketIno !== ino) {
      reg.nookSocketIno = ino;
      reg.capabilitiesSent.clear();
    }
  } catch {
    // Socket missing: Nook is down. Keep the state and let send() fail, so the
    // next successful delivery re-announces.
  }
}

/// Send synthesized 1.x/compat payloads for a 2.x session.
///
/// The first compatible event of a session is always preceded by
/// `opencode.capabilities` in the same sequential send chain (§4.1). The
/// declaration is only recorded once the socket accepted it, so a failed
/// delivery is retried on the next event instead of being lost.
async function emitV2(ctx, sessionId, cwd, items) {
  if (!sessionId || !Array.isArray(items) || items.length === 0) return;
  const reg = v2Registry();
  if (cwd) reg.sessionDir.set(sessionId, cwd);
  v2ForgetCapabilitiesIfNookRestarted();
  if (!reg.capabilitiesSent.has(sessionId)) {
    const formReply = typeof ctx?.session?.form?.reply === "function";
    const delivered = await send({
      origin: "opencode",
      type: "opencode.capabilities",
      properties: {
        sessionID: sessionId,
        cwd,
        pid: INSTANCE_PID,
        protocol: 2,
        commandSocketOnly: true,
        formReply,
      },
    });
    if (delivered) reg.capabilitiesSent.add(sessionId);
  }
  for (const item of items) {
    await send({ origin: "opencode", type: item.type, properties: item.properties });
  }
}

async function v2SendBusy(ctx, sessionId, cwd) {
  const reg = v2Registry();
  reg.lastBusyAt.set(sessionId, Date.now());
  await emitV2(ctx, sessionId, cwd, [
    { type: "session.status", properties: { ...v2Common(sessionId, cwd), status: { type: "busy" } } },
  ]);
}

/// Refresh liveness at most once per heartbeat gap.
async function v2MaybeHeartbeat(ctx, sessionId, cwd) {
  const reg = v2Registry();
  const last = reg.lastBusyAt.get(sessionId) ?? 0;
  if (Date.now() - last < V2_HEARTBEAT_MIN_GAP_MS) return;
  await v2SendBusy(ctx, sessionId, cwd);
}

function v2StopHeartbeat(reg, sessionId) {
  const timer = reg.heartbeats.get(sessionId);
  if (timer) {
    clearInterval(timer);
    reg.heartbeats.delete(sessionId);
  }
}

/// 30s busy heartbeat for long retry / compaction windows, so the 90s quiet
/// expiry in SessionStore never reaps a live turn.
function v2StartHeartbeat(ctx, sessionId, cwd, stopAtMs) {
  const reg = v2Registry();
  v2StopHeartbeat(reg, sessionId);
  const timer = setInterval(() => {
    if (stopAtMs && Date.now() >= stopAtMs) {
      v2StopHeartbeat(reg, sessionId);
      return;
    }
    v2SendBusy(ctx, sessionId, cwd).catch(() => {});
  }, V2_HEARTBEAT_INTERVAL_MS);
  if (typeof timer.unref === "function") timer.unref();
  reg.heartbeats.set(sessionId, timer);
}

function v2ForgetSession(reg, sessionId) {
  v2StopHeartbeat(reg, sessionId);
  reg.activeSessions.delete(sessionId);
  reg.sessionDir.delete(sessionId);
  reg.lastBusyAt.delete(sessionId);
  reg.capabilitiesSent.delete(sessionId);
  const prefix = `${sessionId}:`;
  for (const key of [...reg.toolInputs.keys()]) {
    if (key.startsWith(prefix)) reg.toolInputs.delete(key);
  }
}

/// The question tool only maps `string` / `multiselect` fields (§4.1.1).
function v2QuestionFields(fields) {
  if (!Array.isArray(fields)) return [];
  return fields.filter((f) => f && (f.type === "string" || f.type === "multiselect"));
}

function v2CachedInput(reg, sessionId, toolId) {
  const cached = reg.toolInputs.get(`${sessionId}:${toolId}`) ?? {};
  let input = {};
  if (typeof cached.inputText === "string" && cached.inputText.length > 0) {
    try {
      const parsed = JSON.parse(cached.inputText);
      if (parsed && typeof parsed === "object") input = parsed;
    } catch {
      logDebug(`v2 tool input JSON parse failed session=${sessionId} tool=${toolId}`);
    }
  }
  return { cached, input };
}

// ----------------------------------------------------------------------------
// Event translation (§4.1)
// ----------------------------------------------------------------------------

async function handle2xEvent(ctx, ev) {
  const reg = v2Registry();
  const { type, payload, data } = v2EventParts(ev);
  if (!type) return;

  const form = data.form && typeof data.form === "object" ? data.form : null;
  const sessionId = (typeof data.sessionID === "string" && data.sessionID)
    || (form && typeof form.sessionID === "string" && form.sessionID ? form.sessionID : null)
    || null;

  const eventDir = (payload?.location && payload.location.directory)
    || (data.location && data.location.directory)
    || (form && form.location && form.location.directory)
    || null;
  const ownDir = ctx?.location?.directory ?? null;
  const sessionDir = sessionId ? (reg.sessionDir.get(sessionId) ?? null) : null;
  const targetDir = eventDir ?? sessionDir;

  // Cross-location broadcast: every subscription in the shared service sees
  // every event, but only the instance owning the event's directory (or the
  // session's cached directory when the event header has no location)
  // translates it. This MUST run before the replay guard below: marking the
  // id seen from a non-owner subscription would make the real owner later
  // drop the event as a duplicate.
  if (ownDir && targetDir && !v2SameDir(ownDir, targetDir)) return;

  // Replay guard — a reconnect may replay events we already forwarded.
  // When ownership cannot be resolved (no location and session unseen), the
  // first subscription to see the event wins and forwards it once.
  const eventId = payload?.id ?? ev?.id ?? null;
  if (eventId) {
    const now = Date.now();
    v2PruneSeen(reg, now);
    if (reg.seenEventIds.has(eventId)) {
      logDebug(`v2 skip duplicate event id=${eventId} type=${type}`);
      return;
    }
    reg.seenEventIds.set(eventId, now);
  }

  const cwd = targetDir ?? ownDir ?? process.cwd();
  if (sessionId && cwd) reg.sessionDir.set(sessionId, cwd);

  const common = () => v2Common(sessionId, cwd);
  const emit = (items) => emitV2(ctx, sessionId, cwd, items);

  switch (type) {
    case "session.created": {
      if (!sessionId) return;
      const info = { directory: eventDir ?? cwd };
      if (data.parentID) info.parentID = data.parentID;
      if (data.title) info.title = data.title;
      await emit([{ type: "session.created", properties: { ...common(), info } }]);
      return;
    }

    case "session.renamed": {
      if (!sessionId) return;
      await emit([{
        type: "session.updated",
        properties: { ...common(), info: { directory: eventDir ?? cwd, title: data.title ?? "" } },
      }]);
      return;
    }

    case "session.inbox.enqueued": {
      if (!sessionId) return;
      const item = data.item;
      if (!item || item.type !== "user") return;
      const inboxId = data.inboxID;
      if (!inboxId) return;
      const text = item.payload?.text ?? "";
      const items = [
        { type: "message.updated", properties: { ...common(), info: { id: inboxId, role: "user" } } },
        { type: "message.part.updated", properties: { ...common(), part: { type: "text", messageID: inboxId, text } } },
      ];
      const files = Array.isArray(item.payload?.files) ? item.payload.files : [];
      for (const f of files) {
        if (f && typeof f.mime === "string" && f.mime.startsWith("image/") && typeof f.data === "string") {
          items.push({
            type: "message.part.updated",
            properties: {
              ...common(),
              part: { type: "file", url: `data:${f.mime};base64,${f.data}`, messageID: inboxId },
            },
          });
        } else {
          logDebug(`v2 attachment skipped (not an image data URI) session=${sessionId} mime=${f?.mime ?? "?"} name=${f?.name ?? "?"}`);
        }
      }
      await emit(items);
      return;
    }

    case "session.execution.started": {
      if (!sessionId) return;
      reg.activeSessions.add(sessionId);
      v2StopHeartbeat(reg, sessionId);
      await v2SendBusy(ctx, sessionId, cwd);
      return;
    }

    case "session.step.started":
    case "session.step.first-token":
    case "session.step.streamed": {
      // Liveness only — synthesizing a step-start part would make the adapter
      // emit duplicate processingStarted events.
      if (!sessionId) return;
      await v2MaybeHeartbeat(ctx, sessionId, cwd);
      return;
    }

    case "session.retry.scheduled": {
      if (!sessionId) return;
      const attempt = typeof data.attempt === "number" ? data.attempt : 0;
      await emit([{ type: "session.status", properties: { ...common(), status: { type: "retry", attempt } } }]);
      reg.lastBusyAt.set(sessionId, Date.now());
      const stopAt = typeof data.at === "number" ? data.at : undefined;
      v2StartHeartbeat(ctx, sessionId, cwd, stopAt);
      return;
    }

    case "session.compaction.started": {
      if (!sessionId) return;
      await v2SendBusy(ctx, sessionId, cwd);
      v2StartHeartbeat(ctx, sessionId, cwd);
      return;
    }

    case "session.compaction.ended":
    case "session.compaction.failed": {
      if (!sessionId) return;
      v2StopHeartbeat(reg, sessionId);
      if (type === "session.compaction.failed") {
        logDebug(`v2 compaction failed session=${sessionId} error=${JSON.stringify(data.error ?? {})}`);
      }
      await v2SendBusy(ctx, sessionId, cwd);
      return;
    }

    case "session.step.ended": {
      if (!sessionId) return;
      const messageId = data.assistantMessageID;
      if (!messageId) return;
      await emit([{
        type: "message.updated",
        properties: {
          ...common(),
          messageID: messageId,
          // finish=stop is the only value that flushes the adapter's text /
          // reasoning buffers; the adapter itself filters on it.
          info: { id: messageId, role: "assistant", finish: data.finish ?? "" },
        },
      }]);
      return;
    }

    case "session.text.started":
    case "session.text.ended": {
      if (!sessionId) return;
      const messageId = data.assistantMessageID;
      if (!messageId) return;
      const part = { type: "text", messageID: messageId, text: typeof data.text === "string" ? data.text : "" };
      if (typeof data.ordinal === "number") part.index = data.ordinal;
      await emit([{ type: "message.part.updated", properties: { ...common(), part } }]);
      return;
    }

    case "session.text.delta": {
      if (!sessionId) return;
      const messageId = data.assistantMessageID;
      const delta = typeof data.delta === "string" ? data.delta : "";
      if (!messageId || !delta) return;
      await emit([{
        type: "message.part.delta",
        properties: { ...common(), messageID: messageId, field: "text", delta },
      }]);
      return;
    }

    case "session.reasoning.started":
    case "session.reasoning.ended": {
      if (!sessionId) return;
      const messageId = data.assistantMessageID;
      if (!messageId) return;
      const part = { type: "reasoning", messageID: messageId, text: typeof data.text === "string" ? data.text : "" };
      if (typeof data.ordinal === "number") part.index = data.ordinal;
      await emit([{ type: "message.part.updated", properties: { ...common(), part } }]);
      return;
    }

    case "session.reasoning.delta": {
      if (!sessionId) return;
      const messageId = data.assistantMessageID;
      const delta = typeof data.delta === "string" ? data.delta : "";
      if (!messageId || !delta) return;
      await emit([{
        type: "message.part.delta",
        properties: { ...common(), messageID: messageId, field: "reasoning", delta },
      }]);
      return;
    }

    case "session.tool.input.started":
    case "session.tool.input.delta":
    case "session.tool.input.ended": {
      if (!sessionId || !data.id) return;
      const key = `${sessionId}:${data.id}`;
      const existing = reg.toolInputs.get(key) ?? {};
      const next = { ...existing };
      if (type === "session.tool.input.started") {
        if (typeof data.name === "string" && data.name) next.name = data.name;
      } else if (type === "session.tool.input.delta") {
        const piece = typeof data.delta === "string" ? data.delta : (typeof data.text === "string" ? data.text : "");
        next.inputText = (existing.inputText ?? "") + piece;
      } else if (typeof data.text === "string") {
        next.inputText = data.text;
      }
      reg.toolInputs.set(key, next);
      await v2MaybeHeartbeat(ctx, sessionId, cwd);
      return;
    }

    case "session.tool.called": {
      if (!sessionId || !data.id) return;
      const { cached, input: cachedInput } = v2CachedInput(reg, sessionId, data.id);
      const toolName = normalizeToolName(cached.name);
      let input = data.input;
      if (!input || typeof input !== "object") input = cachedInput;
      const part = {
        type: "tool",
        messageID: data.assistantMessageID,
        callID: data.id,
        tool: toolName,
        state: { status: "running", input: input && typeof input === "object" ? input : {} },
      };
      await emit([{ type: "message.part.updated", properties: { ...common(), part } }]);
      return;
    }

    case "session.tool.success": {
      if (!sessionId || !data.id) return;
      const { cached, input } = v2CachedInput(reg, sessionId, data.id);
      const toolName = normalizeToolName(cached.name);
      const pieces = [];
      const content = Array.isArray(data.content) ? data.content : [];
      for (const c of content) {
        if (!c) continue;
        if (c.type === "text" && typeof c.text === "string") {
          pieces.push(c.text);
        } else if (c.type === "file") {
          const label = [c.name, c.url, c.path].find((v) => typeof v === "string" && v.length > 0);
          if (label) pieces.push(label);
          else logDebug(`v2 tool success file content skipped session=${sessionId} callID=${data.id}`);
        } else {
          logDebug(`v2 tool success content skipped type=${c.type ?? "?"} session=${sessionId} callID=${data.id}`);
        }
      }
      const part = {
        type: "tool",
        messageID: data.assistantMessageID,
        callID: data.id,
        tool: toolName,
        state: {
          status: "completed",
          input,
          output: pieces.join("\n"),
          ...(data.metadata && typeof data.metadata === "object" ? { metadata: data.metadata } : {}),
        },
      };
      reg.toolInputs.delete(`${sessionId}:${data.id}`);
      await emit([{ type: "message.part.updated", properties: { ...common(), part } }]);
      return;
    }

    case "session.tool.failed": {
      if (!sessionId || !data.id) return;
      const { cached, input } = v2CachedInput(reg, sessionId, data.id);
      const toolName = normalizeToolName(cached.name);
      const err = data.error && typeof data.error === "object" ? data.error : {};
      const message = typeof err.message === "string"
        ? err.message
        : (typeof data.error === "string" ? data.error : "tool failed");
      if (err.type) {
        logDebug(`v2 tool.failed session=${sessionId} callID=${data.id} type=${err.type}`);
      }
      const part = {
        type: "tool",
        messageID: data.assistantMessageID,
        callID: data.id,
        tool: toolName,
        state: { status: "error", input, error: message },
      };
      reg.toolInputs.delete(`${sessionId}:${data.id}`);
      await emit([{ type: "message.part.updated", properties: { ...common(), part } }]);
      return;
    }

    case "session.tool.progress":
    case "session.tool.durable":
    case "session.compaction.delta":
    case "session.shell.created":
    case "session.shell.exited": {
      // Liveness only — never touch chat items.
      if (!sessionId) return;
      await v2MaybeHeartbeat(ctx, sessionId, cwd);
      return;
    }

    case "session.step.failed": {
      // A failed step does not end the session — it may be retried or
      // superseded by a later execution terminal event.
      if (!sessionId) return;
      logDebug(`v2 step.failed session=${sessionId} error=${JSON.stringify(data.error ?? {})}`);
      await v2SendBusy(ctx, sessionId, cwd);
      return;
    }

    case "permission.asked": {
      if (!sessionId) return;
      const requestId = data.id;
      if (!requestId) return;
      const action = typeof data.action === "string" ? data.action : "";
      const resources = Array.isArray(data.resources) ? data.resources : [];
      const metadata = data.metadata && typeof data.metadata === "object"
        ? data.metadata
        : (action === "shell" ? { command: resources[0] ?? "" } : {});
      const props = {
        ...common(),
        id: requestId,
        permission: normalizeToolName(action),
        patterns: resources,
        always: Array.isArray(data.save) ? data.save : [],
        metadata,
      };
      if (data.source && data.source.id) props.tool = { callID: data.source.id };
      reg.permissionSessions.set(requestId, sessionId);
      await emit([{ type: "permission.asked", properties: props }]);
      return;
    }

    case "permission.replied": {
      if (!sessionId) return;
      const requestId = data.requestID ?? data.requestId;
      const reply = data.reply;
      if (!requestId || !reply) return;
      reg.permissionSessions.delete(requestId);
      await emit([{ type: "permission.replied", properties: { ...common(), requestID: requestId, reply } }]);
      return;
    }

    case "form.created": {
      if (!sessionId || !form) return;
      const kind = form.metadata?.kind;
      if (kind !== "question") {
        logDebug(`v2 form.created ignored kind=${kind ?? "-"} session=${sessionId}`);
        return;
      }
      const formId = form.id;
      const fields = Array.isArray(form.fields) ? form.fields : [];
      if (!formId) return;
      reg.formFields.set(formId, fields);
      const questions = v2QuestionFields(fields).map((f) => ({
        question: f.description || f.title || f.key || "",
        header: f.title ?? "",
        multiple: f.type === "multiselect",
        custom: f.custom === true,
        options: (Array.isArray(f.options) ? f.options : []).map((o) => ({
          label: o.label ?? o.value ?? "",
          description: o.description ?? "",
        })),
      }));
      if (questions.length === 0) {
        logDebug(`v2 form.created no renderable question fields session=${sessionId} form=${formId}`);
        return;
      }
      await emit([{
        type: "question.asked",
        properties: {
          ...common(),
          id: formId,
          tool: {
            messageID: form.metadata?.tool?.messageID ?? "",
            callID: form.metadata?.tool?.id ?? "",
          },
          questions,
        },
      }]);
      return;
    }

    case "form.replied": {
      if (!sessionId) return;
      if (data.id) reg.formFields.delete(data.id);
      await emit([{ type: "question.replied", properties: { ...common(), id: data.id ?? "" } }]);
      return;
    }

    case "form.cancelled": {
      if (!sessionId) return;
      if (data.id) reg.formFields.delete(data.id);
      await emit([{ type: "question.rejected", properties: { ...common(), id: data.id ?? "" } }]);
      return;
    }

    case "session.execution.succeeded": {
      if (!sessionId) return;
      reg.activeSessions.delete(sessionId);
      v2StopHeartbeat(reg, sessionId);
      // Keep the 1.x dual end signal; the store's wasActive latch dedupes.
      await emit([
        { type: "session.status", properties: { ...common(), status: { type: "idle" } } },
        { type: "session.idle", properties: common() },
      ]);
      return;
    }

    case "session.execution.failed": {
      if (!sessionId) return;
      reg.activeSessions.delete(sessionId);
      v2StopHeartbeat(reg, sessionId);
      const error = data.error && typeof data.error === "object" ? data.error : {};
      await emit([{ type: "opencode.execution.failed", properties: { ...common(), error } }]);
      return;
    }

    case "session.execution.interrupted": {
      if (!sessionId) return;
      reg.activeSessions.delete(sessionId);
      v2StopHeartbeat(reg, sessionId);
      const reason = typeof data.reason === "string" && data.reason ? data.reason : "user";
      await emit([{ type: "opencode.execution.interrupted", properties: { ...common(), reason } }]);
      return;
    }

    case "session.deleted": {
      if (!sessionId) return;
      v2StopHeartbeat(reg, sessionId);
      const wasActive = reg.activeSessions.delete(sessionId);
      const items = [];
      if (wasActive) {
        items.push({ type: "opencode.execution.interrupted", properties: { ...common(), reason: "shutdown" } });
      }
      items.push({ type: "opencode.sessionRemoved", properties: { ...common(), reason: "deleted" } });
      await emit(items);
      v2ForgetSession(reg, sessionId);
      return;
    }

    case "location.shutdown": {
      // Decision B: never emit sessionRemoved here. Every known session for
      // this cwd gets interrupted{reason:"shutdown"}; the store interrupts an
      // active turn and moves the session to the disconnected phase, keeping
      // the row and its history. Other locations in a shared service stay put.
      const dir = eventDir ?? cwd;
      const known = [];
      for (const [sid, d] of reg.sessionDir.entries()) {
        if (v2SameDir(d, dir)) known.push(sid);
      }
      logDebug(`v2 location.shutdown dir=${dir} sessions=${known.length}`);
      for (const sid of known) {
        v2StopHeartbeat(reg, sid);
        reg.activeSessions.delete(sid);
        await emitV2(ctx, sid, dir, [
          { type: "opencode.execution.interrupted", properties: { ...v2Common(sid, dir), reason: "shutdown" } },
        ]);
        // Drop the per-session caches: a daemon restart will re-declare the
        // session (and its capabilities) on the next compatible event, and a
        // later shutdown must not re-interrupt sessions that are already gone.
        v2ForgetSession(reg, sid);
      }
      return;
    }

    default: {
      if (!reg.ignoredLogged.has(type)) {
        reg.ignoredLogged.add(type);
        logDebug(`v2 event ignored type=${type}`);
      }
      return;
    }
  }
}

// ----------------------------------------------------------------------------
// Command socket (2.x) — process-level, routed by directory + sessionID
// ----------------------------------------------------------------------------

function v2EnsureCommandServer(reg) {
  if (reg.commandServer) return;
  try { fs.unlinkSync(COMMAND_SOCKET_PATH); } catch {}

  const server = net.createServer((socket) => {
    let buffer = "";
    socket.on("data", (chunk) => { buffer += chunk.toString(); });
    socket.on("end", () => { handleV2Command(buffer, reg).catch((err) => logDebug(`v2 handleCommand error: ${err?.message || err}`)); });
    socket.on("error", () => {});
  });
  server.on("error", (err) => logDebug(`v2 command server error: ${err.message}`));
  server.listen(COMMAND_SOCKET_PATH, () => {
    logDebug(`v2 command server listening on ${COMMAND_SOCKET_PATH}`);
  });
  reg.commandServer = server;
  process.once("exit", () => {
    try { fs.unlinkSync(COMMAND_SOCKET_PATH); } catch {}
  });
}

/// Resolve the ctx that owns a command: explicit directory first, then the
/// session→directory map, then (only when unambiguous) the single context.
/// macOS `/tmp` vs `/private/tmp` aliases are matched via realpath.
function v2PickCtx(reg, directory, sessionId) {
  let dir = directory || null;
  if (!dir && sessionId) dir = reg.sessionDir.get(sessionId) ?? null;
  if (dir) {
    if (reg.contexts.has(dir)) return reg.contexts.get(dir);
    let real = null;
    try { real = fs.realpathSync(dir); } catch {}
    if (real) {
      for (const [d, c] of reg.contexts.entries()) {
        if (d === real) return c;
        try { if (fs.realpathSync(d) === real) return c; } catch {}
      }
    }
  }
  if (reg.contexts.size === 1) return reg.contexts.values().next().value;
  return null;
}

async function handleV2Command(rawLine, reg) {
  let cmd;
  try {
    cmd = JSON.parse(rawLine);
  } catch (err) {
    logDebug(`v2 handleCommand parse error: ${err.message}`);
    return;
  }
  logDebug(`v2 handleCommand cmd=${JSON.stringify(cmd)}`);

  if (cmd.cmd === "permission.reply") {
    const requestId = cmd.requestId;
    const reply = cmd.reply; // "once" | "always" | "reject"
    if (!requestId || !reply) {
      logDebug("v2 permission.reply missing requestId or reply");
      return;
    }
    // Old Nook clients may omit sessionId: the cached (requestId → sessionID)
    // entry is allowed as a one-shot fallback; never guess a session.
    const sessionId = cmd.sessionId || reg.permissionSessions.get(requestId) || null;
    if (!sessionId) {
      logDebug(`v2 permission.reply FAILED: no sessionId for requestId=${requestId}`);
      return;
    }
    const ctx = v2PickCtx(reg, cmd.directory, sessionId);
    if (!ctx || typeof ctx.permission?.reply !== "function") {
      logDebug(`v2 permission.reply FAILED: ctx.permission.reply unavailable session=${sessionId}`);
      return;
    }
    try {
      const args = { sessionID: sessionId, requestID: requestId, decision: reply };
      if (cmd.message) args.message = cmd.message;
      await ctx.permission.reply(args);
      logDebug(`v2 permission.reply OK requestId=${requestId} decision=${reply}`);
    } catch (err) {
      logDebug(`v2 permission.reply FAILED: ${err.message}\n${err.stack || ""}`);
    }
    return;
  }

  if (cmd.cmd === "question.reply") {
    const requestId = cmd.requestId; // 2.x formID
    const sessionId = cmd.sessionId;
    const answers = cmd.answers; // string[][] — one array per question
    if (!requestId || !sessionId || !answers) {
      logDebug("v2 question.reply missing requestId, sessionId, or answers");
      return;
    }
    const ctx = v2PickCtx(reg, cmd.directory, sessionId);
    if (!ctx || typeof ctx.session?.form?.reply !== "function") {
      logDebug(`v2 question.reply FAILED: ctx.session.form.reply unavailable session=${sessionId}`);
      return;
    }
    const fields = v2QuestionFields(reg.formFields.get(requestId) ?? []);
    const answer = {};
    for (let i = 0; i < fields.length; i++) {
      const field = fields[i];
      const raw = Array.isArray(answers[i]) ? answers[i] : [];
      const selected = raw.filter((v) => typeof v === "string" && v.length > 0);
      if (selected.length === 0) {
        // required/optional semantics are inferred (unobserved in 2.5.1):
        // an explicitly required field must not be left out; otherwise the
        // field key is omitted — never send "" as a stand-in answer.
        if (field.required === true) {
          logDebug(`v2 question.reply rejected: required field missing key=${field.key}`);
          return;
        }
        continue;
      }
      const options = Array.isArray(field.options) ? field.options : [];
      const mapped = [];
      for (const value of selected) {
        if (options.length > 0) {
          const hit = options.find((o) => o && (o.label === value || o.value === value));
          if (hit) {
            mapped.push(hit.value ?? hit.label ?? value);
            continue;
          }
          if (field.custom === true) {
            mapped.push(value);
            continue;
          }
          logDebug(`v2 question.reply rejected: unmatched value key=${field.key} value=${value}`);
          return;
        }
        mapped.push(value);
      }
      answer[field.key] = field.type === "multiselect" ? mapped : mapped[0];
    }
    try {
      await ctx.session.form.reply({ sessionID: sessionId, formID: requestId, answer });
      logDebug(`v2 question.reply OK form=${requestId} keys=${Object.keys(answer).join(",")}`);
    } catch (err) {
      logDebug(`v2 question.reply FAILED: ${err.message}\n${err.stack || ""}`);
    }
    return;
  }

  if (cmd.cmd === "question.cancel") {
    const requestId = cmd.requestId;
    const sessionId = cmd.sessionId;
    if (!requestId || !sessionId) {
      logDebug("v2 question.cancel missing requestId or sessionId");
      return;
    }
    const ctx = v2PickCtx(reg, cmd.directory, sessionId);
    if (!ctx || typeof ctx.session?.form?.cancel !== "function") {
      logDebug(`v2 question.cancel FAILED: ctx.session.form.cancel unavailable session=${sessionId}`);
      return;
    }
    try {
      const args = { sessionID: sessionId, formID: requestId };
      if (cmd.message) args.message = cmd.message;
      await ctx.session.form.cancel(args);
      logDebug(`v2 question.cancel OK form=${requestId}`);
    } catch (err) {
      logDebug(`v2 question.cancel FAILED: ${err.message}\n${err.stack || ""}`);
    }
    return;
  }

  if (cmd.cmd === "session.prompt") {
    const sessionId = cmd.sessionId;
    const text = cmd.text;
    if (!sessionId || typeof text !== "string") {
      logDebug("v2 session.prompt missing sessionId or text");
      return;
    }
    const ctx = v2PickCtx(reg, cmd.directory, sessionId);
    if (!ctx || typeof ctx.session?.prompt !== "function") {
      logDebug(`v2 session.prompt FAILED: ctx.session.prompt unavailable session=${sessionId}`);
      return;
    }
    try {
      const args = { sessionID: sessionId, text };
      if (Array.isArray(cmd.files) && cmd.files.length > 0) args.files = cmd.files;
      if (cmd.delivery) args.delivery = cmd.delivery;
      await ctx.session.prompt(args);
      logDebug(`v2 session.prompt OK session=${sessionId} chars=${text.length}`);
    } catch (err) {
      logDebug(`v2 session.prompt FAILED: ${err.message}\n${err.stack || ""}`);
    }
    return;
  }

  logDebug(`v2 handleCommand unknown cmd=${cmd.cmd}`);
}

// ----------------------------------------------------------------------------
// 2.x plugin entry point: setup(ctx)
// ----------------------------------------------------------------------------

async function v2Setup(ctx) {
  const reg = v2Registry();
  const dir = ctx?.location?.directory ?? process.cwd();
  reg.contexts.set(dir, ctx);
  v2EnsureCommandServer(reg);
  logDebug(`nook plugin v${PLUGIN_VERSION} setup(2.x) dir=${dir} pid=${INSTANCE_PID}`);

  const controller = new AbortController();
  if (typeof ctx?.event?.subscribe !== "function") {
    logDebug("v2 setup: ctx.event.subscribe unavailable");
    return () => {};
  }

  (async () => {
    try {
      for await (const ev of ctx.event.subscribe({ signal: controller.signal })) {
        try {
          await handle2xEvent(ctx, ev);
        } catch (err) {
          logDebug(`v2 handle event error type=${ev?.type ?? "?"}: ${err?.message || err}\n${err?.stack || ""}`);
        }
      }
    } catch (err) {
      if (!controller.signal.aborted) {
        logDebug(`v2 subscribe ended: ${err?.message || err}`);
      }
    }
  })();

  return () => {
    controller.abort();
    if (reg.contexts.get(dir) === ctx) reg.contexts.delete(dir);
  };
}

// Dual-form default export: 1.x calls `server(input)`, 2.x calls `setup(ctx)`.
export default {
  id: "nook",
  setup: v2Setup,
  server: v1Server,
};
