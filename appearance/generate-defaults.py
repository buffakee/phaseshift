#!/usr/bin/python3
"""Reproduce Noctalia defaults by compiling a small helper against pinned sources.

This is a build/research command, not a live theme operation. It writes generated
JSON assets to --output. It never applies themes or reads personal settings.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess as sp
import tempfile

REVISION = '16e4fbe501dfc93813905a981a6b9e8724870577'
HERE = Path(__file__).resolve().parent
FIELDS = {'onPrimary':'on_primary','onSecondary':'on_secondary','onTertiary':'on_tertiary',
          'onError':'on_error','onSurface':'on_surface','surfaceContainer':'surface_container',
          'onSurfaceVariant':'on_surface_variant','outlineVariant':'outline_variant','onHover':'on_hover'}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',required=True,type=Path)
    parser.add_argument('--output',required=True,type=Path)
    parser.add_argument('--check',action='store_true',help='compare generated defaults to --output without changing them')
    args=parser.parse_args()
    revision=sp.check_output(['/usr/bin/git','-C',str(args.source),'rev-parse','HEAD'],text=True).strip()
    assert revision==REVISION, 'wrong Noctalia revision'
    assert not sp.check_output(['/usr/bin/git','-C',str(args.source),'status','--porcelain'],text=True), 'source is dirty'
    text=(args.source/'src/theme/builtin_palettes.cpp').read_text()
    text=text[text.index('.name = "Noctalia"'):]
    modes={}
    for mode in ('dark','light'):
        block=text[text.index('.'+mode+' ='):].split('.terminal =',1)[0]
        values=re.findall(r'\.(\w+)\s*=\s*hex\("(#[0-9a-fA-F]{6})"\)',block)
        assert len(values)==16, (mode,values)
        modes[mode]={FIELDS.get(key,key):value for key,value in values}
    with tempfile.TemporaryDirectory(prefix='puck-defaults-',dir='/tmp/puck-tests') as folder:
        root=Path(folder)
        binary=root/'defaults-probe'
        command=['/usr/bin/g++','-std=c++23','-O1','-ffunction-sections','-fdata-sections',
                 '-I'+str(args.source/'src'),'-I'+str(args.source/'lib'),
                 '-I'+str(args.source/'third_party/material_color_utilities'),
                 str(HERE/'defaults-probe.cpp'),*[str(args.source/'src/theme'/name) for name in
                 ('builtin_palettes.cpp','fixed_palette.cpp','color.cpp','contrast.cpp')],
                 '-Wl,--gc-sections','-o',str(binary)]
        sp.run(command,check=True,timeout=120)
        expanded=json.loads(sp.check_output([str(binary)],text=True,timeout=10))
        if not args.check: args.output.mkdir(parents=True,exist_ok=True)
        for mode in ('dark','light'):
            data=dict(version=1,enabled=True,mode=mode,**expanded[mode])
            assert len(data['colors'])==28
            assert all(re.fullmatch(r'#[0-9a-fA-F]{6}',value) for value in data['colors'].values())
            for key,value in modes[mode].items():
                assert data['colors'][key].lower()==value.lower(), (key,value,data['colors'][key])
            data['source']='noctalia-builtin-Noctalia@'+REVISION
            target=args.output/(mode+'.json')
            if args.check:
                assert json.loads(target.read_text())==data, 'bundled defaults differ from upstream: '+mode
            else:
                target.write_text(json.dumps(data,indent=2)+'\n')
            print(('Verified' if args.check else 'Generated and verified')+' Noctalia '+mode+
                  ' defaults (16 source roles, 28 expanded roles).')


if __name__=='__main__':
    main()
