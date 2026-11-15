#!/usr/bin/env python3
"""Archive Bjorn Mobile and optionally upload it to App Store Connect."""
import argparse
import datetime
import fcntl
import json
import pathlib
import plistlib
import subprocess

from testflight_auth import authentication_arguments

ROOT = pathlib.Path(__file__).resolve().parents[1]
STATE = pathlib.Path.home() / 'Library/Application Support/Bjorn Releases/testflight.json'


def save_state(state):
    temporary = STATE.with_suffix('.tmp')
    temporary.write_text(json.dumps(state, indent=2) + '\n')
    temporary.replace(STATE)


def next_upload(state):
    previous = state.get('lastUpload', {}).get('uploadedAt')
    return datetime.datetime.fromisoformat(previous.replace('Z', '+00:00')) + datetime.timedelta(days=7) if previous else datetime.datetime.min.replace(tzinfo=datetime.timezone.utc)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--upload', action='store_true', help='Upload the signed build to TestFlight')
    parser.add_argument('--scheduled', action='store_true', help='Publish when seven days have elapsed; renew the registered iPhone when needed')
    parser.add_argument('--refresh-device', action='store_true', help='Build and update the registered iPhone with a long-lived distribution profile')
    options = parser.parse_args()
    STATE.parent.mkdir(parents=True, exist_ok=True)
    with STATE.with_suffix('.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print('Another Bjorn iOS release is running; skipped.')
            return
        state = json.loads(STATE.read_text()) if STATE.exists() else {}
        now = datetime.datetime.now(datetime.timezone.utc)
        try:
            if not options.scheduled or now >= next_upload(state):
                publish(options.upload or options.scheduled, state)
            else:
                print(f'Next TestFlight upload: {next_upload(state).isoformat()}')
            if options.scheduled or options.refresh_device or options.upload:
                command = ['/usr/bin/python3', str(ROOT / 'distribution/renew-registered-iphone.py')]
                if options.refresh_device: command.append('--force')
                subprocess.run(command, check=True)
            state.pop('lastError', None)
            save_state(state)
        except Exception as error:
            state['lastError'] = {'at': now.isoformat(), 'message': str(error)}
            save_state(state)
            # A failed job must be visible without depending on Codex.
            subprocess.run(['/usr/bin/osascript', '-e', 'display notification "Falha na renovação iOS. Confira ~/Library/Logs/Bjorn Releases/testflight.log" with title "Bjorn"'], check=False)
            raise


def publish(upload, state):
    export_options = ROOT / 'distribution/testflight/ExportOptions.plist'
    if plistlib.loads(export_options.read_bytes()).get('testFlightInternalTestingOnly') is not True:
        raise RuntimeError('Only internal TestFlight distribution is allowed')
    authentication = authentication_arguments(required=upload)
    out = ROOT / 'dist/testflight'
    out.mkdir(parents=True, exist_ok=True)
    version = (ROOT / 'distribution/version.txt').read_text().strip()
    commit = subprocess.check_output(['git', 'rev-parse', '--short', 'HEAD'], cwd=ROOT, text=True).strip()
    count = int(subprocess.check_output(['git', 'rev-list', '--count', 'HEAD'], cwd=ROOT, text=True))
    build = str(max(count, int(state.get('lastReservedBuild', 0)) + 1, int(state.get('lastUpload', {}).get('build', 0)) + 1))
    # Reserve before upload so an interrupted run cannot reuse its build number.
    state['lastReservedBuild'] = int(build)
    save_state(state)
    archive = out / 'Bjorn Mobile.xcarchive'
    command = ['xcodebuild', '-project', str(ROOT / 'ios/Bjorn Client/Bjorn Client.xcodeproj'),
               '-scheme', 'Bjorn Mobile', '-configuration', 'Release', '-destination', 'generic/platform=iOS',
               '-archivePath', str(archive), '-derivedDataPath', str(out / 'derived-data'), f'MARKETING_VERSION={version}', f'CURRENT_PROJECT_VERSION={build}',
               f'BJORN_COMMIT={commit}', '-allowProvisioningUpdates', *authentication, 'archive']
    with (out / 'archive.log').open('w') as log:
        subprocess.run(command, cwd=ROOT, check=True, stdout=log, stderr=subprocess.STDOUT, timeout=7200)
    app = archive / 'Products/Applications/Bjorn Mobile.app'
    for bundle in [app, app / 'PlugIns/Bjorn Share.appex']:
        info = plistlib.loads((bundle / 'Info.plist').read_bytes())
        assert info['CFBundleShortVersionString'] == version and info['CFBundleVersion'] == build, bundle
    assert (app / 'PrivacyInfo.xcprivacy').is_file(), 'Privacy manifest missing'
    if upload:
        with (out / 'upload.log').open('w') as log:
            subprocess.run(['xcodebuild', '-exportArchive', '-archivePath', str(archive),
                            '-exportPath', str(out / 'upload'), '-exportOptionsPlist',
                            str(ROOT / 'distribution/testflight/ExportOptions.plist'), '-allowProvisioningUpdates', *authentication],
                           check=True, stdout=log, stderr=subprocess.STDOUT, timeout=7200)
        state['lastUpload'] = {'build': build, 'version': version, 'commit': commit,
                              'uploadedAt': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                              'status': 'UPLOAD_ACCEPTED', 'internalOnly': True}
        save_state(state)
        print('Uploaded to App Store Connect. Internal TestFlight only; no external beta review submission.')
    else:
        print(f'Signed archive ready: {archive}')


if __name__ == '__main__':
    main()
