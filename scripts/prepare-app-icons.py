#!/usr/bin/env python3
"""Regenerate the checked-in icon resources used by the IPA build."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / 'app/DLiPARebuild/Assets.xcassets'
ICONS = ASSETS / 'AppIcon.appiconset'
RESOURCES = ROOT / 'app/DLiPARebuild/Resources'


def run(*args):
    return subprocess.check_output([str(arg) for arg in args], text=True, stderr=subprocess.STDOUT)


def asset_names(path):
    # actool packs small renditions into generated ZZZZPackedAsset atlases;
    # their storage entries are not additional named source assets.
    return {item['Name'] for item in json.loads(run('xcrun', 'assetutil', '--info', path))
            if item.get('Name') and item.get('AssetType') != 'PackedImage'}


def write_if_changed(path, data):
    if path.is_symlink():
        raise RuntimeError('Refusing to overwrite an icon symlink: ' + str(path))
    if path.is_file() and path.read_bytes() == data:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + '.icon-update-part')
    temporary.write_bytes(data)
    if path.exists():
        temporary.chmod(path.stat().st_mode & 0o777)
    temporary.replace(path)


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', nargs='?', type=Path, default=ICONS / 'icon-1024.png')
args = parser.parse_args()
source = args.source.resolve()
if not source.is_file():
    parser.error('Source PNG does not exist: ' + str(source))
source_sha256 = hashlib.sha256(source.read_bytes()).hexdigest()

env = dict(os.environ)
if not env.get('DEVELOPER_DIR'):
    for candidate in (Path('/Applications/Xcode.app'), Path('/Applications/Xcode_26.6.app'), Path.home() / 'Downloads/Xcode.app'):
        if (candidate / 'Contents/Developer/usr/bin/actool').is_file():
            os.environ['DEVELOPER_DIR'] = str(candidate / 'Contents/Developer')
            break
run('xcrun', '--find', 'actool')
old_car = RESOURCES / 'Assets.car'
if old_car.is_file():
    names = asset_names(old_car)
    if names - {'AppIcon'}:
        raise RuntimeError('Assets.car contains non-icon assets; review before replacing it')

stamp = datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S%fZ')
work = ROOT / 'build/local-ios/icon-assets' / stamp
catalog = work / 'Assets.xcassets'
staged = catalog / 'AppIcon.appiconset'
compiled = work / 'compiled'
staged.mkdir(parents=True)
compiled.mkdir()
(catalog / 'Contents.json').write_bytes((ASSETS / 'Contents.json').read_bytes())

images = []
for idiom, points, scales in (
    ('iphone', 20, (2, 3)), ('iphone', 29, (2, 3)),
    ('iphone', 40, (2, 3)), ('iphone', 60, (2, 3)),
    ('ipad', 20, (1, 2)), ('ipad', 29, (1, 2)),
    ('ipad', 40, (1, 2)), ('ipad', 76, (1, 2)),
    ('ipad', 83.5, (2,)), ('ios-marketing', 1024, (1,)),
):
    for scale in scales:
        pixels = int(points * scale)
        filename = 'icon-' + str(pixels) + '.png'
        if not (staged / filename).exists():
            run('sips', '-z', pixels, pixels, source, '--out', staged / filename)
        images.append({'idiom': idiom, 'size': f'{points}x{points}', 'scale': f'{scale}x', 'filename': filename})
manifest = {'images': images, 'info': {'author': 'xcodegen', 'version': 1}}
(staged / 'Contents.json').write_text(json.dumps(manifest, indent=2) + '\n')

output = run('xcrun', 'actool', '--compile', compiled, '--platform', 'iphoneos',
             '--minimum-deployment-target', '15.0', '--target-device', 'iphone',
             '--target-device', 'ipad', '--app-icon', 'AppIcon',
             '--output-partial-info-plist', work / 'icon-info.plist',
             '--output-format', 'human-readable-text', '--notices', '--warnings',
             '--compress-pngs', catalog)
(work / 'actool.log').write_text(output)
if not (compiled / 'Assets.car').is_file():
    raise RuntimeError('No Assets.car was generated; refusing to leave the old compiled icon in place')
new_names = asset_names(compiled / 'Assets.car')
if new_names != {'AppIcon'}:
    raise RuntimeError('Unexpected compiled asset names: ' + repr(new_names))
with (work / 'icon-info.plist').open('rb') as stream:
    generated_info = plistlib.load(stream)
with (ROOT / 'app/DLiPARebuild/Info.plist').open('rb') as stream:
    app_info = plistlib.load(stream)
for key in ('CFBundleIcons', 'CFBundleIcons~ipad'):
    if generated_info.get(key) != app_info.get(key):
        raise RuntimeError('Generated icon metadata differs at ' + key + '; inspect ' + str(work / 'icon-info.plist'))

# Older iOS fallback lookups can request a loose 3x icon even when the CAR
# contains that rendition. Keep the iPhone 7 Plus path explicit.
if not (compiled / 'AppIcon60x60@3x.png').is_file():
    run('sips', '-z', 180, 180, source, '--out', compiled / 'AppIcon60x60@3x.png')
for path in staged.iterdir():
    write_if_changed(ICONS / path.name, path.read_bytes())
for path in compiled.iterdir():
    if path.suffix in {'.png', '.car'}:
        write_if_changed(RESOURCES / path.name, path.read_bytes())
report = {
    'source': str(source),
    'source_sha256': source_sha256,
    'source_sizes': sorted(int(p.stem.split('-')[1]) for p in staged.glob('*.png')),
    'compiled_resources': sorted(p.name for p in compiled.iterdir()),
    'work': str(work),
}
(work / 'report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
print(json.dumps(report, ensure_ascii=False, indent=2))
