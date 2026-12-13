#!/usr/bin/python3
"""Check the Desktop notifications list end to end, on a private D-Bus only.

The real Puck service (`--notifications on`) and a pretend notification server (the
part Noctalia plays on the desktop) run on a private session bus; `notify-send` sends
synthetic notifications and `puckctl` reads what Puck listed. Nothing touches the
desktop's own bus, notifications or Noctalia.

Checked: a notification arrives with its app, title, text (markup removed) and icon;
newest first; a notification closed by the server is marked closed; one that replaces
another updates it in place; dismissing and clearing; and listing carries on after the
notification server restarts.

Build first, then run from the project root:
  cargo build --workspace --offline
  /usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 scripts/tests/notifications_check.py
"""
import json
import os
import subprocess as sp
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SERVICE = ROOT / 'target/debug/puck-service'
PUCKCTL = ROOT / 'target/debug/puckctl'

# A pretend org.freedesktop.Notifications: answers Notify with an id (reusing
# replaces_id), and closes notification 2 straight away, as a server does when a
# pop-up times out.
SERVER = r'''
import gi
gi.require_version('Gio', '2.0')
from gi.repository import Gio, GLib
xml = """<node><interface name="org.freedesktop.Notifications">
<method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/>
<arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
<method name="CloseNotification"><arg type="u" direction="in"/></method>
<method name="GetCapabilities"><arg type="as" direction="out"/></method>
<method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/>
<arg type="s" direction="out"/><arg type="s" direction="out"/></method>
<signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
</interface></node>"""
node = Gio.DBusNodeInfo.new_for_xml(xml)
count = [0]
def call(conn, sender, path, iface, method, params, inv):
    if method == 'Notify':
        replaces = params.unpack()[1]
        if replaces:
            number = replaces
        else:
            count[0] += 1
            number = count[0]
        inv.return_value(GLib.Variant('(u)', (number,)))
        if number == 2:
            conn.emit_signal(None, path, iface, 'NotificationClosed', GLib.Variant('(uu)', (2, 1)))
    elif method == 'GetCapabilities':
        inv.return_value(GLib.Variant('(as)', (['body', 'body-markup'],)))
    elif method == 'GetServerInformation':
        inv.return_value(GLib.Variant('(ssss)', ('pretend', 'puck-check', '1', '1.2')))
    else:
        inv.return_value(None)
def acquired(conn, name):
    conn.register_object('/org/freedesktop/Notifications', node.interfaces[0], call, None, None)
Gio.bus_own_name(Gio.BusType.SESSION, 'org.freedesktop.Notifications', 0, acquired, None, None)
GLib.MainLoop().run()
'''

results = []


def check(name, ok, detail=None):
    results.append(bool(ok))
    print(('PASS ' if ok else 'FAIL ') + name + ('' if ok else f'  {detail}'))


def wait_for(get, good, timeout=6, interval=.1):
    end = time.time() + timeout
    value = get()
    while not good(value) and time.time() < end:
        time.sleep(interval)
        value = get()
    return value


def main():
    if '/tmp/puck-tests' not in os.environ.get('DBUS_SESSION_BUS_ADDRESS', ''):
        raise SystemExit('run under dbus-run-session with tests/support/bus.conf (private bus only)')
    processes = []
    with tempfile.TemporaryDirectory(prefix='puck-notifications-') as base:
        base = Path(base)
        socket = base / 'puck.sock'
        server_py = base / 'server.py'
        server_py.write_text(SERVER)
        log = (base / 'log').open('w')

        def server():
            p = sp.Popen(['/usr/bin/python3', str(server_py)], stdout=log, stderr=log)
            processes.append(p)
            ready = wait_for(lambda: sp.run(['busctl', '--user', 'status', 'org.freedesktop.Notifications'],
                                            capture_output=True).returncode == 0, bool)
            assert ready, 'pretend notification server did not start'
            return p

        def puckctl(method, params=None):
            p = sp.run([str(PUCKCTL), '--socket', str(socket), method, *([json.dumps(params)] if params else [])],
                       capture_output=True, text=True, timeout=10)
            return json.loads(p.stdout) if p.returncode == 0 else {'error': p.stderr.strip()}

        def notify(*args):
            return sp.run(['notify-send', '--print-id', *args], capture_output=True, text=True, timeout=10)

        def items():
            return puckctl('notifications_list').get('items', [])

        try:
            first = server()
            service = sp.Popen([str(SERVICE), '--state-dir', str(base / 'state'), '--socket', str(socket),
                                '--notifications', 'on'], stdout=log, stderr=log)
            processes.append(service)
            status = wait_for(lambda: puckctl('notifications_list'), lambda s: s.get('running'))
            check('service_listening', status.get('enabled') and status.get('running'), status)
            time.sleep(.5)

            notify('-a', 'Mail', '-i', 'mail-unread', 'New message', 'From <b>Sam</b>')
            got = wait_for(items, lambda i: len(i) == 1)
            one = got[0] if got else {}
            check('notification_listed_with_app_title_text_icon', one.get('app') == 'Mail'
                  and one.get('summary') == 'New message' and one.get('body') == 'From Sam'
                  and one.get('icon') == 'mail-unread' and not one.get('closed'), got)

            notify('-a', 'Chat', 'Hello')                    # the server closes this one (number 2)
            got = wait_for(items, lambda i: len(i) == 2 and i[0].get('closed'))
            check('newest_first_and_closed_marked', [i.get('summary') for i in got] == ['Hello', 'New message']
                  and got[0].get('closed') is True, got)

            sent = notify('-a', 'Copier', '-r', '1', 'Copying 50%')
            got = wait_for(items, lambda i: any(x.get('summary') == 'Copying 50%' for x in i))
            check('replacement_updates_in_place', len(got) == 2
                  and sum(1 for x in got if x.get('summary') == 'Copying 50%') == 1
                  and not any(x.get('summary') == 'New message' for x in got), {'items': got, 'sent': sent.stdout})

            gone = got[0]['id'] if got else ''
            after = puckctl('notifications_dismiss', {'item': gone}).get('items', [])
            check('dismissed_off_the_list', len(after) == 1 and after[0]['id'] != gone, after)

            # The server restarts (as when Noctalia restarts): listing carries on.
            first.terminate()
            first.wait(timeout=5)
            server()
            time.sleep(.5)
            notify('-a', 'Later', 'After restart')
            got = wait_for(items, lambda i: any(x.get('summary') == 'After restart' for x in i))
            check('listing_survives_a_server_restart', any(x.get('summary') == 'After restart' for x in got), got)

            cleared = puckctl('notifications_clear')
            check('clear_empties_the_list', cleared.get('items') == [] and items() == [], cleared)
        finally:
            for p in reversed(processes):
                p.terminate()
                try:
                    p.wait(timeout=5)
                except sp.TimeoutExpired:
                    p.kill()
            log.close()
    print(f'{sum(results)}/{len(results)} passed')
    sys.exit(0 if all(results) else 1)


if __name__ == '__main__':
    main()
