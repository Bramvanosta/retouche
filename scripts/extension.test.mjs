import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import vm from "node:vm";

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const manifest = JSON.parse(read("extension/manifest.json"));

test("the extension's ID, which its key fixes, is the one the app lets in", () => {
  const digest = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex");
  const id = [...digest.slice(0, 32)].map((digit) => String.fromCharCode(97 + parseInt(digit, 16))).join("");
  assert.match(read("RetoucheApp/Retouche/Browser/BrowsersSettingsView.swift"), new RegExp(`extensionID = "${id}"`));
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
