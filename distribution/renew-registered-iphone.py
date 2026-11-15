#!/usr/bin/env python3
"""Renew only the registered Ad Hoc installation still managed by this Mac."""
import datetime
import argparse
import json
import pathlib
import plistlib
import ssl
import subprocess
import tempfile
import zipfile

from testflight_auth import authentication_arguments

ROOT = pathlib.Path(__file__).resolve().parents[1]
STATE = pathlib.Path.home() / 'Library/Application Support/Bjorn Mobile/registered-installation.json'


def validate_profile(bundle, device, now):
    profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', str(bundle / 'embedded.mobileprovision')], stderr=subprocess.DEVNULL))
    certificate = subprocess.check_output(['openssl', 'x509', '-inform', 'DER', '-noout', '-enddate'], input=profile['DeveloperCertificates'][0]).decode().strip().split('=', 1)[1]
    expiry = min(profile['ExpirationDate'].replace(tzinfo=datetime.timezone.utc), datetime.datetime.fromtimestamp(ssl.cert_time_to_seconds(certificate), datetime.timezone.utc))
    if (profile['TeamIdentifier'] != ['5CPG4K9HB5'] or device not in profile.get('ProvisionedDevices', [])
            or profile.get('LocalProvision') or profile['Entitlements'].get('get-task-allow', False)
            or expiry < now + datetime.timedelta(days=180)):
        raise RuntimeError('Refusing a development, unauthorized or short-lived iPhone profile')
    return expiry


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--force', action='store_true', help='Update the same registered installation before the renewal window')
    options = parser.parse_args()
    if not STATE.exists():
        return
    state = json.loads(STATE.read_text())
    now = datetime.datetime.now(datetime.timezone.utc)
    expiry = min(datetime.datetime.fromisoformat(state[key].replace('Z', '+00:00')) for key in ['profileExpiresAt', 'certificateExpiresAt'])
    archive = ROOT / 'dist/testflight/Bjorn Mobile.xcarchive'
    try:
        info = plistlib.loads((archive / 'Products/Applications/Bjorn Mobile.app/Info.plist').read_bytes())
        target_build = str(info['CFBundleVersion'])
        update_available = (info['CFBundleShortVersionString'] == (ROOT / 'distribution/version.txt').read_text().strip()
                            and int(target_build) > int(state.get('build', 0)))
    except (OSError, KeyError, ValueError, TypeError, plistlib.InvalidFileException):
        target_build, update_available = None, False
    if state.get('superseded') or (not options.force and not update_available and expiry - now > datetime.timedelta(days=60)):
        return
    if (not options.force and state.get('lastRenewalAttempt')
            and now - datetime.datetime.fromisoformat(state['lastRenewalAttempt']) < datetime.timedelta(days=1)
            and (not update_available or state.get('lastRenewalAttemptBuild') == target_build)):
        return
    with tempfile.TemporaryDirectory(prefix='bjorn-iphone-renewal-') as temporary:
        work = pathlib.Path(temporary)
        def device(command, output):
            subprocess.run(['xcrun', 'devicectl', '--timeout', '120', 'device', *command[:2], '--device', state['device'], '--json-output', str(work / output), *command[2:]], check=True)
            return json.loads((work / output).read_text())['result']
        def save():
            pending = STATE.with_suffix('.tmp')
            pending.write_text(json.dumps(state, indent=2) + '\n')
            pending.replace(STATE)
        apps = device(['info', 'apps', '--include-default-apps', '--bundle-id', state['bundleID']], 'apps.json')['apps']
        if len(apps) != 1 or apps[0]['url'] != state['bundleURL']:
            state['superseded'] = True
            save()
            print('Registered installation changed; direct replacement disabled.')
            return
        state['lastRenewalAttempt'] = now.isoformat()
        state['lastRenewalAttemptBuild'] = target_build
        save()
        def inventory():
            result = device(['info', 'files', '--domain-type', 'appDataContainer', '--domain-identifier', state['bundleID']], 'files.json')
            return {item['relativePath']: item['metadata']['size'] for item in result['files'] if item['relativePath'].startswith('Library/Application Support/AuthorizedMedia/') and not item['resources']['isDirectory']}
        before = inventory()
        options = work / 'ExportOptions.plist'
        options.write_bytes(plistlib.dumps({'method': 'release-testing', 'signingStyle': 'automatic', 'teamID': '5CPG4K9HB5', 'manageAppVersionAndBuildNumber': False}))
        subprocess.run(['xcodebuild', '-exportArchive', '-archivePath', str(ROOT / 'dist/testflight/Bjorn Mobile.xcarchive'), '-exportOptionsPlist', str(options), '-exportPath', str(work / 'export'), '-allowProvisioningUpdates', '-allowProvisioningDeviceRegistration', *authentication_arguments()], check=True, timeout=1800)
        with zipfile.ZipFile(next((work / 'export').glob('*.ipa'))) as package:
            package.extractall(work / 'payload')
        app, = (work / 'payload/Payload').glob('*.app')
        bundles = [app, app / 'PlugIns/Bjorn Share.appex']
        expires = min(validate_profile(bundle, state['device'], now) for bundle in bundles)
        info = plistlib.loads((app / 'Info.plist').read_bytes())
        if info['CFBundleIdentifier'] != state['bundleID']:
            raise RuntimeError('Unexpected iPhone application identifier')
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        device(['install', 'app', str(app)], 'install.json')
        apps = device(['info', 'apps', '--include-default-apps', '--bundle-id', state['bundleID']], 'apps.json')['apps']
        state.update(bundleURL=apps[0]['url'], build=info['CFBundleVersion'], version=info['CFBundleShortVersionString'], profileExpiresAt=expires.isoformat(), certificateExpiresAt=expires.isoformat())
        save()
        after = inventory()
        if any(after.get(path) != size for path, size in before.items()):
            raise RuntimeError('Offline media inventory changed; inspect the iPhone before further updates')
        print(f'Registered iPhone renewed until {expires.isoformat()}; offline media preserved.')


if __name__ == '__main__':
    main()
