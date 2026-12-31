"""Exercise the shipped binary check without an SDK or a simulator."""
import json
from pathlib import Path
import plistlib
import runpy
import struct
import tempfile
import unittest
from unittest.mock import patch


class FieldTests(unittest.TestCase):
    def test_only_the_intent_field_counts(self):
        check = runpy.run_path(str(Path(__file__).with_name('check-widget-intents.py')))['WidgetIntentTests']
        for bundle in ('App.app', 'Widget.appex'):
            for broken in (None, 'tile', 'view'):
                for debug in (False, True):
                    with self.subTest(bundle=bundle, broken=broken, debug=debug), tempfile.TemporaryDirectory() as root:
                        path = Path(root) / bundle
                        catalog = path / 'Metadata.appintents'
                        catalog.mkdir(parents=True)
                        (path / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': 'Demo'}))
                        image = path / ('Demo.debug.dylib' if debug else 'Demo')
                        image.touch()
                        actions, fields = {}, []
                        for intent, key, addr, name in [('TileWidgetIntent', 'tile', 128, 512),
                                                       ('TasksWidgetIntent', 'view', 192, 518)]:
                            actions[intent] = {'parameters': [{'name': key}]}
                            record = struct.pack('<10xHI8xi', 12, 1, 0 if broken == key else name - addr - 24)
                            fields.extend([f'_$s4Demo{intent}VMF:', f'{addr:#x}: {record.hex()}'])
                        (catalog / 'extract.actionsdata').write_text(json.dumps({'actions': actions}))

                        def dump(command, **kwargs):
                            self.assertEqual(command[-1], image)
                            if command[-2] == '__swift5_fieldmd':
                                return '\n'.join(fields)
                            return '0x200: 5f74696c65005f7669657700'  # Both strings remain present.

                        with patch('subprocess.check_output', dump):
                            if broken:
                                with self.assertRaisesRegex(AssertionError, '_' + broken):
                                    check().check_bundle(path)
                            else:
                                check().check_bundle(path)


if __name__ == '__main__':
    unittest.main()
