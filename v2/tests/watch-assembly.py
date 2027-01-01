"""Offline unit checks for the optional watch assembly step; no Xcode or network."""
import ast
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import workspace


class WatchAssemblyTests(unittest.TestCase):
    def test_watch_step_is_mobile_opt_in_and_after_the_last_phone_patch(self):
        tree = ast.parse(Path(workspace.__file__).read_text())
        assemble = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == 'assemble')
        gates = [n for n in assemble.body if isinstance(n, ast.If) and any(
            isinstance(c, ast.Call) and isinstance(c.func, ast.Name) and c.func.id == 'add_watch'
            for c in ast.walk(n))]
        self.assertEqual(len(gates), 1)
        gate = gates[0]
        for mobile, switch, expected in [(False, '1', False), (True, '', False), (True, '0', False), (True, '1', True)]:
            with patch.dict(workspace.os.environ, {'HQ_WATCH': switch}):
                self.assertEqual(bool(eval(compile(ast.Expression(gate.test), '<gate>', 'eval'),
                                           {'mobile': mobile, 'os': workspace.os})), expected)
        text = Path(workspace.__file__).read_text()
        phone_patch_line = next(i for i, line in enumerate(text.splitlines(), 1)
                                if "'native/phone-prompt-suggestions.patch'" in line)
        self.assertLess(phone_patch_line, gate.lineno)
        # Dated changes and HQ-run Bot integration also precede the watch hooks.
        for step in ('apply_changes', 'own_bots'):
            self.assertLess(next(n.lineno for n in ast.walk(assemble) if isinstance(n, ast.Call)
                and isinstance(n.func, ast.Name) and n.func.id == step), gate.lineno)
        self.assertLess(gate.lineno, next(n.lineno for n in ast.walk(assemble) if isinstance(n, ast.Call)
            and isinstance(n.func, ast.Name) and n.func.id == 'write_strings'))

    def rig(self, root):
        base = root / 'v2'
        watch = base / 'native/watch'
        source = base / 'release/workspace/fixture'
        (watch / 'WatchApp/Assets.xcassets/AppIcon.appiconset').mkdir(parents=True)
        (watch / 'WatchApp/Probe.swift').write_text('struct Probe {}\n')
        (watch / 'WatchComplication').mkdir()
        (watch / 'WatchComplication/Probe.swift').write_text('struct ComplicationProbe {}\n')
        (source / 'App/Settings/AppIcon').mkdir(parents=True)
        (source / 'App/Settings/AppIcon/AppIconChoice.swift').write_text('')
        icons = source / 'App/Resources/Assets.xcassets/AppIcon.appiconset'
        icons.mkdir(parents=True)
        images = [{'filename': name + '.png', **({'appearances': [{'value': name}]} if name != 'light' else {})}
                  for name in ['light', 'dark', 'tinted']]
        (icons / 'Contents.json').write_text(json.dumps({'images': images}))
        for image in images: (icons / image['filename']).write_bytes(b'fictional icon fixture')
        return base, watch, source

    def test_copies_sources_applies_hooks_once_and_uses_this_builds_icons(self):
        with tempfile.TemporaryDirectory() as folder:
            base, watch, source = self.rig(Path(folder))
            with patch.object(workspace, 'BASE', base), patch.object(workspace, 'run') as apply, \
                    patch.object(workspace.subprocess, 'run') as resize:
                workspace.add_watch(source)
            self.assertEqual((source / 'WatchApp/Probe.swift').read_bytes(), (watch / 'WatchApp/Probe.swift').read_bytes())
            apply.assert_called_once_with('git', 'apply', '--directory=release/workspace/fixture',
                                          base / 'native/watch-app.patch', cwd=base)
            self.assertEqual(resize.call_count, 3)
            for call in resize.call_args_list:
                self.assertEqual(call.args[0][:4], ['/usr/bin/sips', '-z', '120', '120'])
                self.assertTrue(str(call.args[0][4]).startswith(str(source / 'App/Resources/Assets.xcassets')))
            self.assertEqual((source / 'WatchApp/Assets.xcassets/AppIcon.appiconset/watch-icon.png').read_bytes(),
                             (source / 'App/Resources/Assets.xcassets/AppIcon.appiconset/light.png').read_bytes())
            for look in ['light', 'dark', 'tint']:
                self.assertTrue((source / f'WatchComplication/Assets.xcassets/wc-AppIcon-{look}.imageset/Contents.json').is_file())

    def test_existing_phone_file_is_refused_before_any_copy_or_patch(self):
        with tempfile.TemporaryDirectory() as folder:
            base, _, source = self.rig(Path(folder))
            collision = source / 'WatchApp/Probe.swift'
            collision.parent.mkdir()
            collision.write_text('existing phone file')
            with patch.object(workspace, 'BASE', base), patch.object(workspace, 'run') as apply:
                with self.assertRaisesRegex(RuntimeError, 'WatchApp/Probe.swift'): workspace.add_watch(source)
            self.assertEqual(collision.read_text(), 'existing phone file')
            self.assertFalse((source / 'WatchApp/Assets.xcassets').exists())
            apply.assert_not_called()

    def test_existing_complication_catalog_is_refused(self):
        with tempfile.TemporaryDirectory() as folder:
            base, _, source = self.rig(Path(folder))
            (source / 'WatchComplication/Assets.xcassets').mkdir(parents=True)
            with patch.object(workspace, 'BASE', base), patch.object(workspace, 'run') as apply:
                with self.assertRaisesRegex(RuntimeError, 'WatchComplication/Assets.xcassets'): workspace.add_watch(source)
            apply.assert_not_called()

    def test_private_touch_diagnostic_is_not_in_the_watch_payload(self):
        watch = workspace.BASE / 'native/watch'
        for source in watch.rglob('*.swift'):
            self.assertNotIn('WatchTouchTest', source.read_text(), str(source))
            self.assertNotIn('WatchTouchRecorder', source.read_text(), str(source))


if __name__ == '__main__':
    unittest.main()
