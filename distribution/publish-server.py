#!/usr/bin/env python3
"""Publish only the Mac server without changing other platforms' releases."""
import hashlib
import json
import subprocess
import xml.etree.ElementTree as ET

import release


def main():
    release.ACCOUNT, billing_id = release.load_release_config()
    billing = json.loads(release.capture(['gcloud', 'billing', 'projects', 'describe', release.PROJECT,
                                          f'--account={release.ACCOUNT}', '--format=json']))
    if not billing.get('billingEnabled') or not billing['billingAccountName'].endswith('/' + billing_id):
        raise SystemExit('Unexpected billing account; publication stopped')
    version = (release.ROOT / 'distribution/version.txt').read_text().strip()
    build = release.capture(['git', 'rev-list', '--count', 'HEAD'])
    commit = release.capture(['git', 'rev-parse', '--short', 'HEAD'])
    key = release.ROOT / 'dist/sparkle/bin/generate_keys'
    sign = release.ROOT / 'dist/sparkle/bin/sign_update'
    if not sign.is_file():
        sign.parent.parent.mkdir(parents=True, exist_ok=True)
        archive = sign.parent.parent / 'sparkle.tar.xz'
        release.run(['curl', '-fL', 'https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/Sparkle-2.10.0.tar.xz', '-o', str(archive)])
        release.run(['tar', '-xf', str(archive), '-C', str(sign.parent.parent)])
    if release.capture([str(key), '--account', 'Bjorn-releases', '-p']) != '+oIf2IhCerlJdCEOWHVWnN2XdwndFfJf0pffXAuC7XY=':
        raise SystemExit('Existing Sparkle tools or signing key are missing or mismatched')
    release.run(['bash', 'distribution/package-mac.sh', 'server'], 'mac-server-build.log')
    dmg = release.ROOT / 'dist/installers/Bjorn Server-Apple-Silicon.dmg'
    name = f'releases/{version}/{build}/Bjorn-Server-Apple-Silicon.dmg'
    artifact = {'url': f'{release.BASE}/{name}', 'size': dmg.stat().st_size,
                'sha256': hashlib.sha256(dmg.read_bytes()).hexdigest(), 'version': version,
                'build': int(build), 'commit': commit}
    signature = release.capture([str(sign), '--account', 'Bjorn-releases', '-p', str(dmg)])
    release.run([str(sign), '--account', 'Bjorn-releases', '--verify', str(dmg), signature])
    ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
    ET.register_namespace('sparkle', ns[1:-1])
    rss = ET.Element('rss', {'version': '2.0'})
    channel = ET.SubElement(rss, 'channel')
    ET.SubElement(channel, 'title').text = 'Bjorn server'
    item = ET.SubElement(channel, 'item')
    ET.SubElement(item, 'title').text = version
    ET.SubElement(item, ns + 'minimumSystemVersion').text = '26.0'
    ET.SubElement(item, 'enclosure', {'url': artifact['url'], 'length': str(artifact['size']),
        'type': 'application/octet-stream', ns + 'version': build, ns + 'shortVersionString': version,
        ns + 'edSignature': signature})
    feed = release.OUT / 'server-appcast.xml'
    ET.ElementTree(rss).write(feed, encoding='utf-8', xml_declaration=True)
    # Immutable uploads fail closed on a retry that rebuilds different bytes.
    existing = subprocess.run(['gcloud', 'storage', 'cat', f'{release.BUCKET}/{name}',
                               f'--account={release.ACCOUNT}'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if existing.returncode == 0:
        if hashlib.sha256(existing.stdout).hexdigest() != artifact['sha256']:
            raise SystemExit('Immutable server artifact already exists with different bytes')
    else:
        release.upload(dmg, name, True)
    # Preserve every other platform and use a generation precondition to avoid lost updates.
    latest_uri = f'{release.BUCKET}/latest.json'
    meta = json.loads(release.capture(['gcloud', 'storage', 'objects', 'describe', latest_uri,
                                       f'--account={release.ACCOUNT}', '--format=json']))
    latest = json.loads(release.capture(['gcloud', 'storage', 'cat', latest_uri, f'--account={release.ACCOUNT}']))
    latest['artifacts']['server'] = artifact
    path = release.OUT / 'latest-server.json'
    path.write_text(json.dumps(latest, ensure_ascii=False, indent=2) + '\n')
    release.run(['gcloud', 'storage', 'cp', str(path), latest_uri, f'--account={release.ACCOUNT}',
                 '--quiet', '--cache-control=public,max-age=300', f'--if-generation-match={meta["generation"]}'])
    release.upload(feed, 'updates/server/appcast.xml')
    print(f'Published Bjorn Server {version} build {build} ({commit})')


if __name__ == '__main__':
    main()
