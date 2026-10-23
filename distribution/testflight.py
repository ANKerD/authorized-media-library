#!/usr/bin/env python3
"""Archive Bjorn Mobile and optionally upload it to App Store Connect."""
import argparse
import pathlib
import plistlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--upload', action='store_true', help='Upload the signed build to TestFlight')
    options = parser.parse_args()
    export_options = ROOT / 'distribution/testflight/ExportOptions.plist'
    assert plistlib.loads(export_options.read_bytes()).get('testFlightInternalTestingOnly') is True, 'Only internal TestFlight distribution is allowed'
    out = ROOT / 'dist/testflight'
    out.mkdir(parents=True, exist_ok=True)
    version = (ROOT / 'distribution/version.txt').read_text().strip()
    commit = subprocess.check_output(['git', 'rev-parse', '--short', 'HEAD'], cwd=ROOT, text=True).strip()
    build = subprocess.check_output(['git', 'rev-list', '--count', 'HEAD'], cwd=ROOT, text=True).strip()
    archive = out / 'Bjorn Mobile.xcarchive'
    command = ['xcodebuild', '-project', str(ROOT / 'ios/Bjorn Client/Bjorn Client.xcodeproj'),
               '-scheme', 'Bjorn Mobile', '-configuration', 'Release', '-destination', 'generic/platform=iOS',
               '-archivePath', str(archive), f'MARKETING_VERSION={version}', f'CURRENT_PROJECT_VERSION={build}',
               f'BJORN_COMMIT={commit}', '-allowProvisioningUpdates', 'archive']
    with (out / 'archive.log').open('w') as log:
        subprocess.run(command, cwd=ROOT, check=True, stdout=log, stderr=subprocess.STDOUT)
    app = archive / 'Products/Applications/Bjorn Mobile.app'
    for bundle in [app, app / 'PlugIns/Bjorn Share.appex']:
        info = plistlib.loads((bundle / 'Info.plist').read_bytes())
        assert info['CFBundleShortVersionString'] == version and info['CFBundleVersion'] == build, bundle
    assert (app / 'PrivacyInfo.xcprivacy').is_file(), 'Privacy manifest missing'
    if options.upload:
        with (out / 'upload.log').open('w') as log:
            subprocess.run(['xcodebuild', '-exportArchive', '-archivePath', str(archive),
                            '-exportPath', str(out / 'upload'), '-exportOptionsPlist',
                            str(ROOT / 'distribution/testflight/ExportOptions.plist'), '-allowProvisioningUpdates'],
                           check=True, stdout=log, stderr=subprocess.STDOUT)
        print('Uploaded to App Store Connect. Internal TestFlight only; no external beta review submission.')
    else:
        print(f'Signed archive ready: {archive}')


if __name__ == '__main__':
    main()
