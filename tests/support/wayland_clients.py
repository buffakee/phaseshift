"""Test-only Wayland clients for the real-window checks: a screen-pixel reader, a virtual
pointer and keyboard, and a layer-shell client.

They are built from Umbriel's own test harness, so the checks need a checkout of
Umbriel's source code: set PUCK_UMBRIEL_SOURCE to it (default
/tmp/puck-tests/umbriel-source). Without it the checks that use these clients report
that they could not be built.
"""
import os
from pathlib import Path
import subprocess as sp

SOURCE = Path(os.environ.get('PUCK_UMBRIEL_SOURCE', '/tmp/puck-tests/umbriel-source'))


def compile_clients(base):
    def protocol(xml):
        stem = base / xml.stem
        sp.run(['/usr/bin/wayland-scanner', 'client-header', str(xml), str(stem)+'-client-protocol.h'], check=True)
        sp.run(['/usr/bin/wayland-scanner', 'private-code', str(xml), str(stem)+'.c'], check=True)
        sp.run(['/usr/bin/gcc', '-c', str(stem)+'.c', '-o', str(stem)+'.o'], check=True)
        return str(stem)+'.o'
    staging = Path('/usr/share/wayland-protocols/staging')

    def build(name, protocols, libs):
        binary = base / name
        sp.run(['/usr/bin/g++', '-std=c++23', '-I'+str(base), str(SOURCE/'tests/harness/clients'/(name+'.cpp')),
                *map(protocol, protocols), '-lwayland-client', *libs, '-o', str(binary)], check=True)
        return binary
    capture = build('capture_client', [staging/n/(n+'-v1.xml') for n in
                    ['ext-image-capture-source', 'ext-image-copy-capture', 'ext-foreign-toplevel-list']], [])
    pointer = build('pointer_client', [SOURCE/'protocols/virtual-keyboard-unstable-v1.xml',
                    SOURCE/'protocols/wlr-virtual-pointer-unstable-v1.xml'], ['-lxkbcommon'])
    layer = build('layer_client', [SOURCE/'protocols/wlr-layer-shell-unstable-v1.xml',
                  Path('/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml')], [])
    return capture, pointer, layer
