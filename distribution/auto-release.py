#!/usr/bin/env python3
"""Publish pushed Bjorn application changes in the background on this Mac."""
import datetime
import fcntl
import json
import os
import pathlib
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
HOME = pathlib.Path.home()
STATE_DIR = HOME / 'Library/Application Support/Bjorn Releases'
STATE = STATE_DIR / 'auto-release.json'
LOG = HOME / 'Library/Logs/Bjorn Releases/auto-release.log'
AGENT = HOME / 'Library/LaunchAgents/com.andisodantas.bjorn-auto-release.plist'
LABEL = 'com.andisodantas.bjorn-auto-release'
LOCAL = STATE_DIR / 'local'


def run(*args, cwd=None, check=True, capture=False, **kwargs):
    if capture: kwargs['stdout'] = subprocess.PIPE
    return subprocess.run(list(map(str, args)), cwd=cwd or ROOT, check=check, text=True, **kwargs)


def git(*args, cwd=None):
    return run('git', *args, cwd=cwd, capture=True).stdout.strip()


def save(state):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    temp = STATE.with_suffix('.tmp')
    temp.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n')
    os.chmod(temp, 0o600)
    temp.replace(STATE)


def public_json(path):
    return json.loads((LOCAL / path.split('?', 1)[0].lstrip('/')).read_text())


def version(value):
    if not re.fullmatch(r'\d+\.\d+\.\d+', value): raise ValueError('Versão semântica inválida: ' + value)
    return tuple(map(int, value.split('.')))


def published_commit():
    published = public_json('/latest.json?auto-release=' + str(time.time_ns()))
    commit = published.get('commit', '')
    if not re.fullmatch(r'[0-9a-f]{7,40}', commit): raise RuntimeError('Manifesto público sem commit válido.')
    return git('rev-parse', '--verify', commit + '^{commit}')


def notify(message):
    run('osascript', '-e', 'display notification "' + message + '" with title "Bjorn"',
        check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def relevant(path):
    if path.endswith(('.md', '.txt')): return False
    return (path.startswith(('bjorn-server/', 'ios/', 'firetv/', 'chrome-extension/', 'distribution/site/'))
            or path.startswith('steamdeck/src/') or path in ('steamdeck/package.json', 'steamdeck/package-lock.json'))


def installed(name, release, build):
    info = pathlib.Path('/Applications') / (name + '.app/Contents/Info.plist')
    try:
        value = plistlib.loads(info.read_bytes())
        return value.get('CFBundleShortVersionString') == release and value.get('CFBundleVersion') == str(build)
    except (OSError, plistlib.InvalidFileException): return False


def server_ready(build):
    runtime = HOME / 'Library/Application Support/Bjorn Server/runtime'
    resources = pathlib.Path('/Applications/Bjorn Server.app/Contents/Resources')
    try:
        if (runtime / 'installed-build.txt').read_text().strip() != str(build): return False
        if any((runtime / name).read_bytes() != (resources / name).read_bytes() for name in ('core.py', 'daemon.py')): return False
        with urllib.request.urlopen('http://127.0.0.1:8082/api/admin/status', timeout=5) as response:
            return 'config' in json.load(response)
    except (OSError, ValueError): return False


def server_pid():
    result = run('lsof', '-nP', '-iTCP:8082', '-sTCP:LISTEN', '-t', check=False, capture=True)
    ids = result.stdout.split()
    if not ids: return None
    if len(ids) != 1: raise RuntimeError('Mais de um processo escuta a porta administrativa do Server.')
    pid = int(ids[0])
    command = run('ps', '-p', str(pid), '-o', 'args=', capture=True).stdout
    if '/Bjorn Server/runtime/daemon.py' not in command:
        raise RuntimeError('A porta administrativa pertence a outro processo; instalação adiada.')
    return pid


def server_busy(pid):
    if not pid: return False
    if run('pgrep', '-P', str(pid), '-f', 'ffmpeg|ffprobe|yt_dlp|yt-dlp|aria2c', check=False, capture=True).returncode == 0: return True
    try:
        with urllib.request.urlopen('http://127.0.0.1:8082/api/admin/status', timeout=5) as response:
            status = json.load(response)
        return (status.get('download', {}).get('state') in ('prefetching', 'downloading') or
                any(item.get('state') == 'downloading' for job in status.get('playlist_queue', []) for item in job.get('items', [])))
    except (OSError, ValueError): return True


def quit_app(bundle, name):
    executable = f'/Applications/{name}.app/Contents/MacOS/{name}'
    if run('pgrep', '-f', '-x', executable, check=False, capture=True).returncode:
        return
    run('osascript', '-e', f'tell application id "{bundle}" to quit')
    for _ in range(30):
        if run('pgrep', '-f', '-x', executable, check=False, capture=True).returncode: return
        time.sleep(1)
    raise RuntimeError('O aplicativo não encerrou; instalação adiada: ' + name)


def install_mac(name, release, build, work):
    server = name == 'Bjorn Server'
    if installed(name, release, build) and (not server or server_ready(build)): return True
    pid = server_pid() if server else None
    if server_busy(pid):
        print('Instalação do Server aguardando conclusão das tarefas em andamento.', flush=True)
        return False
    dmg = work / 'dist/installers' / (name + '-Apple-Silicon.dmg')
    with tempfile.TemporaryDirectory(prefix='bjorn-install-') as temp:
        mount = pathlib.Path(temp) / 'volume'
        run('hdiutil', 'attach', dmg, '-nobrowse', '-readonly', '-mountpoint', mount)
        try:
            app = mount / (name + '.app')
            info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
            if info.get('CFBundleShortVersionString') != release or info.get('CFBundleVersion') != str(build):
                raise RuntimeError('O instalador do Mac não corresponde à release.')
            run('codesign', '--verify', '--deep', '--strict', app)
            bundle = 'com.andisodantas.Bjorn-Server' if server else 'com.andisodantas.Bjorn-Desktop'
            try:
                quit_app(bundle, name)
                if server:
                    plist = HOME / 'Library/LaunchAgents/com.andisodantas.bjorn-server.plist'
                    run('launchctl', 'bootout', f'gui/{os.getuid()}', plist, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                if server and pid:
                    try: os.kill(pid, signal.SIGTERM)
                    except ProcessLookupError: pass
                    for _ in range(30):
                        if run('kill', '-0', str(pid), check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode: break
                        time.sleep(1)
                    else: raise RuntimeError('Daemon anterior não encerrou; instalação interrompida.')
                run('bash', mount / 'Instalar Bjorn.command', cwd=mount)
            finally:
                # Reopen the previous installation as well if the installer rolled back.
                if pathlib.Path('/Applications', name + '.app').is_dir():
                    run('open', '-a', pathlib.Path('/Applications', name + '.app'), check=False)
        finally:
            run('hdiutil', 'detach', mount, check=False)
    if not installed(name, release, build): raise RuntimeError('A versão instalada no Mac não foi confirmada: ' + name)
    if not server:
        executable = f'/Applications/{name}.app/Contents/MacOS/{name}'
        for _ in range(30):
            if run('pgrep', '-f', '-x', executable, check=False, capture=True).returncode == 0: return True
            time.sleep(1)
        raise RuntimeError('O Desktop atualizado não abriu após a instalação.')
    if server:
        for _ in range(90):
            if server_ready(build): return True
            time.sleep(2)
        raise RuntimeError('O daemon atualizado não respondeu após a instalação.')
    return True


def make_worktree(source):
    work = STATE_DIR / 'worktrees' / (source[:12] + '.noindex')
    if not work.exists():
        work.parent.mkdir(parents=True, exist_ok=True)
        run('git', 'worktree', 'add', '--detach', work, source)
    for name in ('firetv', 'distribution-cache.noindex', 'installers', 'sparkle', 'testflight'):
        link, target = work / 'dist' / name, ROOT / 'dist' / name
        if not link.exists() and not link.is_symlink(): link.symlink_to(target, target_is_directory=True)
    return work


def prepare(state):
    job = state['pending']
    work = make_worktree(job['source'])
    if 'commit' not in job:
        work_head = git('rev-parse', 'HEAD', cwd=work)
        allowed = {'distribution/version.txt', 'steamdeck/package.json', 'steamdeck/package-lock.json'}
        if work_head != job['source']:
            changes = set(git('diff', '--name-only', job['source'], work_head, cwd=work).splitlines())
            if (git('rev-parse', 'HEAD^', cwd=work) != job['source'] or not changes or not changes <= allowed
                    or not git('log', '-1', '--format=%s', cwd=work).startswith('Prepare Bjorn ')):
                raise RuntimeError('Checkout de release não corresponde ao commit solicitado.')
            current = (work / 'distribution/version.txt').read_text().strip()
        else:
            dirty = set(git('diff', '--name-only', cwd=work).splitlines()) | set(git('diff', '--cached', '--name-only', cwd=work).splitlines())
            if dirty - allowed: raise RuntimeError('Checkout isolado contém alterações inesperadas.')
            current = git('show', job['source'] + ':distribution/version.txt', cwd=work)
            published = state.get('last_success', {}).get('version', '0.0.0')
            if version(current) < version(published): raise RuntimeError('A versão local é anterior à publicada.')
            if version(current) == version(published):
                parts = list(version(current)); parts[-1] += 1
                current = '.'.join(map(str, parts))
                (work / 'distribution/version.txt').write_text(current + '\n')
                run('npm', 'version', current, '--no-git-tag-version', '--allow-same-version', '--prefix', 'steamdeck', cwd=work)
                run('git', 'add', 'distribution/version.txt', 'steamdeck/package.json', 'steamdeck/package-lock.json', cwd=work)
                run('git', '-c', 'core.hooksPath=/dev/null', 'commit', '-m', 'Prepare Bjorn ' + current, cwd=work)
            elif dirty:
                raise RuntimeError('Preparação anterior deixou alterações inesperadas na versão.')
        if json.loads((work / 'steamdeck/package.json').read_text())['version'] != current:
            raise RuntimeError('Versão do Deck não corresponde à versão da release.')
        job.update(commit=git('rev-parse', 'HEAD', cwd=work), version=current,
                   build=int(git('rev-list', '--count', 'HEAD', cwd=work)), work=str(work))
        save(state)
    commit = job['commit']
    if git('rev-parse', 'HEAD', cwd=work) != commit: raise RuntimeError('Checkout da release foi alterado.')
    if git('branch', '--show-current') != 'main': raise RuntimeError('Aguardando a branch main para preparar a release.')
    head = git('rev-parse', 'HEAD')
    if head == job['source'] and commit != head:
        run('git', 'merge', '--ff-only', commit)
    elif run('git', 'merge-base', '--is-ancestor', commit, 'HEAD', check=False, stdout=subprocess.DEVNULL).returncode:
        if (run('git', 'merge-base', '--is-ancestor', job['source'], 'HEAD', check=False, stdout=subprocess.DEVNULL).returncode == 0
                and head == git('rev-parse', 'refs/remotes/origin/main')):
            job.clear(); job.update(source=head, phase='prepare'); save(state)
            print('Novas mudanças enviadas; preparando a versão mais recente.', flush=True)
            return False
        raise RuntimeError('A branch mudou durante a preparação; alterações preservadas.')
    if run('git', 'merge-base', '--is-ancestor', commit, 'refs/remotes/origin/main', check=False, stdout=subprocess.DEVNULL).returncode:
        run('git', 'push', 'origin', commit + ':refs/heads/main')
    job['phase'] = 'publish'; save(state)
    return True


def publish(state):
    job = state['pending']; work = pathlib.Path(job['work'])
    try: public = public_json('/latest.json?auto-release=' + str(time.time_ns()))
    except (OSError, ValueError, subprocess.CalledProcessError): public = {}
    if public.get('version') != job['version'] or public.get('commit') != job['commit'][:7]:
        stamp = work / 'dist/release/build.json'
        try:
            record = json.loads(stamp.read_text())
            can_resume = all(record.get(k) == job[k] for k in ('version', 'build', 'commit')) and isinstance(record.get('sha256'), dict)
        except (OSError, ValueError): can_resume = False
        command = [sys.executable, 'distribution/release.py', '--publish']
        if can_resume: command.append('--skip-build')
        run(*command, cwd=work)
    manifest = public_json('/latest.json?auto-release=verify-' + str(time.time_ns()))
    if (manifest.get('version'), manifest.get('build'), manifest.get('commit')) != (job['version'], job['build'], job['commit'][:7]):
        raise RuntimeError('O manifesto público não corresponde à release.')
    for item in manifest['artifacts'].values():
        path = LOCAL / item['url'].removeprefix('/bjorn-releases/')
        if not path.is_file() or path.stat().st_size != item['size']:
            raise RuntimeError('Artefato local ausente ou incompleto: ' + str(path))
    job['phase'] = 'mac'; save(state)


def mobile(state):
    job = state['pending']; work = pathlib.Path(job['work'])
    phone = HOME / 'Library/Application Support/Bjorn Mobile/registered-installation.json'
    try: registered = json.loads(phone.read_text())
    except (OSError, ValueError): registered = {}
    try:
        current = (version(registered.get('version', '0.0.0')), int(registered.get('build', 0)))
        target = (version(job['version']), int(job['build']))
        already_newer = not registered.get('superseded') and current >= target
    except (ValueError, TypeError): already_newer = False
    if not already_newer:
        result = run(sys.executable, 'distribution/testflight.py', '--refresh-device', cwd=work, check=False)
        try: registered = json.loads(phone.read_text())
        except (OSError, ValueError): registered = {}
        if result.returncode: print('iPhone indisponível; renovação local tentará novamente.', flush=True)
    try:
        installed = not registered.get('superseded') and (version(registered.get('version', '0.0.0')), int(registered.get('build', 0))) >= (version(job['version']), int(job['build']))
    except (ValueError, TypeError): installed = False
    job['iphone'] = 'instalado' if installed else 'aguardando iPhone; renovação local ativa'
    job['phase'] = 'done'; save(state)


def process(state):
    job = state['pending']
    if job['phase'] == 'prepare' and not prepare(state): return False
    if job['phase'] == 'publish': publish(state)
    if job['phase'] == 'mac':
        for name in ('Bjorn Desktop', 'Bjorn Server'):
            if not install_mac(name, job['version'], job['build'], pathlib.Path(job['work'])): return False
        job['phase'] = 'mobile'; save(state)
    if job['phase'] == 'mobile': mobile(state)
    if job['phase'] == 'done':
        state['last_processed'] = job['commit']
        state['last_success'] = {k: job[k] for k in ('version', 'build', 'commit', 'iphone')}
        state['last_success']['completed_at'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
        state.pop('pending'); state.pop('error', None); state.pop('retry_after', None); state.pop('failures', None)
        save(state)
        print('Release concluída:', state['last_success'], flush=True)
        notify('Release local preparada. Confira o estado das instalações no Bjorn.')
    return True


def once():
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    with (STATE_DIR / 'auto-release.lock').open('a') as lock:
        try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print('Uma release automática já está em andamento.', flush=True); return
        state = json.loads(STATE.read_text()) if STATE.exists() else {'last_processed': None}
        if state.get('retry_after', 0) > time.time(): return
        try:
            job = state.get('pending', {})
            if job.get('phase') in {'prepare', 'publish'}:
                head = git('rev-parse', 'HEAD')
                source = job.get('source', head)
                try: local = public_json('/latest.json')
                except (OSError, ValueError): local = {}
                already_published = local.get('commit') == job.get('commit', '')[:7] and local.get('version') == job.get('version')
                if head != source and not already_published and head == git('rev-parse', 'refs/remotes/origin/main') and run('git', 'merge-base', '--is-ancestor', source, head, check=False, stdout=subprocess.DEVNULL).returncode == 0:
                    state['pending'] = {'source': head, 'phase': 'prepare'}
                    save(state)
            if 'pending' not in state:
                if git('branch', '--show-current') != 'main': return
                head = git('rev-parse', 'HEAD')
                if head != git('rev-parse', 'refs/remotes/origin/main'): return
                before = state.get('last_processed')
                if not before:
                    before = published_commit(); state['last_processed'] = before; save(state)
                if run('git', 'merge-base', '--is-ancestor', before, head, check=False, stdout=subprocess.DEVNULL).returncode:
                    raise RuntimeError('Histórico da branch mudou; nenhuma publicação automática iniciada.')
                changes = git('diff', '--name-only', before, head).splitlines()
                if not any(map(relevant, changes)):
                    if before != head: state['last_processed'] = head; save(state)
                    return
                state['pending'] = {'source': head, 'phase': 'prepare'}; save(state)
            if not process(state):
                state['retry_after'] = time.time() + 300; save(state)
        except Exception as error:
            state['failures'] = state.get('failures', 0) + 1
            state['error'] = str(error)
            state['retry_after'] = time.time() + min(3600, 60 * 2 ** min(state['failures'] - 1, 6))
            save(state)
            print('Falha na release automática:', error, flush=True)
            if state['failures'] == 1: notify('A release automática encontrou uma falha. Veja o log do Bjorn.')
            raise


def install_agent():
    if not STATE.exists(): save({'last_processed': None})
    LOG.parent.mkdir(parents=True, exist_ok=True); AGENT.parent.mkdir(parents=True, exist_ok=True)
    path = os.environ.get('PATH', '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin')
    value = {'Label': LABEL, 'ProgramArguments': ['/usr/bin/python3', str(ROOT / 'distribution/auto-release.py'), 'run'],
             'WorkingDirectory': str(ROOT), 'EnvironmentVariables': {'PATH': path, 'DEVELOPER_DIR': '/Applications/Xcode.app/Contents/Developer'},
             'ProcessType': 'Background', 'StandardOutPath': str(LOG), 'StandardErrorPath': str(LOG)}
    AGENT.write_bytes(plistlib.dumps(value)); domain = f'gui/{os.getuid()}'
    run('launchctl', 'bootout', domain, AGENT, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    run('launchctl', 'enable', f'{domain}/{LABEL}')
    run('launchctl', 'bootstrap', domain, AGENT)
    print('Serviço instalado:', AGENT)
    print('Estado:', STATE, '| Log:', LOG)


if __name__ == '__main__':
    command = sys.argv[1] if len(sys.argv) > 1 else 'status'
    if command == 'install': install_agent()
    elif command == 'run': once()
    elif command == 'status': print(STATE.read_text() if STATE.exists() else 'Serviço ainda não instalado.')
    elif command == 'wake':
        domain = f'gui/{os.getuid()}/{LABEL}'
        run('launchctl', 'print', domain, stdout=subprocess.DEVNULL)
        run('launchctl', 'kickstart', domain, check=False)
        print('Verificação de release solicitada em segundo plano.')
    elif command == 'retry':
        with (STATE_DIR / 'auto-release.lock').open('a') as lock:
            try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError: raise SystemExit('Uma release automática já está em andamento.')
            state = json.loads(STATE.read_text()); state.pop('retry_after', None); save(state)
        run('launchctl', 'kickstart', f'gui/{os.getuid()}/{LABEL}')
    else: raise SystemExit('Use: install, run, status, wake ou retry')
