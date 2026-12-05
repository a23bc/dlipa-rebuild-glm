#!/usr/bin/env python3
"""Verify every resource hash declared by a sealed app or packaged IPA."""

import hashlib
import plistlib
import sys
import zipfile
from pathlib import Path, PurePosixPath


def verify(read):
    manifest = plistlib.loads(read('_CodeSignature/CodeResources'))
    verified = 0
    for table in ('files', 'files2'):
        entries = manifest.get(table)
        if not isinstance(entries, dict) or not entries:
            raise ValueError('missing resource table: ' + table)
        for name, entry in entries.items():
            path = PurePosixPath(name)
            if path.is_absolute() or '..' in path.parts:
                raise ValueError('invalid resource path: ' + name)
            data = read(name)
            hashes = entry if isinstance(entry, dict) else {'hash': entry}
            checked = False
            for key, algorithm in (('hash', 'sha1'), ('hash2', 'sha256')):
                if key not in hashes:
                    continue
                if hashlib.new(algorithm, data).digest() != hashes[key]:
                    raise ValueError('resource hash mismatch: ' + name)
                verified += 1
                checked = True
            if not checked:
                raise ValueError('resource has no supported hash: ' + name)
    return verified


def main(path):
    if path.is_dir():
        return verify(lambda name: (path / name).read_bytes())
    with zipfile.ZipFile(path) as archive:
        bad = archive.testzip()
        if bad:
            raise ValueError('ZIP CRC failed: ' + bad)
        suffix = '/_CodeSignature/CodeResources'
        manifests = [name for name in archive.namelist()
                     if name.startswith('Payload/') and name.endswith(suffix)]
        if len(manifests) != 1:
            raise ValueError('expected one sealed app in the IPA')
        prefix = manifests[0][:-len('_CodeSignature/CodeResources')]
        return verify(lambda name: archive.read(prefix + name))


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: check-bundle-resources.py <app-or-ipa>')
    try:
        count = main(Path(sys.argv[1]))
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        sys.exit('resource verification failed: ' + str(error))
    print('resource verification passed: ' + str(count) + ' hashes')
