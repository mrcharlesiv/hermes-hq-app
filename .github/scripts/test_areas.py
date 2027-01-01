import pathlib, sys, unittest
sys.path.insert(0, str(pathlib.Path(__file__).parent))
from areas import areas, checks, size
from label_pr import wanted


class Areas(unittest.TestCase):
    def test_each_part_of_the_repo(self):
        for path, area in {
            'v2/native/phone-tabs.patch': 'iPhone and iPad', 'v2/scripts/workspace.py': 'iPhone and iPad',
            'v2/tests/ios-regressions/A.swift': 'iPhone and iPad', 'v2/android/app/build.gradle.kts': 'Android',
            'v2/electron/main.ts': 'desktop', 'v2/src/store.ts': 'desktop', 'v2/package.json': 'desktop',
            'windows/README.md': 'Windows 1.x', 'App/AppModel.swift': 'original app', 'project.yml': 'original app',
            'ShareKit/A.swift': 'original app', 'Vendor/x.c': 'original app', 'v2/DESIGN.md': 'docs', 'README.md': 'docs',
            '.github/workflows/cla.yml': 'repo',
        }.items(): self.assertEqual(areas([path]), [area], path)
        self.assertEqual(areas(['v2/release-notes/next/a.json']), [])
        self.assertEqual(areas(['v2/src/shared/types.ts']), ['iPhone and iPad', 'desktop'])

    def test_size_ignores_generated_files(self):
        self.assertEqual(size([('v2/src/store.ts', 100), ('v2/package-lock.json', 9000), ('a.png', 0)]), 'S')
        self.assertEqual([size([('a.ts', n)]) for n in (101, 500, 1500, 1501)], ['M', 'M', 'L', 'XL'])

    def test_checks(self):
        self.assertEqual(checks(['v2/native/a.patch']), {'desktop': False, 'mobile': True, 'android': False})
        self.assertFalse(any(checks(['README.md']).values()))
        self.assertTrue(all(checks(['.github/workflows/checks.yml']).values()))

    def test_labels(self):
        self.assertEqual(wanted([{'filename': 'v2/src/store.ts', 'changes': 120},
                                 {'filename': 'docs/a.md', 'previous_filename': 'App/a.md', 'changes': 1}]),
                         {'area: desktop', 'area: docs', 'area: original app', 'size: M'})


if __name__ == '__main__': unittest.main()
