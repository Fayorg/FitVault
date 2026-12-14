(function () {
  const repository = "Fayorg/FitVault";
  const api = "https://api.github.com/repos/" + repository + "/releases?per_page=30";
  const kinds = [
    { pattern: /^FitVault-[0-9][0-9A-Za-z.+-]*\.dmg$/, step: "Open the downloaded disk image." },
    { pattern: /^FitVault-[0-9][0-9A-Za-z.+-]*\.zip$/, step: "Open the downloaded zip file if your browser didn't unzip it." },
  ];

  function choose(releases) {
    const published = releases
      .filter((release) => !release.draft && !release.prerelease && release.published_at)
      .sort((a, b) => Date.parse(b.published_at) - Date.parse(a.published_at));
    for (const kind of kinds) {
      for (const release of published) {
        const asset = (release.assets || []).find((item) => item.state === "uploaded" && kind.pattern.test(item.name));
        if (asset) {
          return {
            version: release.tag_name.replace(/^v/, ""),
            url: asset.browser_download_url,
            step: kind.step,
          };
        }
      }
    }
    return null;
  }

  async function start() {
    const button = document.getElementById("download");
    const status = document.getElementById("status");
    const step = document.getElementById("step-open");
    try {
      const response = await fetch(api, { headers: { Accept: "application/vnd.github+json" } });
      if (!response.ok) {
        throw new Error("GitHub answered " + response.status);
      }
      const choice = choose(await response.json());
      if (!choice) {
        throw new Error("No release has a download yet");
      }
      button.href = choice.url;
      button.textContent = "Download FitVault " + choice.version;
      step.textContent = choice.step;
      status.textContent = "Your download of FitVault " + choice.version + " starts automatically. If it doesn't, use the button.";
      window.location.href = choice.url;
    } catch (error) {
      status.textContent = "Couldn't look up the latest version. The button opens the releases on GitHub: download the .dmg file of the newest one.";
    }
  }

  start();
})();
