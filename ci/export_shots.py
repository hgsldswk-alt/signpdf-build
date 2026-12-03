import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

LANGUAGES = ('en', 'zh-Hans', 'zh-Hant', 'ja')
SCENES = ('01-home', '02-editor', '03-export', '04-scan', '05-library')
EXPECTED = {f'store-{lang}-{scene}' for lang in LANGUAGES for scene in SCENES}
NAMES = re.compile(r'store-(?:en|zh-Hans|zh-Hant|ja)-\d{2}-[a-z]+')


def export_manifest(raw, output):
    current = {}

    def find(node):
        if isinstance(node, list):
            for value in node:
                find(value)
        elif isinstance(node, dict):
            if 'exportedFileName' in node:
                name = NAMES.search(str(node.get('suggestedHumanReadableName', '')))
                if name and name[0] in EXPECTED:
                    asset = (raw / node['exportedFileName']).resolve()
                    if not asset.is_relative_to(raw.resolve()) or not asset.is_file() or asset.suffix.lower() != '.png':
                        raise ValueError(f'Invalid attachment for {name[0]}')
                    if name[0] in current:
                        raise ValueError(f'Duplicate attachment: {name[0]}')
                    current[name[0]] = asset
            else:
                for value in node.values():
                    find(value)

    find(json.loads((raw / 'manifest.json').read_text(encoding='utf-8')))
    if missing := EXPECTED - current.keys():
        raise ValueError('Missing screenshots: ' + ', '.join(sorted(missing)))
    output.mkdir(parents=True, exist_ok=True)
    for name, asset in current.items():
        shutil.copy2(asset, output / f'{name}.png')


def main(result, output):
    with TemporaryDirectory(prefix='signpdf-shots-') as directory:
        raw = Path(directory)
        subprocess.run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', result,
                        '--output-path', str(raw)], check=True)
        export_manifest(raw, Path(output))
    print(f'Exported {len(EXPECTED)} screenshots to {output}')


if __name__ == '__main__':
    main(*sys.argv[1:])
