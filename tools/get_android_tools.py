"""Download official Android build inputs into work/, verifying repository SHA-1."""
import hashlib
import os
from pathlib import Path
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SDK = Path(os.environ.get('ANDROID_HOME', ROOT / 'work' / 'android-sdk')).resolve()
BASE = 'https://dl.google.com/android/repository/'
SDK.mkdir(parents=True, exist_ok=True)
with urllib.request.urlopen(BASE + 'repository2-1.xml', timeout=60) as response:
    tree = ET.fromstring(response.read())
packages = {p.attrib['path']: p for p in tree.findall('remotePackage')}
for package in ['platforms;android-35', 'build-tools;35.0.0']:
    destination = SDK.joinpath(*package.split(';'))
    if destination.exists():
        print('Already installed:', package, flush=True)
        continue
    archives = packages[package].find('archives').findall('archive')
    archive = next(a for a in archives if a.findtext('host-os') in (None, 'windows'))
    complete = archive.find('complete')
    url = BASE + complete.findtext('url')
    expected = complete.findtext('checksum').lower()
    target = SDK / (package.replace(';', '-') + '.zip')
    print('Downloading', url, flush=True)
    digest = hashlib.sha1()
    with urllib.request.urlopen(url, timeout=120) as response, target.open('wb') as output:
        while chunk := response.read(1024 * 1024):
            digest.update(chunk)
            output.write(chunk)
    if digest.hexdigest() != expected:
        raise RuntimeError('Repository checksum mismatch: ' + package)
    destination.mkdir(parents=True)
    with zipfile.ZipFile(target) as bundle:
        for member in bundle.infolist():
            parts = Path(member.filename).parts[1:]
            if not parts:
                continue
            final = destination.joinpath(*parts).resolve()
            if not final.is_relative_to(destination.resolve()):
                raise RuntimeError('Unsafe archive path')
            if member.is_dir():
                final.mkdir(parents=True, exist_ok=True)
            else:
                final.parent.mkdir(parents=True, exist_ok=True)
                with bundle.open(member) as source, final.open('wb') as output:
                    while chunk := source.read(1024 * 1024):
                        output.write(chunk)
    target.unlink()
    print('Verified and installed:', package, flush=True)
