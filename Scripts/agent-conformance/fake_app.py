#!/usr/bin/env python3
"""Fake CreatorOS app for agent-interface checks: answers the control socket from a fixture and logs every request.

It never touches a library, a window or the network. Usage: fake_app.py SOCKET FIXTURE LOG (runs until killed).
"""
import json, os, socket, sys, threading, time


def serve(path, fixture, log_path):
    """Start answering on `path` in background threads; returns the listening socket (close it to stop)."""
    responses, lock = fixture.get('responses', {}), threading.Lock()
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(path)
    os.chmod(path, 0o600)
    server.listen(32)

    def handle(conn):
        with conn:
            data = b''
            while b'\n' not in data:
                chunk = conn.recv(65536)
                if not chunk:
                    return
                data += chunk
            request = json.loads(data.split(b'\n')[0])
            with lock, open(log_path, 'a') as log:
                log.write(json.dumps({'action': request['action'], 'params': request['params']}, sort_keys=True) + '\n')
            # Unlisted actions echo what they received, so a caller's exact argv translation is visible.
            spec = responses.get(request['action'], {'ok': True, 'result': {'action': request['action'], 'params': request['params']}})
            time.sleep(spec.get('delay', 0))
            reply = {'id': request['id'], 'ok': spec['ok'], ('result' if spec['ok'] else 'error'): spec['result' if spec['ok'] else 'error']}
            try:
                conn.sendall((json.dumps(reply) + '\n').encode())
            except OSError:
                pass  # the CLI gave up waiting (timeout probe)

    def loop():
        while True:
            try:
                conn, _ = server.accept()
            except OSError:
                return
            threading.Thread(target=handle, args=(conn,), daemon=True).start()

    threading.Thread(target=loop, daemon=True).start()
    return server


if __name__ == '__main__':
    sock, fixture, log = sys.argv[1:4]
    serve(sock, json.load(open(fixture)), log)
    print('ready', flush=True)
    while True:
        time.sleep(3600)
