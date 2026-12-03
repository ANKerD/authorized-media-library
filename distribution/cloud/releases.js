const patterns = {
  server: /^Bjorn-Server-Apple-Silicon\.dmg$/,
  client: /^Bjorn-Desktop-Apple-Silicon\.dmg$/,
  deck: /^Bjorn-Deck-.*-x86_64\.AppImage$/,
  firetv: /^Bjorn-Fire-TV\.apk$/,
  chrome: /^Bjorn-Chrome\.zip$/,
  source: /^Bjorn-Source\.zip$/,
};
const fields = { ...Object.fromEntries([...document.querySelectorAll('[data-artifact]')].map(el => [el.dataset.artifact, el])), source: document.getElementById('source-download') };
fetch('https://api.github.com/repos/ANKerD/authorized-media-library/releases?per_page=100', {cache: 'no-cache'})
  .then(response => { if (!response.ok) throw Error(); return response.json(); })
  .then(releases => {
    const published = releases.filter(release => !release.draft && !release.prerelease);
    document.getElementById('release').textContent = published.length ? 'VERSÕES PUBLICADAS NO GITHUB' : 'Nenhuma release publicada no GitHub.';
    for (const [key, el] of Object.entries(fields)) {
      const release = published.find(item => item.assets.some(asset => patterns[key].test(asset.name)));
      const asset = release?.assets.find(item => patterns[key].test(item.name));
      el.replaceChildren();
      if (!asset) { el.textContent = 'Nenhum download publicado.'; continue; }
      const url = new URL(asset.browser_download_url);
      if (url.protocol !== 'https:' || url.hostname !== 'github.com') throw Error();
      const link = document.createElement('a');
      link.className = 'download';
      link.href = url.href;
      link.textContent = key === 'source' ? 'Baixar código-fonte' : 'Baixar';
      link.setAttribute('aria-label', `${link.textContent} ${el.closest('article').querySelector('h2').textContent}`);
      const size = document.createElement('span');
      size.className = 'size';
      size.textContent = `${(asset.size / 1048576).toFixed(1)} MB · ${release.tag_name}`;
      link.append(size);
      el.append(link);
    }
  }).catch(() => {
    document.getElementById('release').textContent = 'Não foi possível consultar o GitHub. Tente novamente.';
    for (const el of Object.values(fields)) if (!el.querySelector('a')) el.textContent = 'Não foi possível consultar o download.';
  });
