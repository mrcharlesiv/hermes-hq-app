"""Read published OpenClaw protocol declarations without executing upstream code."""

import argparse
import json
import re
import sys
from urllib.request import urlopen

TAGS = "https://registry.npmjs.org/-/package/openclaw/dist-tags"
GITHUB = "https://api.github.com/repos/openclaw/openclaw"
RAW = "https://raw.githubusercontent.com/openclaw/openclaw"
BASELINE = "2026.10.2"
CHANNELS = {"latest": "2026.12.27", "extended-stable": "2026.11.36"}
REVIEWED = {
    "2026.10.2": "b8952d477f0c932d8ddc6da5c89cab5a169b6ff1",
    "2026.11.33": "72829c9f19d39b798a68fbd3d0a41d2fdfd6857c",
    "2026.11.34": "02100a9f4c5d7303a3c2bcf4cc29bb442bd1464c",
    "2026.11.35": "35f55d01f72398c0c0aeaf0f25ccb79c0a8815f2",
    "2026.11.36": "e90590a62a9844aa31c61d4c8d821f4d7256743a",
    "2026.12.12": "7ee53dbe2ecd10dd503a769da5d1395b4fa25e36",
    "2026.12.13": "f3484c090a2a9d18b6ab08360751fb5777898882",
    "2026.12.14": "2b74bd89eaeb454340f892c909d8c50dba9dff15",
    "2026.12.15": "5a832c27afe8ceb5d5b6b5c215d6f2199bf7d7a8",
    "2026.12.16": "012a4574c4f1eb233ebdcdf75fc0b4fcd9786c76",
    "2026.12.17": "db01929db97d6f868691ec17d4c3dd99125ca9da",
    "2026.12.18": "1cb84450d50ab14ed2bc8cdb3833eebf3a4d0da9",
    "2026.12.19": "52db31dfe20cd9f0021df2f2d87cd6956f94a407",
    "2026.12.20": "23b5b23cd946fc0ee2bdef0a5aed6b47a86b4ddd",
    "2026.12.21": "65b513ad40242d1357f02104f3d2a30d1681f6d6",
    "2026.12.22": "4c846a0888237bb5d255af8c4f21b62acf30b82e",
    "2026.12.23": "f21b3e01ff2dac6ced8f08fdf6cff23bbc95c108",
    "2026.12.24": "f9a7b8a84b707d0ec3de6156972f439587ad9ea0",
    "2026.12.25": "9de52b02b32bec5dba7fe025f22f37df2cfce903",
    "2026.12.26": "2272609b4932dfc1bf4c15f21f461d0b8bd059e0",
    "2026.12.27": "b93f6a2acf78c6d9ade22814545d6303f463cdae",
}
# Gateway declarations only. Keep HQ's additional device and confirmation checks.
SCOPES = {
    "operator.read": ["chat.history", "sessions.list", "projects.list", "config.get"],
    "operator.write": ["chat.send", "chat.abort", "projects.searchRemote", "projects.add", "sessions.github.confirm"],
    "operator.admin": ["config.patch", "projects.register"],
    "operator.approvals": ["approval.resolve", "exec.approval.resolve", "plugin.approval.resolve"],
    "operator.pairing": ["device.pair.approve"],
    "dynamic": ["sessions.create", "sessions.patch"],
}


def read(url):
    with urlopen(url, timeout=25) as response:
        return response.read().decode()


def stable(value):
    if not isinstance(value, str) or not re.fullmatch(r"20\d{2}\.\d{1,2}\.\d+", value):
        raise ValueError("Expected a stable OpenClaw tag")
    return value


def differences(protocol, descriptors, version=None):
    changes = []
    for name in ("PROTOCOL_VERSION", "MIN_CLIENT_PROTOCOL_VERSION"):
        values = re.findall(rf"^export const {name}\s*=\s*(\d+)\b", protocol, re.M)
        if values != ["4"]:
            changes.append(f"{name} expected 4, found {values}")
    source = re.sub(r"//[^\n]*|/\*.*?\*/", "", descriptors, flags=re.S)
    entries = re.findall(r'\[\s*"([^"]+)"\s*,\s*(?:"[^"]*"|null)\s*,\s*"([^"]+)"\s*,', source)
    for scope, methods in SCOPES.items():
        for name in methods:
            values = [actual for method, actual in entries if method == name]
            # The original HQ fixture predates the GitHub identity restriction.
            legacy_search = version == BASELINE and name == "projects.searchRemote"
            expected = "operator.read" if legacy_search else scope
            if values != [expected]:
                changes.append(f"{name} expected {expected}, found {values}")
    return changes


def check(version, fetch):
    tag = "v" + stable(version)
    sha = json.loads(fetch(f"{GITHUB}/commits/{tag}"))["sha"]
    if not re.fullmatch("[a-f0-9]{40}", sha):
        raise ValueError("Missing Git revision")
    if version in REVIEWED and REVIEWED[version] != sha:
        raise ValueError(f"Reviewed tag {tag} moved to {sha}")
    protocol = fetch(f"{RAW}/{sha}/packages/gateway-protocol/src/version.ts")
    descriptors = fetch(f"{RAW}/{sha}/src/gateway/methods/core-descriptors.ts")
    return sha, differences(protocol, descriptors, version)


def audit(versions, fetch=read):
    errors = (OSError, ValueError, TypeError, KeyError)
    result = 0
    pending = list(versions)
    if not pending:
        pending.extend([BASELINE, *CHANNELS.values()])
        try:
            tags = json.loads(fetch(TAGS))
        except errors as error:
            print(f"npm dist-tags unavailable. {error}", file=sys.stderr)
            result = 1
        else:
            for channel, previous in CHANNELS.items():
                try:
                    version = stable(tags[channel])
                    print(channel, version)
                    pending.append(version)
                    if version != previous:
                        print(channel, "changed from", previous)
                        result = result or 2
                except errors as error:
                    print(channel, error, file=sys.stderr)
                    result = 1
    for version in dict.fromkeys(pending):
        try:
            sha, changes = check(version, fetch)
            print(version, sha, "protocol and method scopes match" if not changes else changes)
            if changes or version not in REVIEWED:
                print(version, "requires review")
                result = result or 2
        except errors as error:
            print(version, error, file=sys.stderr)
            result = 1
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("versions", nargs="*", help="Stable versions without v. Defaults to reviewed and current channels.")
    sys.exit(audit(parser.parse_args().versions))
