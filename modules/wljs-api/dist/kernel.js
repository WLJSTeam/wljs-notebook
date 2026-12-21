let party;

core['CoffeeLiqueur`Extensions`API`Internal`captureCell'] = async (args, env) => {
  if (!window.electronAPI?.requestScreenshot) return false;
  const frame = document.getElementById(await interpretate(args[0], env));
  if (!frame) return false;
  const screenshot = area => new Promise(resolve => window.electronAPI.requestScreenshot(area, resolve));
  const before = frame.getBoundingClientRect();
  frame.scrollIntoView({ behavior: "instant", block: "center" });
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  let rect = frame.getBoundingClientRect();
  if (rect.top !== before.top || rect.left !== before.left) {
    // Electron's first readback can use the pre-scroll surface. Discard a one-pixel
    // capture and give the compositor time to present the new viewport.
    await screenshot({ x: 0, y: 0, width: 1, height: 1 });
    await new Promise(resolve => setTimeout(resolve, 100));
    rect = frame.getBoundingClientRect();
  }
  const width = Math.round(rect.width);
  const height = Math.round(rect.height);
  if (!width || !height) return false;
  return screenshot({
    x: Math.round(rect.left), y: Math.round(rect.top), width, height
  });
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
