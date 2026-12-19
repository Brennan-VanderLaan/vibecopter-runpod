#!/usr/bin/env python3
"""Verify the public build image's real toolchain; no engine or GPU claim."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import time

ROOT = Path('/opt/ef-build')
SDK_NAME = 'v22_clang-16.0.6-centos7'
SDK_ARCHIVE_SHA256 = 'ee7888e5e4209402c8d795fbec91a238ecd5de0d284422f77c5adfc0d15929be'


def sha(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(4 * 1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def run(argv):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise RuntimeError('toolchain command failed: ' + Path(argv[0]).name)
    return result.stdout.strip()


def verify(compile_smoke=True):
    started = time.monotonic()
    sdk = ROOT / 'sdk' / SDK_NAME
    target = sdk / 'x86_64-unknown-linux-gnu'
    compiler = target / 'bin/clang++'
    assert (ROOT / 'sdk-archive.sha256').read_text().strip() == SDK_ARCHIVE_SHA256
    version = run([str(compiler), '--version']).splitlines()[0]
    assert '16.0.6' in version, 'unexpected compiler version'
    result = dict(schema=1, role='build-test', revision=Path('/opt/vibecopter/image-revision').read_text().strip(),
                  sdk_name=SDK_NAME, sdk_archive_sha256=SDK_ARCHIVE_SHA256,
                  compiler_sha256=sha(compiler), sdk_root=str(sdk), compiler_version=version,
                  engine_baked=False, project_cache='cold')
    if compile_smoke:
        with tempfile.TemporaryDirectory(prefix='ef-build-smoke-') as temporary:
            path = Path(temporary)
            (path / 'test.cpp').write_text('int main(){return 0;}\n')
            run([str(compiler), '--target=x86_64-unknown-linux-gnu', '--sysroot=' + str(target),
                 '-fuse-ld=lld', str(path / 'test.cpp'), '-o', str(path / 'test')])
            run([str(path / 'test')])
        result['compile_and_execute'] = True
    result['elapsed_s'] = round(time.monotonic() - started, 3)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write-manifest', action='store_true')
    args = parser.parse_args()
    result = verify()
    if args.write_manifest:
        ROOT.mkdir(exist_ok=True)
        (ROOT / 'image.json').write_text(json.dumps(result, sort_keys=True, indent=2) + '\n')
    else:
        expected = json.loads((ROOT / 'image.json').read_text())
        for key in ('schema', 'role', 'revision', 'sdk_name', 'sdk_archive_sha256', 'compiler_sha256'):
            assert result[key] == expected[key], 'baked identity mismatch: ' + key
    print(json.dumps(result, sort_keys=True))


if __name__ == '__main__':
    main()
