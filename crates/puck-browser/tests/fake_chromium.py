#!/usr/bin/python3
"""A stand-in for Chromium in the Mini browser's tests (not a browser).

Speaks just enough of the DevTools protocol over --remote-debugging-pipe (requests on
file descriptor 3, replies and events on 4, NUL-separated JSON) for puck-browser's
start-up, page helper, navigation and history. Writes its command line to
fake-args.json in the profile folder so the test can check how it was started, and
the page scripts it was given to fake-scripts.json.
Addresses containing "fail" do not load (as with no network).
"""
import json
import os
import sys

args = sys.argv[1:]
option = lambda name: next(a.split('=', 1)[1] for a in args if a.startswith(name + '='))  # noqa: E731
profile = option('--user-data-dir')
with open(os.path.join(profile, 'fake-args.json'), 'w') as f:
    json.dump(args, f)

history, index = [option('--app')], 0
scripts = []


def send(message):
    os.write(4, json.dumps(message).encode() + b'\0')


def navigated(url, failed=False):
    frame = {'id': 'F', 'url': 'chrome-error://chromewebdata/' if failed else url}
    if failed:
        frame['unreachableUrl'] = url
    send({'method': 'Page.frameNavigated', 'params': {'frame': frame}, 'sessionId': 'S'})
    send({'method': 'Target.targetInfoChanged',
          'params': {'targetInfo': {'targetId': 'T', 'type': 'page', 'url': url, 'title': 'Title of ' + url}}})


def answer(message):
    global index
    method, params = message['method'], message.get('params', {})
    after = []
    if method == 'Target.getTargets':
        result = {'targetInfos': [{'targetId': 'T', 'type': 'page', 'url': history[index], 'title': 'Fake'}]}
    elif method == 'Target.attachToTarget':
        result = {'sessionId': 'S'}
    elif method == 'Page.addScriptToEvaluateOnNewDocument':
        scripts.append({'source': params['source'], 'world': params.get('worldName')})
        with open(os.path.join(profile, 'fake-scripts.json'), 'w') as f:
            json.dump(scripts, f)
        result = {'identifier': str(len(scripts))}
        # As if the pointer came onto the page and Alt was held there (Puck's helper).
        for payload in ('inside', 'alt') if '__puckHelper' in params['source'] else ():
            after.append({'method': 'Runtime.bindingCalled', 'sessionId': 'S',
                          'params': {'name': 'puckTell', 'payload': payload, 'executionContextId': 1}})
    elif method == 'Page.navigate':
        url = params['url']
        if 'fail' in url:
            result = {'frameId': 'F', 'errorText': 'net::ERR_NAME_NOT_RESOLVED'}
            navigated(url, failed=True)
        else:
            del history[index + 1:]
            history.append(url)
            index += 1
            result = {'frameId': 'F'}
            navigated(url)
    elif method == 'Page.getNavigationHistory':
        result = {'currentIndex': index, 'entries': [{'id': i, 'url': u} for i, u in enumerate(history)]}
    elif method == 'Page.navigateToHistoryEntry':
        index = params['entryId']
        result = {}
        navigated(history[index])
    elif method == 'Browser.close':
        send({'id': message['id'], 'result': {}})
        sys.exit(0)
    elif method in ('Target.setDiscoverTargets', 'Runtime.enable', 'Page.enable',
                    'Runtime.addBinding', 'Page.reload'):
        result = {}
    else:
        send({'id': message['id'], 'error': {'message': 'unknown method ' + method}})
        return
    reply = {'id': message['id'], 'result': result}
    if 'sessionId' in message:
        reply['sessionId'] = message['sessionId']
    send(reply)
    for event in after:
        send(event)


buffer = b''
while True:
    chunk = os.read(3, 65536)
    if not chunk:
        break
    buffer += chunk
    while b'\0' in buffer:
        raw, buffer = buffer.split(b'\0', 1)
        answer(json.loads(raw))
