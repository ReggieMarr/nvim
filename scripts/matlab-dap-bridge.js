#!/usr/bin/env node
// matlab-dap-bridge: makes MathWorks' matlab-language-server's MATLAB
// debugger reachable from any standard DAP client (nvim-dap here).
//
// matlab-language-server implements real DAP request/response/event
// handling internally, but only exposes it as custom LSP notifications
// (DebugAdaptorRequest/Response/Event) piggybacked on its own connection —
// there is no standalone DAP transport, and the only known consumer today
// is MathWorks' own VS Code extension acting as translator. This script is
// that translator for editors that aren't VS Code: it speaks real DAP
// framing on its own stdio (what nvim-dap expects from a `type = executable`
// adapter) and relays to/from a dedicated matlab-language-server instance
// that it spawns and owns.
//
// Deliberately a SEPARATE matlab-language-server/MATLAB engine instance
// from the one backing LSP completion/diagnostics for your buffers, not a
// second client multiplexed onto the same stdio pipe (that pipe already has
// exactly one owner: Neovim's own LSP client). This mirrors how matlab-shell
// already works in Emacs — a dedicated MATLAB process for interactive/debug
// work, distinct from whatever indexes your files.
//
// The wire protocol here (notification names, {debugRequest,tag} envelope,
// which DAP commands are no-ops vs. real) comes from reading MathWorks'
// own source (both matlab-language-server's src/debug/ and the VS Code
// extension's src/debug/), not from any published spec. It has no version
// contract and can silently break on a matlab-language-server update.
//
// Env vars:
//   MATLAB_ROOT       installPath passed to matlab-language-server (required)
//   MATLAB_LS_ENTRY   path to matlab-language-server's built out/index.js
//                     (default: ~/.local/share/matlab-language-server/out/index.js)

'use strict';
const { spawn } = require('child_process');
const path = require('path');
const os = require('os');

const MATLAB_ROOT = process.env.MATLAB_ROOT;
const LS_ENTRY = process.env.MATLAB_LS_ENTRY ||
  path.join(os.homedir(), '.local/share/matlab-language-server/out/index.js');

if (!MATLAB_ROOT) {
  process.stderr.write('matlab-dap-bridge: MATLAB_ROOT is not set\n');
  process.exit(1);
}

// ---- Generic Content-Length-framed JSON-RPC reader/writer -----------------
// Used identically for both the outer DAP transport (this process's own
// stdio, talking to nvim-dap) and the inner LSP transport (the spawned
// matlab-language-server's stdio).
function makeFramedIO(readable, writable, onMessage) {
  let buf = Buffer.alloc(0);
  readable.on('data', (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    while (true) {
      const headerEnd = buf.indexOf('\r\n\r\n');
      if (headerEnd === -1) return;
      const header = buf.slice(0, headerEnd).toString('utf8');
      const match = /Content-Length: (\d+)/i.exec(header);
      if (!match) { buf = buf.slice(headerEnd + 4); continue; }
      const len = parseInt(match[1], 10);
      const bodyStart = headerEnd + 4;
      if (buf.length < bodyStart + len) return;
      const body = buf.slice(bodyStart, bodyStart + len).toString('utf8');
      buf = buf.slice(bodyStart + len);
      let msg;
      try { msg = JSON.parse(body); } catch (e) {
        process.stderr.write('matlab-dap-bridge: failed to parse message: ' + e + '\n');
        continue;
      }
      onMessage(msg);
    }
  });
  return {
    send(obj) {
      const json = JSON.stringify(obj);
      writable.write(`Content-Length: ${Buffer.byteLength(json, 'utf8')}\r\n\r\n${json}`);
    }
  };
}

// ---- Inner connection: our own private matlab-language-server -------------
const lsChild = spawn('node', [LS_ENTRY, '--stdio'], { stdio: ['pipe', 'pipe', 'pipe'] });
lsChild.stderr.on('data', (d) => process.stderr.write('[matlab-language-server] ' + d));
// A DAP client's `options.env` (nvim-dap included) can replace rather than
// merge this process's environment, dropping PATH — spawn('node', ...)
// then can't resolve node at all. Without this handler that's an uncaught
// 'error' event and a silent, unexplained exit.
lsChild.on('error', (err) => {
  process.stderr.write(`matlab-dap-bridge: failed to spawn matlab-language-server: ${err.message}\n`);
  process.stderr.write('matlab-dap-bridge: is PATH present in this process\'s environment?\n');
  process.exit(1);
});
lsChild.on('exit', (code) => {
  process.stderr.write(`matlab-dap-bridge: matlab-language-server exited (${code})\n`);
  process.exit(code || 0);
});

let lsNextId = 1;
const lsPending = new Map();

const lsIO = makeFramedIO(lsChild.stdout, lsChild.stdin, (msg) => {
  if (msg.id !== undefined && lsPending.has(msg.id)) {
    lsPending.get(msg.id)(msg);
    lsPending.delete(msg.id);
    return;
  }
  if (msg.method && msg.id !== undefined) {
    // Server -> client request. Only the handful matlabls actually needs.
    let result = null;
    if (msg.method === 'workspace/workspaceFolders') {
      result = [{ uri: `file://${process.cwd()}`, name: path.basename(process.cwd()) }];
    } else if (msg.method === 'workspace/configuration') {
      result = (msg.params.items || []).map(() => matlabSettings());
    }
    lsIO.send({ jsonrpc: '2.0', id: msg.id, result });
    return;
  }
  if (msg.method === 'DebugAdaptorResponse') {
    const { debugResponse, tag } = msg.params;
    if (process.env.MATLAB_DAP_BRIDGE_DEBUG) process.stderr.write('[debugResponse] ' + JSON.stringify(msg.params) + '\n');
    if (tag === SESSION_TAG) sendToClient(debugResponse);
  } else if (msg.method === 'DebugAdaptorEvent') {
    if (process.env.MATLAB_DAP_BRIDGE_DEBUG) process.stderr.write('[debugEvent] ' + JSON.stringify(msg.params) + '\n');
    sendToClient(msg.params.debugEvent);
  } else if (msg.method === 'mvmStateChange') {
    if (msg.params && msg.params.state === 'connected') markMvmConnected();
  } else if (msg.method === 'window/logMessage' && process.env.MATLAB_DAP_BRIDGE_DEBUG) {
    process.stderr.write('[matlabls] ' + JSON.stringify(msg.params) + '\n');
  }
  // MVMText/mvmPromptChange/telemetry/etc: not surfaced to the DAP client.
  // A future iteration could relay MVMText as DAP 'output' events to give
  // nvim-dap's console/REPL panel real command-window text.
});

function lsRequest(method, params) {
  const id = lsNextId++;
  return new Promise((resolve) => {
    lsPending.set(id, resolve);
    lsIO.send({ jsonrpc: '2.0', id, method, params });
  });
}
function lsNotify(method, params) {
  lsIO.send({ jsonrpc: '2.0', method, params });
}

function matlabSettings() {
  return {
    installPath: MATLAB_ROOT,
    matlabConnectionTiming: 'onStart',
    indexWorkspace: false,
    telemetry: false
  };
}

const SESSION_TAG = process.pid;

// matlabConnectionTiming: 'onStart' kicks off MATLAB launch asynchronously
// (10-15s typical) — matlab-language-server does not itself guard against
// an evalRequest arriving before the MVM finishes connecting, it throws an
// unhandled rejection and dies. Anything that needs the MVM (the launch
// handler's evalRequest) must wait on this first.
let mvmConnected = false;
let resolveMvmConnected;
const mvmConnectedPromise = new Promise((resolve) => { resolveMvmConnected = resolve; });
function markMvmConnected() {
  mvmConnected = true;
  resolveMvmConnected();
}
function waitForMvmConnected() {
  return mvmConnected ? Promise.resolve() : mvmConnectedPromise;
}

async function initLanguageServer() {
  await lsRequest('initialize', {
    processId: process.pid,
    rootUri: `file://${process.cwd()}`,
    capabilities: {},
    initializationOptions: {}
  });
  lsNotify('workspace/didChangeConfiguration', { settings: { MATLAB: matlabSettings() } });
  lsNotify('initialized', {});
}

// ---- Outer connection: us, acting as a DAP server for nvim-dap ------------
const clientIO = makeFramedIO(process.stdin, process.stdout, (request) => {
  handleClientRequest(request).catch((e) => {
    process.stderr.write('matlab-dap-bridge: error handling ' + request.command + ': ' + e.stack + '\n');
  });
});

function sendToClient(msg) {
  clientIO.send(msg);
}

let dapSeq = 1;
async function forwardToDebugAdaptor(request) {
  // Every real (non-"initialize") command ends up calling into the MVM
  // somewhere — even setBreakpoints canonicalizes the path via an MVM
  // feval. matlab-language-server doesn't guard against the MVM not being
  // connected yet (matlabConnectionTiming: 'onStart' launches it
  // asynchronously, ~10-15s) — it just rejects/dies. Everything but the
  // DAP-session "initialize" itself must wait.
  if (request.command !== 'initialize' && request.command !== 'disconnect' && request.command !== 'terminate') {
    await waitForMvmConnected();
  }
  lsNotify('DebugAdaptorRequest', {
    debugRequest: request,
    tag: SESSION_TAG
  });
}

async function handleClientRequest(request) {
  if (request.command === 'launch' || request.command === 'attach') {
    // matlab-language-server's own "launch"/"attach" handling is a no-op
    // (see MatlabDebugAdaptor.ts's handleRequest switch) — the thing that
    // actually makes a breakpoint fire is running code through the MVM.
    // That's this bridge's job, not the debug-adaptor tunnel's.
    await forwardToDebugAdaptor(request);
    const program = (request.arguments || {}).program;
    sendToClient({
      seq: dapSeq++, type: 'response', request_seq: request.seq,
      success: true, command: request.command
    });
    if (program) {
      const base = path.basename(program).replace(/\.m$/, '');
      lsNotify('evalRequest', {
        requestId: 'launch-' + SESSION_TAG,
        command: `run('${program}')`,
        isUserEval: true
      });
      process.stderr.write(`matlab-dap-bridge: running ${base} via evalRequest\n`);
    }
    return;
  }

  if (request.command === 'disconnect' || request.command === 'terminate') {
    forwardToDebugAdaptor(request);
    sendToClient({
      seq: dapSeq++, type: 'response', request_seq: request.seq,
      success: true, command: request.command
    });
    setTimeout(() => { lsChild.kill(); process.exit(0); }, 200);
    return;
  }

  // Everything else (initialize, setBreakpoints, continue, next, stepIn,
  // stepOut, stackTrace, scopes, variables, evaluate, threads, source,
  // configurationDone, pause, ...) is real, handled server-side, and just
  // needs relaying through the DebugAdaptorRequest/Response tunnel.
  await forwardToDebugAdaptor(request);
}

(async () => {
  await initLanguageServer();
  process.stderr.write('matlab-dap-bridge: ready\n');
})().catch((e) => {
  process.stderr.write('matlab-dap-bridge: failed to initialize matlab-language-server: ' + e.stack + '\n');
  process.exit(1);
});
