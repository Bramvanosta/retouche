import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import vm from "node:vm";

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const manifest = JSON.parse(read("extension/manifest.json"));
const firefox = JSON.parse(read("extension/manifests/firefox.json"));
const safari = JSON.parse(read("extension/manifests/safari.json"));
const link = read("Packages/RetoucheCore/Sources/RetoucheCore/PageSnapshot.swift");

test("the extension's ID, which its key fixes, is the one the app lets in", () => {
  const digest = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex");
  const id = [...digest.slice(0, 32)].map((digit) => String.fromCharCode(97 + parseInt(digit, 16))).join("");
  assert.ok(link.includes(`chromiumExtensionID = "${id}"`));
  assert.ok(link.includes(`firefoxExtensionID = "${firefox.browser_specific_settings.gecko.id}"`));
});

test("the extension asks for the same things in every browser", () => {
  const own = ["key", "minimum_chrome_version", "browser_specific_settings", "background"];
  const shared = (one) => Object.fromEntries(Object.entries(one).filter(([key]) => !own.includes(key)));
  assert.deepEqual(shared(firefox), shared(manifest));
  // Safari's one more script wakes the extension, on the same sites.
  const [page, wake] = safari.content_scripts;
  assert.deepEqual(shared({ ...safari, content_scripts: [page] }), shared(manifest));
  assert.deepEqual([wake.js, wake.matches], [["wake.js"], page.matches]);
});

test("Safari's native part reaches the port the app listens on, and nothing else", () => {
  const [, port] = link.match(/portName = "([^"]+)"/);
  assert.ok(read("RetoucheApp/RetoucheSafari/SafariWebExtensionHandler.swift").includes(`portName = "${port}"`));
  const entitlements = read("RetoucheApp/RetoucheSafari/RetoucheSafari.entitlements");
  assert.deepEqual([...entitlements.matchAll(/<string>([^<]*)<\/string>/g)].map(([, value]) => value), [port]);
});

test("the window is measured in points, whatever the zoom and the browser", () => {
  const measure = (globals) => {
    const window = {};
    const context = vm.createContext({
      window, console: {}, addEventListener(type, listener) { if (type === "mousemove") globals.move = listener; }, Error,
      document: { title: "Invoices", body: { children: [] } }, location: { href: "http://localhost/" }, ...globals.page,
    });
    vm.runInContext(read("extension/page.js"), context);
    if (globals.mouse) globals.move(globals.mouse);
    const { outerWidth, outerHeight, offsetX, offsetY } = window.__retouche.snapshot(1.5);
    return [outerWidth, outerHeight, offsetX, offsetY].map(Math.round);
  };
  const page = { devicePixelRatio: 3, innerWidth: 800, innerHeight: 600 };
  // The same window at 30, 60, of 1200 × 990 points, its page 90 points below its top.
  assert.deepEqual(measure({
    page: { ...page, outerWidth: 1200, outerHeight: 990, screenX: 30, screenY: 60 },
    mouse: { screenX: 180, screenY: 300, clientX: 100, clientY: 100 },
  }), [1200, 990, 0, 90]);
  assert.deepEqual(measure({
    page: { ...page, outerWidth: 800, outerHeight: 660, screenX: 20, screenY: 40, mozInnerScreenX: 20, mozInnerScreenY: 100 },
  }), [1200, 990, 0, 90]);
});

test("without the user adding a site, the extension reaches this Mac's sites only", () => {
  const hosts = [...manifest.host_permissions, ...manifest.content_scripts.flatMap((script) => script.matches)];
  for (const host of hosts) assert.match(host, /^https?:\/\/(localhost|127\.0\.0\.1|\*\.localhost|\*\.test)\/\*$/);
  assert.deepEqual(manifest.permissions, ["nativeMessaging", "scripting", "alarms", "activeTab"]);
});

test("a page's errors are kept, the last twenty, and its own logging goes through", () => {
  const logged = [];
  const window = {};
  const context = vm.createContext({
    window, console: { error: (...values) => logged.push(values) }, addEventListener() {}, Error,
    document: { body: { children: [] } }, location: { href: "http://localhost/" },
    devicePixelRatio: 2, outerWidth: 1, outerHeight: 1, innerWidth: 1, innerHeight: 1,
  });
  vm.runInContext(read("extension/page.js"), context);
  for (let index = 0; index < 25; index += 1) context.console.error("Warning %s in %s", index, "List", new Error("x".repeat(600)));
  const { errors, elements } = window.__retouche.snapshot(1);
  assert.equal(logged.length, 25);
  assert.equal(errors.length, 20);
  assert.match(errors[0].message, /^Warning 5 in List Error: x+…$/);
  assert.equal(errors[0].message.length, 500);
  assert.equal(elements.length, 0);
});
