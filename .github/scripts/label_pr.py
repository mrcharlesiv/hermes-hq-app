#!/usr/bin/env python3
"""Label one pull request, or every open one: "area: ..." for the parts it touches and "size: S" to "size: XL".

  GH_TOKEN=... GITHUB_REPOSITORY=owner/name label_pr.py [NUMBER]
Other labels stay as they are. Stdlib only.
"""
import json, os, pathlib, sys, urllib.parse, urllib.request
sys.path.insert(0, str(pathlib.Path(__file__).parent))
from areas import areas, size

PREFIXES = ('area: ', 'size: ')


def api(method, path, body=None):
    request = urllib.request.Request(
        f"https://api.github.com/repos/{os.environ['GITHUB_REPOSITORY']}/{path}", method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={'Authorization': 'Bearer ' + os.environ['GH_TOKEN'], 'Accept': 'application/vnd.github+json'})
    with urllib.request.urlopen(request, timeout=30) as answer: return json.loads(answer.read() or 'null')


def pages(path):
    out, page = [], 1
    while rows := api('GET', f'{path}{"&" if "?" in path else "?"}per_page=100&page={page}'):
        out += rows; page += 1
        if len(rows) < 100: break
    return out


def wanted(files):
    """Labels for the files GitHub lists for a pull request."""
    names = [name for f in files for name in (f['filename'], f.get('previous_filename')) if name]
    return {'area: ' + a for a in areas(names)} | {'size: ' + size([(f['filename'], f['changes']) for f in files])}


def label(number):
    want = wanted(pages(f'pulls/{number}/files'))
    have = {row['name'] for row in pages(f'issues/{number}/labels')}
    if new := sorted(want - have): api('POST', f'issues/{number}/labels', {'labels': new})
    for old in have - want:
        if old.startswith(PREFIXES): api('DELETE', f'issues/{number}/labels/{urllib.parse.quote(old, safe="")}')
    print(f'#{number}: {", ".join(sorted(want))}')


if __name__ == '__main__':
    for n in [int(sys.argv[1])] if sys.argv[1:] else [p['number'] for p in pages('pulls?state=open')]: label(n)
