#!/usr/bin/env python3
"""Which parts of HQ a list of files touches, and how big the change is.

  areas.py checks BASE     # name=true/false for each group of checks, for a workflow's outputs
Import `areas`, `size` and `checks` to use the same rules elsewhere. Stdlib only.
"""
import re, subprocess, sys

RULES = [
    ('iPhone and iPad', r'v2/(native/|tests/ios|scripts/(workspace\.py|localization|ios-|check-mobile|check-phone))'),
    ('Android', r'v2/android/'),
    ('desktop', r'v2/(?!android/|native/|tests/ios|release-notes/|docs/|website/)(?!.*\.md$).'),
    ('Windows 1.x', r'windows/'),
    ('original app', r'(App|HermesKit|HomeWidgetsKit|LiveKit|NotificationService|Packages|Share[^/]*|TalkActivity[^/]*|Test[^/]*|UITests|Vendor)/|project[^/]*\.yml$|Package\.resolved$'),
    ('docs', r'docs/|v2/docs/|(.*/)?[^/]+\.md$'),
    ('repo', r'\.github/|scripts/'),
]
# Generated or copied files say nothing about how much there is to review.
NOT_COUNTED = re.compile(r'(^|/)(package-lock\.json|Package\.resolved|vendor/.*|.*-snapshots/.*)$|\.(png|jpe?g|svg|pdf|ttf|zip)$')


def areas(files):
    """The first rule that fits names each file's area. iPhone rules come before desktop: v2/scripts holds both."""
    found = {name for f in files for name in [next((n for n, r in RULES if re.match(r, f)), None)] if name}
    # Shared code in v2/src/shared is copied into the iPhone app.
    if any(f.startswith('v2/src/shared/') for f in files): found.add('iPhone and iPad')
    return [name for name, _ in RULES if name in found]


def size(changes):
    """`changes` is [(path, lines added + removed)]."""
    lines = sum(n for path, n in changes if not NOT_COUNTED.search(path))
    return next(label for label, most in (('S', 100), ('M', 500), ('L', 1500), ('XL', float('inf'))) if lines <= most)


def checks(files):
    """Checks to run. A change to the checks themselves runs all of them."""
    everything = any(re.match(r'\.github/(workflows/checks\.yml|scripts/areas\.py)$', f) for f in files)
    found = areas(files)
    return {'desktop': everything or 'desktop' in found,
            'mobile': everything or 'iPhone and iPad' in found,
            'android': everything or 'Android' in found or any(f.startswith('v2/src/fonts/') for f in files)}


if __name__ == '__main__':
    base = sys.argv[2]
    if not re.fullmatch(r'[0-9a-f]{40}|HEAD\^1', base): raise SystemExit('Give a full commit id.')
    names = subprocess.run(['git', 'diff', '--name-only', '--no-renames', '-z', base, 'HEAD', '--'],
                           capture_output=True, check=True, text=True).stdout.split('\0')
    for name, run in checks([n for n in names if n]).items(): print(f'{name}={str(run).lower()}')
