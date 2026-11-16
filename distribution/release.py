#!/usr/bin/env python3
"""Build all supported targets, then publish immutable artifacts before update feeds."""
import argparse,datetime,fcntl,hashlib,json,os,pathlib,shutil,subprocess,zipfile,xml.etree.ElementTree as ET
ROOT=pathlib.Path(__file__).resolve().parents[1]
os.chdir(ROOT)
BASE='/bjorn-releases'
LOCAL=pathlib.Path.home()/'Library/Application Support/Bjorn Releases/local'
OUT=ROOT/'dist/release'
OUT.mkdir(parents=True,exist_ok=True)
def run(args,log=None,**kwargs):
    if log:
        with (OUT/log).open('w') as stream: return subprocess.run(args,check=True,stdout=stream,stderr=subprocess.STDOUT,**kwargs)
    return subprocess.run(args,check=True,**kwargs)
def capture(args): return subprocess.check_output(args,text=True).strip()
def digest(path):
    value=hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda:stream.read(1024*1024),b''): value.update(chunk)
    return value.hexdigest()
def upload(path,dest,immutable=False):
    target=LOCAL/dest
    target.parent.mkdir(parents=True,exist_ok=True)
    if immutable and target.exists():
        if digest(path)!=digest(target): raise SystemExit('Immutable artifact differs: '+dest)
        return
    temp=target.with_name(target.name+'.tmp')
    shutil.copyfile(path,temp); os.replace(temp,target)
def main():
    parser=argparse.ArgumentParser();parser.add_argument('--publish',action='store_true');parser.add_argument('--skip-build',action='store_true',help='Only use to retry publication of the current, verified build')
    options=parser.parse_args()
    version=(ROOT/'distribution/version.txt').read_text().strip()
    build=int(capture(['git','rev-list','--count','HEAD']))
    commit=capture(['git','rev-parse','HEAD'])
    if options.publish:
        dirty=capture(['git','status','--porcelain','--untracked-files=normal'])
        if dirty: raise SystemExit('Commit release sources before publishing')
    tools=ROOT/'dist/sparkle'
    if not (tools/'bin/sign_update').exists():
        tools.mkdir(parents=True,exist_ok=True)
        run(['curl','-fL','https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/Sparkle-2.10.0.tar.xz','-o',str(tools/'archive.tar.xz')])
        run(['tar','-xf',str(tools/'archive.tar.xz'),'-C',str(tools)])
    public_key=capture([str(tools/'bin/generate_keys'),'--account','Bjorn-releases','-p'])
    if public_key != '+oIf2IhCerlJdCEOWHVWnN2XdwndFfJf0pffXAuC7XY=': raise SystemExit('Release signing key missing or mismatched; do not rotate it implicitly')
    if not options.skip_build:
        if not (ROOT/'dist/firetv/debug.keystore').is_file(): raise SystemExit('Restore the existing Fire TV keystore before building; a new key would break installed updates')
        run(['bash','distribution/package-mac.sh'],'mac-build.log')
        run(['npm','ci','--prefix','steamdeck'],'deck-install.log')
        if json.loads((ROOT/'steamdeck/package.json').read_text())['version'] != version: raise SystemExit('Align steamdeck/package.json version before committing')
        run(['npm','run','package:linux','--','--publish','never'],'deck-build.log',cwd=ROOT/'steamdeck')
        java=ROOT/'dist/firetv/tools/jdk-17.0.20.1+1/Contents/Home'
        env=os.environ|{'JAVA_HOME':str(java),'ANDROID_HOME':str(ROOT/'dist/firetv/tools/sdk')}
        run(['./gradlew',':app:assembleDebug',f'-PbjornVersion={version}',f'-PbjornBuild={build}'],'firetv-build.log',cwd=ROOT/'firetv',env=env)
        run(['xcodebuild','-project','ios/Bjorn Client/Bjorn Client.xcodeproj','-scheme','Bjorn Mobile','-configuration','Release','-destination','generic/platform=iOS','-archivePath',str(OUT/'Bjorn Mobile.xcarchive'),'CODE_SIGNING_ALLOWED=NO',f'MARKETING_VERSION={version}',f'CURRENT_PROJECT_VERSION={build}',f'BJORN_COMMIT={commit[:7]}','archive'],'ios-build.log')
        archive=OUT/'Bjorn-Chrome.zip'
        with zipfile.ZipFile(archive,'w',zipfile.ZIP_DEFLATED) as z:
            for path in sorted((ROOT/'chrome-extension').rglob('*')):
                if path.is_file() and not path.name.startswith('.'): z.write(path,path.relative_to(ROOT/'chrome-extension'))
        run(['git','archive','--format=zip',f'--output={OUT/"Bjorn-Source.zip"}',commit])
    candidates={
        'server':ROOT/'dist/installers/Bjorn Server-Apple-Silicon.dmg',
        'client':ROOT/'dist/installers/Bjorn Desktop-Apple-Silicon.dmg',
        'deck':ROOT/f'steamdeck/dist/Bjorn-Deck-{version}-x86_64.AppImage',
        'firetv':ROOT/'dist/firetv/app/outputs/apk/debug/app-debug.apk',
        'chrome':OUT/'Bjorn-Chrome.zip',
        'source':OUT/'Bjorn-Source.zip'}
    for key,path in candidates.items():
        if not path.is_file() or path.stat().st_size==0: raise SystemExit('Missing artifact: '+str(path))
    fingerprints={key:digest(path) for key,path in candidates.items()}
    expected={'version':version,'build':build,'commit':commit,'sha256':fingerprints}
    if options.skip_build:
        try: stamp=json.loads((OUT/'build.json').read_text())
        except (OSError,ValueError): raise SystemExit('Missing build stamp; rebuild')
        if stamp!=expected: raise SystemExit('Artifacts do not match the recorded build; rebuild')
    else:
        temporary=OUT/'build.json.tmp';temporary.write_text(json.dumps(expected));temporary.replace(OUT/'build.json')
    prefix=f'releases/{version}/{build}'
    manifest={'version':version,'build':build,'commit':commit[:7],'publishedAt':datetime.datetime.now(datetime.timezone.utc).isoformat(),'ios':{'status':'Internal TestFlight only'},'artifacts':{}}
    for key,path in candidates.items():
        if not path.is_file() or path.stat().st_size==0: raise SystemExit(f'Missing artifact: {path}')
        name={'server':'Bjorn-Server-Apple-Silicon.dmg','client':'Bjorn-Desktop-Apple-Silicon.dmg','firetv':'Bjorn-Fire-TV.apk'}.get(key,path.name)
        dest=f'{prefix}/{name}'
        manifest['artifacts'][key]={'url':f'{BASE}/{dest}','size':path.stat().st_size,'sha256':fingerprints[key]}
        if options.publish:
            upload(path,dest,True)
    source=manifest['artifacts'].pop('source')
    source_manifest={'commit':commit[:7],'license':'MIT','url':source['url'],'size':source['size'],'sha256':source['sha256']}
    for key in ['server','client']:
        signature=capture([str(ROOT/'dist/sparkle/bin/sign_update'),'--account','Bjorn-releases','-p',str(candidates[key])])
        run([str(ROOT/'dist/sparkle/bin/sign_update'),'--account','Bjorn-releases','--verify',str(candidates[key]),signature])
        ET.register_namespace('sparkle','http://www.andymatuschak.org/xml-namespaces/sparkle')
        ns='{http://www.andymatuschak.org/xml-namespaces/sparkle}'
        rss=ET.Element('rss',{'version':'2.0'});channel=ET.SubElement(rss,'channel');ET.SubElement(channel,'title').text='Bjorn '+key
        item=ET.SubElement(channel,'item');ET.SubElement(item,'title').text=version
        ET.SubElement(item,ns+'minimumSystemVersion').text='26.0'
        artifact=manifest['artifacts'][key]
        ET.SubElement(item,'enclosure',{'url':artifact['url'],'length':str(artifact['size']),'type':'application/octet-stream',ns+'version':str(build),ns+'shortVersionString':version,ns+'edSignature':signature})
        feed=OUT/(key+'-appcast.xml');ET.ElementTree(rss).write(feed,encoding='utf-8',xml_declaration=True)
        if options.publish: upload(feed,f'updates/{key}/appcast.xml')
    latest=OUT/'latest.json';latest.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n')
    if options.publish:
        # electron-updater resolves relative URLs from this directory.
        upload(candidates['deck'],f'updates/deck/{candidates["deck"].name}')
        upload(ROOT/'steamdeck/dist/latest-linux.yml','updates/deck/latest-linux.yml')
        source_json=OUT/'source.json';source_json.write_text(json.dumps(source_manifest,ensure_ascii=False,indent=2)+'\n')
        upload(source_json,'source.json')
        upload(latest,'latest.json')
        upload(ROOT/'distribution/LEIA-ME.txt','LEIA-ME.txt')
        for path in (ROOT/'distribution/site').iterdir():
            if path.is_file(): upload(path,path.name)
        print('Distribuição local:',LOCAL)
    print(json.dumps(manifest,ensure_ascii=False,indent=2))
if __name__=='__main__':
    lockdir=pathlib.Path.home()/'Library/Application Support/Bjorn Releases'
    lockdir.mkdir(parents=True,exist_ok=True)
    with (lockdir/'publish.lock').open('a') as lock:
        try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: raise SystemExit('Another Bjorn publication is already running')
        main()
