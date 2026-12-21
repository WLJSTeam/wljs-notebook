let party;

core['CoffeeLiqueur`Extensions`API`Internal`captureCell'] = async (args, env) => {
  if (!window.electronAPI?.requestScreenshot) return false;
  const frame = document.getElementById(await interpretate(args[0], env));
  if (!frame) return false;
  frame.scrollIntoView({ behavior: "instant", block: "center" });
  // Give Chromium a paint between scrolling and Electron capturing the viewport.
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  const rect = frame.getBoundingClientRect();
  const width = Math.round(rect.width);
  const height = Math.round(rect.height);
  if (!width || !height) return false;
  return new Promise(resolve => window.electronAPI.requestScreenshot({
    x: Math.round(rect.left), y: Math.round(rect.top), width, height
  }, resolve));
};
core['CoffeeLiqueur`Extensions`CommandPalette`VFX`Internal`iMagicWand'] = async (args, env) => {
  const uid = interpretate(args[0], env);
  let doc = document.getElementById(uid);
  if (!doc) doc = document.getElementsByTagName(uid)[0];
  if (!doc) doc = document.body;

  if (!party) party = (await import('./index-C8NsNDs_.js').then(function (n) { return n.i; })).default;

  party.sparkles(doc, {
    // Specify further (optional) configuration here.
    count: party.variation.range(10, 60),
    speed: party.variation.range(50, 300),
  });
};
