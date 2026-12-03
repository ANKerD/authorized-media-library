#!/usr/bin/env python3
"""Build the public download page from the local distribution page."""
from pathlib import Path
import shutil
import sys

root = Path(__file__).resolve().parents[1]
out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
page = (root / 'site/index.html').read_text()
page = page.replace(' · <a href="latest.json">Versão e checksums</a>', '')
page = page.replace(' · <a href="LEIA-ME.txt">Guia em texto</a>', '')
page = page[:page.index('</main><script>')] + '</main><script>\n' + (Path(__file__).parent / 'releases.js').read_text() + '\n</script></body></html>\n'
(out / 'index.html').write_text(page)
shutil.copy(root / 'site/icon.png', out / 'icon.png')
