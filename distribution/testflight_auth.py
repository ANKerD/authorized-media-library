"""App Store Connect credentials shared by unattended iOS distribution commands."""
import json
import pathlib
import re
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]
CONFIG = pathlib.Path.home() / 'Library/Application Support/Bjorn Releases/app-store-connect.json'


def authentication_arguments(required=True):
    if not CONFIG.exists():
        if not required:
            return []
        raise RuntimeError(f'Configure the App Store Connect API key in {CONFIG}; Xcode login is not used for unattended uploads')
    credentials = json.loads(CONFIG.read_text())
    key_id = credentials['keyID']
    issuer = str(uuid.UUID(credentials['issuerID']))
    key = pathlib.Path(credentials['privateKeyPath']).expanduser().resolve(strict=True)
    if not re.fullmatch(r'[A-Z0-9]{10}', key_id):
        raise ValueError('Invalid App Store Connect key ID')
    if key.is_relative_to(ROOT):
        raise ValueError('Store the App Store Connect private key outside the repository')
    if not key.is_file() or key.stat().st_mode & 0o077:
        raise ValueError('App Store Connect private key must be a file readable only by its owner (chmod 600)')
    return ['-authenticationKeyPath', str(key), '-authenticationKeyID', key_id,
            '-authenticationKeyIssuerID', issuer]
