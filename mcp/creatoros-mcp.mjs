#!/usr/bin/env node
// Two eras side by side: `initialize` (2025-06-18, 2025-11-25) answers as before, and any request carrying
// 2026-07-28 `_meta` (or `server/discover`) is served statelessly. Both run the same `creatoros` CLI command table.
import { spawnSync, execFile } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { basename, resolve, dirname } from 'node:path';
import { createInterface } from 'node:readline';

const here = fileURLToPath(import.meta.url);
const name = basename(here).replace('-mcp.mjs', '');
const bundled = resolve(dirname(here), '../../MacOS', name);
const cli = process.env.MCP_CLI || (existsSync(bundled) ? bundled : name);
const manifest = spawnSync(cli, ['mcp-manifest', 'annotations'], { encoding: 'utf8', timeout: 10000, maxBuffer: 4 * 1024 * 1024 });
if (manifest.status !== 0) { console.error('Cannot load CLI command table:', manifest.error?.message || manifest.stderr); process.exit(1); }
let tools, hints = {}, appVersion = 'development';
try { const parsed = JSON.parse(manifest.stdout); tools = parsed.tools; hints = parsed.annotations || {}; appVersion = parsed.version || appVersion; if (!Array.isArray(tools)) throw new Error('Missing tools'); }
catch (error) { console.error(error.message); process.exit(1); }
const MODERN = '2026-07-28', META = 'io.modelcontextprotocol/';
const serverInfo = { name, version: appVersion };
const instructions = 'CreatorOS keeps a creator\'s video projects (Long, Short, Podcast, Livestream) and their pipeline stages. Every tool runs the creatoros command of the same name against the running app, which starts invisibly if closed. Name a project by number, exact folder name or id, adding format when a number is ambiguous. Use dryRun first on create, rename, remove and moves, and pass a requestId on creates so a retry returns the first result instead of acting twice. Tools marked destructive can delete or discard data; socials_disconnect, socials_revoke, socials_clear_local, socials_delete_all and project_workspace_bin also need confirm: true, which only the person may decide. busy or form_in_use means another writer holds the app: wait and retry. A long job started with a requestId (project_create, project_rename, project_register, idea_create_workspace, template_import, compat_check) can be stopped with app_cancel and that requestId. Socials tools call the CreatorOS server; socials_clear_local first tries to revoke this Mac there. project_reveal, project_open_file and project_open_premiere hand the item to Finder, its default app or Premiere, which may load remote content, so they are marked open-world too. Starting the app headless makes no network calls.';
// Modern tools: the shipped objects plus title and the four behaviour hints from the same command table.
const modernTools = tools.map(tool => {
  const { title, ...annotations } = hints[tool.name] || {};
  return { ...tool, ...(title ? { title } : {}), annotations };
});
const send = value => process.stdout.write(JSON.stringify(value) + '\n');
const flag = key => '--' + key.replace(/[A-Z]/g, c => '-' + c.toLowerCase());
const error = (id, code, message, data) => send({ jsonrpc: '2.0', id, error: { code, message, ...(data ? { data } : {}) } });
function fits(prop, value) {
  if (prop.type === 'array') return Array.isArray(value) && value.length <= (prop.maxItems ?? Infinity) && value.every(item => typeof item === 'string' && item.length >= 1 && new TextEncoder().encode(item).length <= (prop.items?.maxLength ?? Infinity));
  if (prop.type === 'object') return value !== null && typeof value === 'object' && !Array.isArray(value) && Object.values(value).every(item => typeof item === 'string');
  if (prop.type === 'integer') return Number.isSafeInteger(value) && value >= (prop.minimum ?? 0) && value <= (prop.maximum ?? Number.MAX_SAFE_INTEGER);
  if (prop.type === 'string') return typeof value === 'string' && new TextEncoder().encode(value).length <= (prop.maxLength ?? Infinity) && value.length >= (prop.minLength ?? 0);
  return prop.type === 'boolean' && typeof value === 'boolean';
}
/** What is wrong with these arguments, or '' when they match the tool's inputSchema. */
function problem(tool, args) {
  if (!args || typeof args !== 'object' || Array.isArray(args)) return 'arguments must be a JSON object';
  const schema = tool.inputSchema;
  const missing = (schema.required || []).find(key => !Object.hasOwn(args, key));
  if (missing !== undefined) return `missing required argument "${missing}"`;
  for (const [key, value] of Object.entries(args)) {
    // Own keys only: "toString" must be an unknown argument, not Object.prototype.toString.
    const prop = Object.hasOwn(schema.properties, key) ? schema.properties[key] : undefined;
    if (!prop) return `unknown argument "${key}"`;
    if (!fits(prop, value)) return `argument "${key}" must be ${prop.type === 'integer' ? `an integer from ${prop.minimum ?? 0}${prop.maximum !== undefined ? ' to ' + prop.maximum : ''}` : prop.type === 'array' ? 'an array of non-empty strings' : prop.type === 'object' ? 'an object of string values' : 'a valid ' + prop.type}`;
  }
  return '';
}
/** Runs the tool's CLI command; `done(failure, stdout, stderr)`. */
function run(tool, args, done) {
  // Route by the exact CLI words the manifest carries; tool names cannot tell `set-stage` from `set stage`.
  const argv = [...tool._meta.creatoros.words, '--json'];
  for (const [key, value] of Object.entries(args)) {
    if (value === false) { argv.push('--no-' + flag(key).slice(2)); continue; }
    // --flag=value keeps a value that itself starts with "--" from being read as a flag.
    argv.push(value === true ? flag(key) : flag(key) + '=' + (typeof value === 'object' ? JSON.stringify(value) : String(value)));
  }
  // The CLI waits at most 600 s for slow commands, so this deadline only catches a hung CLI.
  execFile(cli, argv, { encoding: 'utf8', timeout: 620000, maxBuffer: 4 * 1024 * 1024 }, done).stdin?.end();
}
const routed = tool => Array.isArray(tool?._meta?.creatoros?.words) && tool._meta.creatoros.words.length > 0;
const textOf = (failure, stdout, stderr) => stdout.trim() || stderr.trim() || failure?.message || '{}';

const metaOf = req => (req.params && typeof req.params === 'object' && req.params._meta && typeof req.params._meta === 'object' && !Array.isArray(req.params._meta)) ? req.params._meta : {};
// Either 2026-07-28 key makes a request modern, so a half-modern request is refused instead of running on the legacy path.
const isModern = req => req.method === 'server/discover' || Object.hasOwn(metaOf(req), META + 'protocolVersion') || Object.hasOwn(metaOf(req), META + 'clientCapabilities');

function modern(req) {
  const meta = metaOf(req);
  const fail = (code, message, data) => error(req.id, code, message, data);
  const reply = value => send({ jsonrpc: '2.0', id: req.id, result: { ...value, resultType: 'complete', _meta: { [META + 'serverInfo']: serverInfo } } });
  const version = meta[META + 'protocolVersion'];
  if (typeof version !== 'string') return fail(-32602, 'Missing _meta io.modelcontextprotocol/protocolVersion.');
  if (version !== MODERN) return fail(-32022, 'Unsupported protocol version', { requested: version, supported: [MODERN] });
  const capabilities = meta[META + 'clientCapabilities'];
  if (!capabilities || typeof capabilities !== 'object' || Array.isArray(capabilities)) return fail(-32602, 'Missing _meta io.modelcontextprotocol/clientCapabilities.');
  // The catalogue comes from the CLI this process started with; clients must not cache it past a restart or upgrade.
  const cache = { ttlMs: 0, cacheScope: 'private' };
  switch (req.method) {
    case 'server/discover': return reply({ ...cache, supportedVersions: [MODERN], capabilities: { tools: {} }, instructions });
    case 'tools/list': return reply({ ...cache, tools: modernTools });
    case 'tools/call': {
      const tool = tools.find(t => t.name === req.params?.name);
      if (!tool) return fail(-32602, `Unknown tool: ${req.params?.name}. Call tools/list for the available tools.`);
      // Only an absent key means no arguments; null, arrays and scalars are refused.
      const args = Object.hasOwn(req.params, 'arguments') ? req.params.arguments : {};
      if (!args || typeof args !== 'object' || Array.isArray(args)) return fail(-32602, 'Tool arguments must be a JSON object.');
      if (!routed(tool)) return reply({ content: [{ type: 'text', text: `${tool.name} has no CLI routing in this build.` }], isError: true });
      const wrong = problem(tool, args);
      if (wrong) return reply({ content: [{ type: 'text', text: `Invalid arguments for ${tool.name}: ${wrong}. Nothing was run; check its inputSchema in tools/list and call again.` }], isError: true });
      return run(tool, args, (failure, stdout, stderr) => {
        const text = textOf(failure, stdout, stderr);
        let parsed;
        try { parsed = JSON.parse(text); } catch { parsed = undefined; }
        reply({ content: [{ type: 'text', text }], ...(parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? { structuredContent: parsed } : {}), ...(failure ? { isError: true } : {}) });
      });
    }
    default: return fail(-32601, 'Unknown method');
  }
}

createInterface({ input: process.stdin, crlfDelay: Infinity }).on('line', line => {
  let req;
  try { req = JSON.parse(line); } catch { error(null, -32700, 'Invalid JSON'); return; }
  if (!req || typeof req !== 'object' || Array.isArray(req) || req.jsonrpc !== '2.0' || typeof req.method !== 'string') { error(req?.id ?? null, -32600, 'Invalid JSON-RPC request'); return; }
  if (!('id' in req)) return; // notifications have no response
  if (isModern(req)) return modern(req);
  const result = value => send({ jsonrpc: '2.0', id: req.id, result: value });
  switch (req.method) {
    // 2025-11-25 is echoed; any other offer keeps the 2025-06-18 answer this server has always given.
    case 'initialize': result({ protocolVersion: req.params?.protocolVersion === '2025-11-25' ? '2025-11-25' : '2025-06-18', capabilities: { tools: {} }, serverInfo }); break;
    case 'ping': result({}); break;
    case 'tools/list': result({ tools }); break;
    case 'tools/call': {
      const tool = tools.find(t => t.name === req.params?.name);
      if (!tool || problem(tool, req.params?.arguments ?? {})) { error(req.id, -32602, 'Unknown tool or invalid arguments'); break; }
      if (!routed(tool)) { error(req.id, -32602, 'Tool has no CLI routing'); break; }
      run(tool, req.params?.arguments ?? {}, (failure, stdout, stderr) => {
        result({ content: [{ type: 'text', text: textOf(failure, stdout, stderr) }], ...(failure ? { isError: true } : {}) });
      });
      break;
    }
    default: error(req.id, -32601, 'Unknown method');
  }
});
