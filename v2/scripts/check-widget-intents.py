#!/usr/bin/env python3
"""Check a Release iOS .app with embedded widgets: python3 scripts/check-widget-intents.py <app>."""
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import unittest


def section(binary, name):
    return subprocess.check_output(['xcrun', 'dyld_info', '-arch', 'arm64', '-section_bytes',
                                    '__TEXT', name, binary], text=True).splitlines()


def contents(lines):
    rows = [line.split(':', 1) for line in lines if line.startswith('0x')]
    return int(rows[0][0], 16), bytes.fromhex(' '.join(block for _, block in rows))


def reflection_names(bundle):
    binary = bundle / plistlib.loads((bundle / 'Info.plist').read_bytes())['CFBundleExecutable']
    debug = binary.with_name(binary.name + '.debug.dylib')
    if debug.exists():
        binary = debug
    start, strings = contents(section(binary, '__swift5_reflstr'))
    fields = section(binary, '__swift5_fieldmd')
    result = {}
    for intent in ('TileWidgetIntent', 'TasksWidgetIntent'):
        names = result[intent] = set()
        for i, line in enumerate(fields):
            if not line.endswith(intent + 'VMF:'):
                continue
            end = i + 1
            while end < len(fields) and fields[end].startswith('0x'):
                end += 1
            address, descriptor = contents(fields[i + 1:end])
            # Swift FieldDescriptor: 16-byte header, then variable-sized FieldRecords.
            # Each name is a signed displacement from the address of the reference itself.
            size, count = struct.unpack_from('<HI', descriptor, 10)
            if size < 12 or 16 + size * count > len(descriptor):
                raise ValueError(f'Invalid field descriptor for {intent}')
            for index in range(count):
                pointer = 16 + size * index + 8
                delta, = struct.unpack_from('<i', descriptor, pointer)
                offset = address + pointer + delta - start
                if delta and 0 <= offset < len(strings):
                    names.add(strings[offset:strings.index(b'\0', offset)])
    return result


class WidgetIntentTests(unittest.TestCase):
    def check_bundle(self, bundle):
        catalog = json.loads((bundle / 'Metadata.appintents/extract.actionsdata').read_bytes())
        names = reflection_names(bundle)
        for intent, key in [('TileWidgetIntent', 'tile'), ('TasksWidgetIntent', 'view')]:
            with self.subTest(intent=intent):
                self.assertIn(key, [p['name'] for p in catalog['actions'][intent]['parameters']])
                self.assertTrue(('_' + key).encode() in names[intent],
                                f'{bundle.name} lacks _{key} in Swift reflection metadata')

    def test_widget_extension(self):
        self.check_bundle(app / 'PlugIns/HermesHQTalkActivity.appex')

    def test_containing_app(self):
        self.check_bundle(app)


if __name__ == '__main__':
    app = Path(sys.argv.pop(1))
    unittest.main()
