#!/usr/bin/env python3
"""CreatorOS agent-interface check (JuniorOS agent interface standard, 27 Nov 2026), on synthetic data only.

The real `creatoros` CLI and the real MCP adapter stay in the call path; only the app behind the control socket is
fake (fake_app.py). Nothing launches CreatorOS, shows a window or touches a real library.

  check.py --cli BIN --plist INFO.plist --mcp ADAPTER.mjs --capture-baseline OUT.json   # on untouched main
  check.py --cli BIN --plist INFO.plist --mcp ADAPTER.mjs --baseline baseline.json [--report report.json]
"""
import argparse, hashlib, json, os, pathlib, plistlib, re, shutil, subprocess, sys, tempfile, time

HERE = pathlib.Path(__file__).resolve().parent
sys.dont_write_bytecode = True  # keep the source tree clean
sys.path.insert(0, str(HERE))
import fake_app  # noqa: E402

MODERN, META = '2026-07-28', 'io.modelcontextprotocol/'
results = {}  # rule -> list of (status, label)


def record(rule, ok, label):
    results.setdefault(rule, []).append(('PASS' if ok else 'FAIL', label))
    print(('PASS ' if ok else 'FAIL ') + rule + ' ' + label, flush=True)


def not_run(rule, label):
    results.setdefault(rule, []).append(('NOT RUN', label))
    print('NOT RUN ' + rule + ' ' + label, flush=True)


class Rig:
    """A private scratch tree: Contents/MacOS/creatoros alone (no app beside it, so it can never launch one)."""

    def __init__(self, cli, plist, mcp, fixture):
        self.dir = pathlib.Path(tempfile.mkdtemp(prefix='aistd-cos-', dir='/private/tmp'))
        os.chmod(self.dir, 0o700)
        (self.dir / 'Contents/MacOS').mkdir(parents=True)
        self.cli = self.dir / 'Contents/MacOS/creatoros'
        shutil.copy2(cli, self.cli)
        shutil.copy2(plist, self.dir / 'Contents/Info.plist')
        self.version = plistlib.load(open(plist, 'rb'))['CFBundleShortVersionString']
        self.mcp, self.fixture = mcp, fixture
        self.data = self.dir / 'data'
        self.data.mkdir(mode=0o700)
        (self.dir / 'home').mkdir()
        (self.dir / 'tmp').mkdir()
        self.log = self.dir / 'requests.jsonl'
        self.server = None
        # Credentials-free: only the keys the fixture permits, all pointing inside the scratch tree.
        self.env = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin:' + str(pathlib.Path(shutil.which('node')).parent),
                    'HOME': str(self.dir / 'home'), 'CFFIXED_USER_HOME': str(self.dir / 'home'), 'TMPDIR': str(self.dir / 'tmp') + '/', 'LANG': 'en_GB.UTF-8',
                    'CREATOROS_DATA_DIRECTORY': str(self.data), 'MCP_CLI': str(self.cli), 'NO_COLOR': '1'}
        assert set(self.env) <= set(fixture['environment'])

    def start(self):
        self.server = fake_app.serve(str(self.data / 'control.sock'), self.fixture, str(self.log))

    def stop(self):
        if self.server:
            self.server.close()
            self.server = None
        (self.data / 'control.sock').unlink(missing_ok=True)

    def requests(self):
        """Requests the fake received since the last call."""
        lines = self.log.read_text().splitlines() if self.log.exists() else []
        self.log.write_text('')
        return [json.loads(line) for line in lines]

    def run(self, argv, timeout=45):
        started = time.time()
        p = subprocess.run([str(self.cli), *argv], capture_output=True, text=True, env=self.env, stdin=subprocess.DEVNULL, timeout=timeout)
        return {'exit': p.returncode, 'stdout': p.stdout, 'stderr': p.stderr, 'seconds': time.time() - started}

    def mcp_session(self, messages, timeout=60):
        """One adapter process: send raw lines, close stdin, collect every stdout line (each must be one JSON object)."""
        lines = [m if isinstance(m, str) else json.dumps(m) for m in messages]
        started = time.time()
        p = subprocess.run(['node', str(self.mcp)], input=''.join(l + '\n' for l in lines), capture_output=True, text=True, env=self.env, timeout=timeout)
        replies = [json.loads(line) for line in p.stdout.splitlines()]
        return {'exit': p.returncode, 'replies': replies, 'by_id': {json.dumps(r.get('id')): r for r in replies}, 'stderr': p.stderr, 'seconds': time.time() - started}

    def cleanup(self):
        self.stop()
        shutil.rmtree(self.dir, ignore_errors=True)


def normalise(value, version):
    """Only the app version varies between baseline and candidate."""
    text = json.dumps(value, sort_keys=True).replace('"' + version + '"', '"<version>"')
    return json.loads(text)


def strip_version_text(text, version):
    return text.replace(version, '<version>')


def legacy_probes():
    """Legacy-era requests whose replies are frozen against the main-branch baseline."""
    return {
        'initialize_2025-06-18': [{'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 'fixture', 'version': '1'}}}],
        'initialize_2025-11-25': [{'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2025-11-25', 'capabilities': {}, 'clientInfo': {'name': 'fixture', 'version': '1'}}}],
        'initialize_other': [{'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2024-11-05', 'capabilities': {}}}],
        'session': [
            {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 'fixture', 'version': '1'}}},
            {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
            {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'},
            {'jsonrpc': '2.0', 'id': 3, 'method': 'ping'},
            {'jsonrpc': '2.0', 'id': 4, 'method': 'tools/call', 'params': {'name': 'status', 'arguments': {}}},
            {'jsonrpc': '2.0', 'id': 5, 'method': 'tools/call', 'params': {'name': 'project_set_stage', 'arguments': {'project': '001', 'format': 'Short', 'stage': 'Editing'}}},
            {'jsonrpc': '2.0', 'id': 6, 'method': 'tools/call', 'params': {'name': 'no_such_tool', 'arguments': {}}},
            {'jsonrpc': '2.0', 'id': 7, 'method': 'tools/call', 'params': {'name': 'project_status', 'arguments': {}}},
            {'jsonrpc': '2.0', 'id': 8, 'method': 'tools/call', 'params': {'name': 'socials_summary', 'arguments': {}}},
            {'jsonrpc': '2.0', 'id': 9, 'method': 'resources/list'},
            {'jsonrpc': '2.0', 'id': 10, 'method': 'tools/call', 'params': {'name': 'project_update', 'arguments': {'project': '001', 'format': 'Short', 'notes': '--starts with dashes; and spaces', 'campaign': ''}}},
            {'jsonrpc': '2.0', 'id': 11, 'method': 'tools/call', 'params': {'name': 'settings_finder_tags', 'arguments': {'enabled': False}}},
            {'jsonrpc': '2.0', 'id': 12, 'method': 'tools/call', 'params': {'name': 'stage_set', 'arguments': {'board': 'live', 'stages': ['Soon, maybe', 'Done'], 'dryRun': True}}},
            {'jsonrpc': '2.0', 'id': 13, 'method': 'tools/call', 'params': {'name': 'project_list', 'arguments': {'limit': 0}}},
        ],
        'odd_ids': [{'jsonrpc': '2.0', 'id': {'a': 1}, 'method': 'ping'}, {'jsonrpc': '2.0', 'id': 1.5, 'method': 'ping'},
                    {'jsonrpc': '2.0', 'id': None, 'method': 'ping'}, {'jsonrpc': '2.0', 'id': True, 'method': 'tools/list'},
                    {'jsonrpc': '2.0', 'id': 'x', 'method': 'no/such'}, {'jsonrpc': '2.0', 'id': [1], 'method': 'ping'},
                    {'jsonrpc': '2.0', 'id': 7, 'method': 'tools/call', 'params': {'name': 'status', 'arguments': None}},
                    {'jsonrpc': '2.0', 'id': 8, 'method': 'tools/call', 'params': 'x'}, {'jsonrpc': '2.0', 'id': 9, 'method': 'tools/call'}],
        'bad_json': ['{not json'],
        'invalid_rpc': [{'jsonrpc': '1.0', 'id': 1, 'method': 'ping'}, {'id': 2}, [1, 2]],
        'notification_only': [{'jsonrpc': '2.0', 'method': 'notifications/initialized'}, {'jsonrpc': '2.0', 'method': 'notifications/cancelled', 'params': {'requestId': 1}}],
    }


def capture(rig):
    """The contract as it stands: CLI text and exits, catalogue, legacy MCP replies and what reached the app."""
    out = {'cli': {}, 'mcp': {}, 'requests': {}, 'skills': []}
    fx = rig.fixture['cli']
    for argv in fx['help_argv'] + fx['version_argv'] + [fx['manifest_argv']]:
        r = rig.run(argv)
        out['cli'][' '.join(argv)] = {'exit': r['exit'], 'stdout': strip_version_text(r['stdout'], rig.version), 'stderr': r['stderr']}
    out['catalogue'] = json.loads(rig.run(fx['manifest_argv'])['stdout'])['tools']
    rig.start()
    for probe in [fx['read_probe'], fx['backend_failure']] + fx['invalid_input']:
        r = rig.run(probe['argv'])
        out['cli'][' '.join(probe['argv'])] = {'exit': r['exit'], 'stdout': r['stdout'], 'stderr': r['stderr']}
        out['requests'][' '.join(probe['argv'])] = rig.requests()
    for skill in rig.fixture['skills']:
        r = rig.run(skill['argv'])
        out['skills'].append({'argv': skill['argv'], 'exit': r['exit'], 'stdout': r['stdout'], 'stderr': r['stderr'], 'requests': rig.requests()})
    for name, messages in legacy_probes().items():
        s = rig.mcp_session(messages)
        out['mcp'][name] = {'exit': s['exit'], 'replies': sorted((normalise(r, rig.version) for r in s['replies']), key=lambda r: json.dumps(r.get('id')))}
        out['requests']['mcp:' + name] = sorted(rig.requests(), key=json.dumps)
    rig.stop()
    return out


def compare(rig, base, now):
    """C1-C3, M5-M7, M9 and the skill invocations, against the frozen main-branch contract."""
    for key, was in base['cli'].items():
        cur = now['cli'][key]
        if '--help' in key.split() or key == 'help':
            record('C1', cur == was, 'pitfall 6: help "%s" is byte-identical to main (version aside)' % key)
        elif key == 'mcp-manifest':
            record('C1', cur == was, 'mcp-manifest stdout, stderr and exit byte-identical to main (version aside)')
            extra = rig.run(['mcp-manifest', 'annotations'])
            obj = json.loads(extra['stdout'])
            record('C1', extra['exit'] == 0 and {k: v for k, v in obj.items() if k != 'annotations'} == json.loads(rig.run(['mcp-manifest'])['stdout']) and set(obj['annotations']) == {t['name'] for t in obj['tools']}, 'opt-in "mcp-manifest annotations" adds only the annotations map by tool name')
        else:
            record('C2' if 'json' in key else 'C1', cur == was, 'CLI "%s" output, streams and exit %s unchanged' % (key, was['exit']))
    record('C3', all(now['cli'][k]['exit'] == v['exit'] for k, v in base['cli'].items()), 'every baseline CLI exit code is preserved')
    record('M7', now['catalogue'] == base['catalogue'], 'legacy catalogue (names, order, schemas, routing) identical to main (%d tools)' % len(base['catalogue']))
    for was, cur in zip(base['skills'], now['skills']):
        record('C2', was == cur, 'skill invocation "%s" sends the same request and prints the same result' % ' '.join(was['argv'][:3]))
    for key in base['requests']:
        record('M6' if key.startswith('mcp:') else 'C4', base['requests'][key] == now['requests'][key], 'requests reaching the app for %s unchanged' % key)
    for name, was in base['mcp'].items():
        cur = json.loads(json.dumps(now['mcp'][name]))
        if name.startswith('initialize') or name == 'session':
            for reply in cur['replies']:
                if reply.get('id') == 1 and 'result' in reply:
                    if name == 'initialize_2025-11-25':
                        record('M1', reply['result']['protocolVersion'] == '2025-11-25', 'legacy initialize offering 2025-11-25 gets 2025-11-25')
                        reply['result']['protocolVersion'] = '2025-06-18'  # the only intended legacy change (M1)
        record('M5' if name in ('bad_json', 'invalid_rpc', 'notification_only', 'odd_ids') else 'M1', cur == was, 'pitfall 5: legacy transcript "%s" byte-exact with main' % name)


def modern_meta(extra=None, **drop):
    meta = {META + 'protocolVersion': MODERN, META + 'clientCapabilities': {}, META + 'clientInfo': {'name': 'fixture', 'version': '1'}}
    meta.update(extra or {})
    for key in drop:
        meta.pop(META + key, None)
    return meta


def req(id, method, params=None, meta=None):
    params = dict(params or {})
    params['_meta'] = meta if meta is not None else modern_meta()
    return {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params}


def modern(rig):
    """M1-M10 for the 2026-07-28 path. Each session is a fresh process, so nothing depends on discovery first."""
    info = lambda r: r.get('result', {}).get('_meta', {}).get(META + 'serverInfo')
    rig.start()
    # A tools/call with no discovery and no initialize: stateless per request.
    s = rig.mcp_session([req(1, 'tools/call', {'name': 'status', 'arguments': {}}), req(2, 'tools/call', {'name': 'status'})])
    r = s['by_id']['1']['result']
    sent = rig.requests()
    record('M6', s['by_id']['2'].get('result', {}).get('isError') is None and sent == [{'action': 'status', 'params': {}}] * 2, 'pitfall 2: an absent arguments key means {} and runs')
    sent = sent[:1]
    record('M1', r.get('resultType') == 'complete' and sent == [{'action': 'status', 'params': {}}], 'fresh modern tools/call works before any discovery or initialize')
    record('M9', r.get('structuredContent') == json.loads(r['content'][0]['text']) and r['content'][0]['type'] == 'text', 'object result carries structuredContent equal to its JSON text')
    record('M3', info(s['by_id']['1']) == {'name': 'creatoros', 'version': rig.version}, 'tools/call _meta serverInfo is creatoros %s (Info.plist)' % rig.version)

    s = rig.mcp_session([
        req(1, 'server/discover'),
        req(2, 'server/discover', meta=modern_meta(protocolVersion=None)),
        req(3, 'server/discover', meta=modern_meta(clientCapabilities=None)),
        req(4, 'server/discover', meta=modern_meta(clientInfo=None)),
        req(5, 'server/discover', meta=modern_meta({META + 'protocolVersion': '2099-01-01'})),
        req(6, 'server/discover', meta=modern_meta({META + 'clientCapabilities': {'extensions': {'example.com/unknown': {}}}, 'example.com/other': 1})),
        req(7, 'tools/list'),
        req(8, 'ping'),
        {'jsonrpc': '2.0', 'id': 9, 'method': 'ping'},
        req(10, 'resources/list'),
        req(11, 'tools/list', meta=modern_meta(clientCapabilities=None)),
        {'jsonrpc': '2.0', 'id': 12, 'method': 'tools/list', 'params': {'_meta': {META + 'clientCapabilities': {}}}},
        {'jsonrpc': '2.0', 'id': 13, 'method': 'tools/call', 'params': {'name': 'status', 'arguments': {}, '_meta': {META + 'clientCapabilities': {}}}},
        {'jsonrpc': '2.0', 'id': 14, 'method': 'initialize', 'params': {'protocolVersion': '2025-06-18', 'capabilities': {}, '_meta': {META + 'clientCapabilities': {}}}},
    ])
    d = s['by_id']
    disc = d['1']['result']
    record('M3', disc.get('supportedVersions') == [MODERN] and disc.get('capabilities') == {'tools': {}} and disc.get('resultType') == 'complete' and isinstance(disc.get('instructions'), str) and info(d['1']) == {'name': 'creatoros', 'version': rig.version}, 'server/discover lists 2026-07-28, tools only, instructions and serverInfo')
    record('M4', disc.get('ttlMs') == 0 and disc.get('cacheScope') == 'private' and d['7']['result'].get('ttlMs') == 0 and d['7']['result'].get('cacheScope') == 'private', 'discover and tools/list carry ttlMs 0 / cacheScope private')
    record('M2', d['2'].get('error', {}).get('code') == -32602 and d['3'].get('error', {}).get('code') == -32602 and d['11'].get('error', {}).get('code') == -32602, 'missing protocolVersion or clientCapabilities gives -32602')
    record('M2', 'result' in d['4'] and 'result' in d['6'], 'absent clientInfo and unknown extensions are accepted')
    e = d['5'].get('error', {})
    record('M2', e.get('code') == -32022 and e.get('data') == {'requested': '2099-01-01', 'supported': [MODERN]}, 'unsupported version gives -32022 with data.requested and data.supported')
    record('M5', d['8'].get('error', {}).get('code') == -32601 and d['9'].get('result') == {}, 'modern ping is not a method; legacy ping still answers {}')
    record('M3', d['10'].get('error', {}).get('code') == -32601 and 'resources' not in disc['capabilities'], 'unadvertised resources/list is -32601')
    record('M2', all(d[k].get('error', {}).get('code') == -32602 for k in ('12', '13', '14')), 'pitfall 1: clientCapabilities without protocolVersion is modern and refused with -32602 (tools/list, tools/call, initialize)')
    record('M2', rig.requests() == [], 'pitfall 1: the refused half-modern tools/call never reached the app')
    record('M8', len(disc['instructions']) <= 2000, 'server instructions are %d characters (target 2000)' % len(disc['instructions']))
    tools = d['7']['result']['tools']
    legacy = json.loads(rig.run(['mcp-manifest'])['stdout'])
    record('C1', set(legacy) == {'version', 'tools'}, 'plain mcp-manifest has only version and tools (annotations are opt-in)')
    record('M7', [t['name'] for t in tools] == [t['name'] for t in legacy['tools']] and all({k: t[k] for k in ('name', 'description', 'inputSchema', '_meta')} == l for t, l in zip(tools, legacy['tools'])), 'modern tools/list reuses the production catalogue in its order')
    hints = ('readOnlyHint', 'destructiveHint', 'idempotentHint', 'openWorldHint')
    record('M7', all(isinstance(t.get('title'), str) and t['title'] and set(t.get('annotations', {})) == set(hints) and all(isinstance(v, bool) for v in t['annotations'].values()) for t in tools), 'every modern tool has a title and all four boolean hints')
    by = {t['name']: t for t in tools}
    mutating = {t['name'] for t in legacy['tools'] if t['_meta']['creatoros']['action'] in MUTATES}
    record('M7', not any(by[n]['annotations']['readOnlyHint'] for n in mutating), 'no tool that takes the writer lock claims readOnlyHint')
    handoffs = {'project_reveal', 'project_open_file', 'project_open_premiere'}
    record('M7', all(by[n]['annotations']['openWorldHint'] for n in handoffs), 'pitfall 3: hand-offs to Finder, a default app (HTML can load remote assets) or Premiere claim openWorldHint')
    record('M7', all(by[n]['annotations']['openWorldHint'] for n in by if n.startswith('socials_')) and not any(by[n]['annotations']['openWorldHint'] for n in by if not n.startswith('socials_') and n not in handoffs), 'only Socials tools and the three hand-offs claim openWorldHint')
    record('M7', all(by[n]['annotations']['destructiveHint'] for n in by if re.search(r'_(remove|delete_all|disconnect|revoke|bin|strip)$', n)), 'remove/delete/revoke/bin/strip tools are marked destructive')
    additive = {'project_register', 'idea_add', 'idea_create_workspace', 'field_add', 'set_create', 'compat_check',
                'project_reveal', 'project_open_file', 'project_open_premiere', 'socials_refresh', 'socials_connect'}
    record('M7', all(by[n]['annotations']['destructiveHint'] for n in mutating - additive), 'pitfall 3: every writer that is not purely additive is destructive')
    wrong = sorted(n for n, t in by.items() if not t['annotations']['readOnlyHint'] and not t['annotations']['destructiveHint'] and n not in additive)
    record('M7', not wrong, 'pitfall 3: only creating, opening, refreshing a cache or getting a consent link is non-destructive (others: %s)' % wrong)
    record('M8', all(re.fullmatch(r'[a-z][a-z0-9_]{0,63}', n) for n in by) and all(len(t['description']) <= 1000 for t in tools), 'names are lowercase snake_case <= 64 and descriptions <= 1000 characters')
    record('M9', all(t['inputSchema'].get('additionalProperties') is False and set(t['inputSchema'].get('required', [])) <= set(t['inputSchema']['properties']) for t in tools), 'every inputSchema is closed and its required keys are declared')
    record('M7', by['template_import']['annotations']['destructiveHint'] and by['project_create']['annotations']['destructiveHint'] and by['socials_clear_local']['annotations']['openWorldHint'], 'final review: template_import (--set replaces a mapping) and project_create (--from-idea removes the idea record) are destructive; socials_clear_local (revokes this Mac on the server) is open-world')
    cancellable = sorted(n for n, t in by.items() if t['_meta']['creatoros']['action'] in cancellable_actions())
    listed = disc['instructions'].split(') can be stopped with app_cancel')[0].rsplit('(', 1)[-1].split(', ')
    record('M8', cancellable and sorted(listed) == cancellable, 'instructions name every slow requestId job app_cancel can stop: %s' % ', '.join(cancellable))
    not_run('M9', 'outputSchema: not declared; CLI result objects vary by command and are not described faithfully yet')

    # M6: failures, each separately, and the app must see nothing invalid.
    rig.requests()
    s = rig.mcp_session([
        req(1, 'tools/call', {'name': 'no_such_tool', 'arguments': {}}),
        req(2, 'tools/call', {'name': 'status', 'arguments': [1]}),
        req(3, 'tools/call', {'name': 'project_status', 'arguments': {}}),
        req(4, 'tools/call', {'name': 'project_list', 'arguments': {'limit': 0}}),
        req(5, 'tools/call', {'name': 'project_list', 'arguments': {'colour': 'red'}}),
        req(6, 'tools/call', {'name': 'location_scan', 'arguments': {}}),
        req(7, 'tools/call', {'name': 'socials_summary', 'arguments': {}}),
        req(8, 'tools/call', {'name': 'status', 'arguments': 'x'}),
        req(9, 'tools/call', {'name': 'status', 'arguments': None}),
        req(10, 'tools/call', {'name': 'project_status', 'arguments': None}),
        req(11, 'tools/call', {'name': 'status', 'arguments': 0}),
        req(12, 'tools/call', {'name': 'status', 'arguments': {'toString': 'x'}}),
    ])
    d = s['by_id']
    record('M6', d['1'].get('error', {}).get('code') == -32602 and d['2'].get('error', {}).get('code') == -32602 and d['8'].get('error', {}).get('code') == -32602, 'unknown tool and non-object arguments give -32602')
    record('M6', all(d[k].get('error', {}).get('code') == -32602 for k in ('9', '10', '11')), 'pitfall 2: arguments null or a scalar give -32602 on the modern path')
    bad = [d[k].get('result', {}) for k in ('3', '4', '5')]
    record('M6', all(b.get('isError') is True and b.get('resultType') == 'complete' for b in bad) and 'project' in bad[0]['content'][0]['text'] and 'limit' in bad[1]['content'][0]['text'] and 'colour' in bad[2]['content'][0]['text'] and all('inputSchema' in b['content'][0]['text'] for b in bad), 'invalid fields give isError naming the field and the recovery')
    record('M6', d['6'].get('result', {}).get('isError') is True, 'a schema-valid call the CLI refuses (scan needs path or location) is isError before reaching the app')
    f = d['7'].get('result', {})
    record('M6', f.get('isError') is True and 'not_set_up' in f['content'][0]['text'] and f.get('resultType') == 'complete', 'backend failure is isError with the app\'s error code and message')
    p = d['12'].get('result', {})
    record('M6', p.get('isError') is True and 'unknown argument "toString"' in p['content'][0]['text'], 'an Object.prototype name is an unknown argument, not a garbled type error')
    sent = rig.requests()
    record('M6', sent == [{'action': 'socials.summary', 'params': {}}], 'the app received only the one valid call (%d requests)' % len(sent))

    # C4 / M9: literal values, explicit false, arrays; legacy text block unchanged on the modern path.
    args = rig.fixture['mcp']['literal_value']['arguments']
    s = rig.mcp_session([req(1, 'tools/call', {'name': 'project_update', 'arguments': args}),
                         req(2, 'tools/call', {'name': 'stage_set', 'arguments': {'board': 'live', 'stages': ['Soon, maybe', 'Done'], 'dryRun': False}})])
    sent = sorted(rig.requests(), key=json.dumps)
    record('C4', {'action': 'project.update', 'params': args} in sent and {'action': 'stage.set', 'params': {'board': 'live', 'stages': ['Soon, maybe', 'Done'], 'dryRun': False}} in sent, 'leading-dash text, spaces, arrays and false reach the app literally')

    # M5: interleaved requests, notifications and both eras in one process; EOF ends it.
    batch = []
    for i in range(1, 31):
        batch.append(req(i, 'tools/call', {'name': 'project_list', 'arguments': {'limit': 5}}) if i % 3 else {'jsonrpc': '2.0', 'id': i, 'method': 'ping'})
        batch.append({'jsonrpc': '2.0', 'method': 'notifications/progress', 'params': {'progressToken': i}})
        batch.append(req(None, 'tools/list') | {'id': 'tl-%d' % i} if i % 10 == 0 else {'jsonrpc': '2.0', 'method': 'notifications/initialized'})
    s = rig.mcp_session(batch)
    ids = [r['id'] for r in s['replies']]
    record('M5', s['exit'] == 0 and len(ids) == len(set(ids)) == 33 and set(ids) == set(range(1, 31)) | {'tl-10', 'tl-20', 'tl-30'}, 'interleaved session: every line is one JSON reply, ids correlate, notifications get none, EOF exits (%.1fs)' % s['seconds'])
    rig.requests()

    # T1 again from the adapter: no app behind the socket gives a bounded isError, never a launch.
    rig.stop()
    s = rig.mcp_session([req(1, 'tools/call', {'name': 'project_list', 'arguments': {}})])
    r = s['by_id']['1'].get('result', {})
    record('T1', r.get('isError') is True and 'no_app' in r['content'][0]['text'] and s['seconds'] < 15, 'MCP with no app answers isError no_app in %.1fs without launching anything' % s['seconds'])


def fixture_paths():
    """T3: the harness app suite builds where the wrapper does (CREATOROS_BUILD), never only at a fixed path."""
    suite = json.load(open(HERE / 'harness-fixture.json'))['app_suite']['commands']
    record('T3', all('${CREATOROS_BUILD:-' in ' '.join(c['argv']) and ' '.join(c['argv']).count('/private/tmp/aistd-build/creatoros') == ' '.join(c['argv']).count('${CREATOROS_BUILD:-/private/tmp/aistd-build/creatoros}') for c in suite), 'harness app-suite commands honour CREATOROS_BUILD')


def offline(rig):
    """T1: before any positive run, no fake endpoint: bounded failure and no default endpoint."""
    fx = rig.fixture['cli']
    r = rig.run(fx['offline_probe']['argv'])
    err = json.loads(r['stdout'] or '{}').get('error', {})
    record('T1', r['exit'] == fx['offline_probe']['exit'] and err.get('code') == fx['offline_probe']['error_code'] and r['seconds'] < 15, 'CLI with no app exits 1 no_app in %.1fs (no ProjectTemplates beside it to launch)' % r['seconds'])
    r = rig.run(fx['offline_status']['argv'])
    record('T1', r['exit'] == 0 and json.loads(r['stdout']) == {'running': False}, 'status with no app says not running and launches nothing')
    for argv in fx['help_argv'] + fx['version_argv'] + [fx['manifest_argv']]:
        r = rig.run(argv)
        record('C1', r['exit'] == 0 and r['stdout'] and r['seconds'] < 5, '"%s" works offline with closed stdin' % ' '.join(argv))
    record('C1', rig.run(['--version'])['stdout'].strip() == rig.version, '--version prints the bundle version %s' % rig.version)
    record('T1', not rig.log.exists() or not rig.log.read_text(), 'the fake app saw nothing while it was down')


MUTATES = set()


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--cli', required=True)
    p.add_argument('--plist', required=True)
    p.add_argument('--mcp', required=True)
    p.add_argument('--fixture', default=str(HERE / 'fixture.json'))
    p.add_argument('--baseline')
    p.add_argument('--capture-baseline')
    p.add_argument('--revision', default='')
    p.add_argument('--report')
    p.add_argument('--skip-timeout', action='store_true', help='skip the 33 s delayed-backend probe')
    a = p.parse_args()
    fixture = json.load(open(a.fixture))
    rig = Rig(a.cli, a.plist, a.mcp, fixture)
    try:
        if a.capture_baseline:
            base = capture(rig)
            base['revision'] = a.revision
            base['cli_sha256'] = hashlib.sha256(open(a.cli, 'rb').read()).hexdigest()
            base['mcp_sha256'] = hashlib.sha256(open(a.mcp, 'rb').read()).hexdigest()
            pathlib.Path(a.capture_baseline).write_text(json.dumps(base, indent=1, sort_keys=True, ensure_ascii=False) + '\n')
            print('baseline written', a.capture_baseline)
            return 0
        offline(rig)
        fixture_paths()
        MUTATES.update(mutating_actions())
        base = json.load(open(a.baseline))
        compare(rig, base, capture(rig))
        try:
            modern(rig)
        except Exception as error:  # an adapter without the modern path answers errors where results are due
            record('M1', False, 'modern probes stopped: %r' % error)
        if a.skip_timeout:
            not_run('C4', 'delayed-backend timeout probe skipped by --skip-timeout')
        else:
            rig.start()
            t = rig.run(fixture['cli']['timeout']['argv'], timeout=60)
            err = json.loads(t['stdout'] or '{}').get('error', {})
            record('C4', t['exit'] == 1 and err.get('code') == 'timeout' and 29 < t['seconds'] < 40, 'a backend that never answers ends in exit 1 timeout after %.0fs (finite wait)' % t['seconds'])
            rig.stop()
        for rule in ('C5', 'M10', 'M11', 'M12', 'M13'):
            not_run(rule, 'not applicable tonight: no new destructive command, list operation, skill, task or irreversible action')
        not_run('M14', 'GUI/two-caller app integration needs the real app (check-ai-control.py); not run tonight')
    finally:
        rig.cleanup()
    failed = [r for r, items in results.items() for s, _ in items if s == 'FAIL']
    summary = {'app': 'creatoros', 'revision': a.revision, 'version': rig.version,
               'cli_sha256': hashlib.sha256(open(a.cli, 'rb').read()).hexdigest(),
               'mcp_sha256': hashlib.sha256(open(a.mcp, 'rb').read()).hexdigest(),
               'checker_sha256': hashlib.sha256(open(__file__, 'rb').read()).hexdigest(),
               'baseline_revision': json.load(open(a.baseline)).get('revision'),
               'client_profiles': ['legacy 2025-06-18', 'legacy 2025-11-25', 'legacy other offer', 'modern 2026-07-28'],
               'live_clients': 'NOT RUN (fixtures only)',
               'rules': {rule: [{'status': s, 'check': l} for s, l in items] for rule, items in sorted(results.items())},
               'failed': sorted(set(failed))}
    if a.report:
        pathlib.Path(a.report).write_text(json.dumps(summary, indent=1, ensure_ascii=False) + '\n')
    counts = {s: sum(1 for items in results.values() for st, _ in items if st == s) for s in ('PASS', 'FAIL', 'NOT RUN')}
    print('RESULT', counts)
    return 1 if failed else 0


def mutating_actions():
    """The catalogue's writer-lock flag is not in the manifest, so read it from the command table source."""
    source = (HERE.parent.parent / 'Sources/TemplateCore/ControlCommands.swift').read_text()
    return {m.group(1) for m in re.finditer(r'\.init\(action: "([^"]+)"[^\n]*mutates: true', source)}


def cancellable_actions():
    """Slow commands that take a requestId: app_cancel can stop them, so the server instructions must name them."""
    source = (HERE.parent.parent / 'Sources/TemplateCore/ControlCommands.swift').read_text()
    return {m.group(1) for m in re.finditer(r'\.init\(action: "([^"]+)"[^\n]*strings: \[[^\]]*"requestId"[^\n]*slow: true', source)}


if __name__ == '__main__':
    sys.exit(main())
