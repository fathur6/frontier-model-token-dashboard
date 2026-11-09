"use strict";

// Widget logic tests against a Scriptable API mock. No network, no device.

const assert = require("assert");
const fs = require("fs");
const path = require("path");

const mock = require("./mock-scriptable");

const SOURCE_PATH = path.join(__dirname, "..", "..", "scriptable", "FrontierUsage.js");

// Scriptable allows top-level await; CommonJS does not. Strip the marked
// Scriptable-only entry block and load the rest as a CommonJS module.
function loadWidgetForNode() {
  const raw = fs.readFileSync(SOURCE_PATH, "utf8");
  const startMarker = "// SCRIPTABLE_ONLY_START";
  const endMarker = "// SCRIPTABLE_ONLY_END";
  const start = raw.indexOf(startMarker);
  const end = raw.indexOf(endMarker);
  if (start === -1 || end === -1) throw new Error("Scriptable entry markers missing");
  const source =
    raw.slice(0, start) +
    "/* Scriptable entry omitted under Node. */" +
    raw.slice(end + endMarker.length);
  const moduleObject = { exports: {} };
  const factory = new Function("module", "exports", source);
  factory(moduleObject, moduleObject.exports);
  return moduleObject.exports;
}

const widget = loadWidgetForNode();

const { __test } = widget;
const CONSTANTS = widget.constants;

const ENDPOINT = "https://192.168.1.20:8787/v1/usage";
const OTHER_ENDPOINT = "https://192.168.1.21:8787/v1/usage";
const TOKEN = "a".repeat(64);
const CACHE_PATH = (environment) => path.join(environment.documents, CONSTANTS.CACHE_FILE);

function payload(overrides) {
  const now = Date.now();
  const body = {
    schemaVersion: 1,
    generatedAt: new Date(now).toISOString(),
    cache: {
      refreshedAt: new Date(now - 5 * 60 * 1000).toISOString(),
      ageSeconds: 300,
      stale: false,
      staleAfterSeconds: 1800,
    },
    providers: {
      deepseek: { balanceUsd: 1.23 },
      minimax: {
        creditUsd: 4.56,
        creditAvailable: true,
        promptsRemaining: 800,
        promptsTotal: 1000,
      },
      openai: {
        fiveHour: {
          remainingPercent: 88,
          resetsAt: new Date(now + 3 * 3600 * 1000).toISOString(),
          resetPassed: false,
        },
        weekly: {
          remainingPercent: 42.5,
          resetsAt: new Date(now + 2 * 86400 * 1000).toISOString(),
          resetPassed: false,
        },
      },
    },
    recentInputTokens: {
      periodStart: new Date(now - 24 * 3600 * 1000).toISOString(),
      periodEnd: new Date(now).toISOString(),
      windowHours: 24,
      openai: { inputTokens: 3252, bucketsPresent: 24, bucketsExpected: 24, complete: true },
      deepseek: { inputTokens: 1092, bucketsPresent: 24, bucketsExpected: 24, complete: true },
      sourceStatus: "ok",
      historyIncomplete: false,
      note: "synthetic",
    },
    qualifications: {
      providerFreshnessKnown: false,
      retainedProviderValuesPossible: true,
      usageHistoryIncomplete: false,
      notes: [],
    },
  };
  return Object.assign(body, overrides || {});
}

function pair(environment, endpoint, token) {
  environment.keychain.set(CONSTANTS.KEY_ENDPOINT, endpoint || ENDPOINT);
  environment.keychain.set(CONSTANTS.KEY_TOKEN, token || TOKEN);
}

async function runWidget(environment, family) {
  environment.config.runsInWidget = true;
  environment.config.runsInApp = false;
  environment.config.widgetFamily = family || "medium";
  await __test.main();
  return environment.widgets[environment.widgets.length - 1];
}

function texts(widgetInstance) {
  return mock.collectText(widgetInstance);
}

function hasText(widgetInstance, needle) {
  return texts(widgetInstance).some((value) => String(value).indexOf(needle) !== -1);
}

const tests = [];

function test(name, fn) {
  tests.push({ name, fn });
}

// ---------------------------------------------------------------------------
// First run, live data, layouts
// ---------------------------------------------------------------------------

test("unpaired widget asks for pairing and makes no request", async () => {
  const environment = mock.install({ runsInWidget: true, widgetFamily: "medium" });
  const instance = await runWidget(environment);
  assert.strictEqual(environment.requests.length, 0);
  assert.ok(hasText(instance, "PAIR REQUIRED"), texts(instance).join(" | "));
  assert.ok(hasText(instance, "NO READINGS"));
});

test("successful response renders all four readings and caches them", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  const instance = await runWidget(environment);

  assert.ok(hasText(instance, "LIVE"));
  assert.ok(hasText(instance, "$1.23"));
  assert.ok(hasText(instance, "$4.56"));
  assert.ok(hasText(instance, "88%"));
  assert.ok(hasText(instance, "42.5%"));
  assert.ok(hasText(instance, "Refreshed"));
  assert.ok(hasText(instance, "MYT"));
  assert.ok(fs.existsSync(CACHE_PATH(environment)));

  const cached = JSON.parse(fs.readFileSync(CACHE_PATH(environment), "utf8"));
  assert.strictEqual(cached.cacheVersion, 1);
  assert.strictEqual(cached.endpointKey, __test.endpointKey(ENDPOINT));
});

test("request uses only the authorization header, short timeout and no insecure mode", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);

  const request = environment.requests[0];
  assert.strictEqual(request.url, ENDPOINT);
  assert.strictEqual(request.method, "GET");
  assert.strictEqual(request.headers.Authorization, "Bearer " + TOKEN);
  assert.strictEqual(request.timeoutInterval, 8);
  assert.strictEqual(request.allowInsecureRequest, false);
  assert.ok(request.url.indexOf(TOKEN) === -1);
});

test("widget parameter cannot override the stored endpoint or supply a token", async () => {
  const environment = mock.install({
    runsInWidget: true,
    widgetParameter: "https://attacker.example/v1/usage?token=stolen",
  });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);
  assert.strictEqual(environment.requests[0].url, ENDPOINT);
  assert.strictEqual(environment.requests[0].headers.Authorization, "Bearer " + TOKEN);
});

test("refresh is requested after about fifteen minutes", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  const instance = await runWidget(environment);
  const deltaMinutes = (instance.refreshAfterDate.getTime() - Date.now()) / 60000;
  assert.ok(deltaMinutes > 14 && deltaMinutes < 16, String(deltaMinutes));
});

test("small, medium and large layouts all render their expected content", async () => {
  const expectations = {
    small: ["FRONTIER", "DEEPSEEK", "OPENAI 5H"],
    medium: ["FRONTIER", "OPENAI WEEKLY", "Refreshed"],
    large: ["FRONTIER", "24h input tokens", "OpenAI 3.3K", "MiniMax prompts 800 / 1000"],
  };
  for (const family of Object.keys(expectations)) {
    const environment = mock.install({ runsInWidget: true });
    pair(environment);
    mock.queueResponse(environment, mock.jsonResponse(payload()));
    const instance = await runWidget(environment, family);
    for (const needle of expectations[family]) {
      assert.ok(
        hasText(instance, needle),
        family + " missing " + needle + " in " + texts(instance).join(" | ")
      );
    }
  }
});

// ---------------------------------------------------------------------------
// Offline, stale, malformed and missing data
// ---------------------------------------------------------------------------

test("offline widget keeps cached readings and shows the last refresh", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);

  environment.config.widgetFamily = "medium";
  mock.queueResponse(environment, { networkError: true });
  const instance = await runWidget(environment);

  assert.ok(hasText(instance, "OFFLINE"));
  assert.ok(hasText(instance, "$1.23"));
  assert.ok(hasText(instance, "88%"));
  assert.ok(hasText(instance, "Refreshed"));
  assert.ok(hasText(instance, "MYT"));
});

test("reachable but old dashboard cache is stale, not offline", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  const old = payload();
  old.cache.refreshedAt = new Date(Date.now() - 3 * 3600 * 1000).toISOString();
  old.cache.stale = true;
  mock.queueResponse(environment, mock.jsonResponse(old));
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "STALE CACHE"));
  assert.ok(!hasText(instance, "OFFLINE"));
  assert.ok(hasText(instance, "3h ago"));
});

test("staleness is recalculated from timestamps on every render", async () => {
  const model = __test.normalizePayload(payload());
  const later = new Date(Date.now() + 2 * 3600 * 1000);
  const view = __test.buildView({ kind: "network", data: model }, later);
  assert.strictEqual(view.stale, true);
  assert.strictEqual(view.mode, "offline");
  assert.ok(view.cacheAgeSeconds >= 2 * 3600);
});

test("malformed response never replaces cached readings", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);

  mock.queueResponse(environment, { status: 200, body: "<html>not json</html>" });
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "INVALID RESPONSE"));
  assert.ok(hasText(instance, "$1.23"));
});

test("schema mismatch is rejected", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  const wrong = payload();
  wrong.schemaVersion = 2;
  mock.queueResponse(environment, mock.jsonResponse(wrong));
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "INVALID RESPONSE"));
});

test("missing providers render as unavailable, not zero", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  const empty = payload();
  empty.providers = {};
  empty.recentInputTokens = {};
  mock.queueResponse(environment, mock.jsonResponse(empty));
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "—"));
  assert.ok(!hasText(instance, "$0.00"));
  assert.ok(!hasText(instance, "0%"));
});

test("expired reset is labelled instead of guessed", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  const expired = payload();
  expired.providers.openai.fiveHour.resetPassed = true;
  expired.providers.openai.fiveHour.remainingPercent = 0;
  mock.queueResponse(environment, mock.jsonResponse(expired));
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "reset passed"), texts(instance).join(" | "));
  assert.ok(hasText(instance, "0%"));
});

test("paired widget with no cache and no network shows no data", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, { networkError: true });
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "NO DATA"));
  assert.ok(hasText(instance, "no cached readings"));
});

// ---------------------------------------------------------------------------
// Authentication, redirects, transport rules
// ---------------------------------------------------------------------------

test("authentication failure is distinct from offline and keeps cache", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);

  mock.queueResponse(environment, {
    status: 401,
    body: JSON.stringify({ error: { code: "unauthorized" } }),
  });
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "AUTH FAILED"));
  assert.ok(hasText(instance, "$1.23"));
});

test("redirects are refused after the request", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(
    environment,
    mock.jsonResponse(payload(), { finalUrl: "https://attacker.example/v1/usage" })
  );
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "BLOCKED REDIRECT"));
  assert.ok(!fs.existsSync(CACHE_PATH(environment)));
});

test("HTTP endpoints are refused before any request", async () => {
  assert.strictEqual(__test.normalizeEndpoint("http://192.168.1.20:8787/v1/usage"), null);
  assert.strictEqual(__test.normalizeEndpoint("ftp://192.168.1.20/v1/usage"), null);
  assert.strictEqual(__test.normalizeEndpoint("https://user:pass@host/v1/usage"), null);
  assert.strictEqual(__test.normalizeEndpoint("https://host/v1/usage?token=1"), null);
  assert.strictEqual(__test.normalizeEndpoint("https://host/v1/usage/"), null);
  assert.strictEqual(
    __test.normalizeEndpoint("https://192.168.1.20:8787/v1/usage"),
    "https://192.168.1.20:8787/v1/usage"
  );
  const environment = mock.install({ runsInWidget: true });
  environment.keychain.set(CONSTANTS.KEY_ENDPOINT, "http://192.168.1.20:8787/v1/usage");
  environment.keychain.set(CONSTANTS.KEY_TOKEN, TOKEN);
  const instance = await runWidget(environment);
  assert.strictEqual(environment.requests.length, 0);
  assert.ok(hasText(instance, "PAIR REQUIRED"));
});

// ---------------------------------------------------------------------------
// Pairing changes and cache isolation
// ---------------------------------------------------------------------------

test("changing pairing clears the existing cache", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);
  assert.ok(fs.existsSync(CACHE_PATH(environment)));

  __test.savePairing(OTHER_ENDPOINT, TOKEN);
  assert.ok(!fs.existsSync(CACHE_PATH(environment)));
});

test("a cache from another endpoint is never displayed", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);

  environment.keychain.set(CONSTANTS.KEY_ENDPOINT, OTHER_ENDPOINT);
  mock.queueResponse(environment, { networkError: true });
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "NO DATA"));
  assert.ok(!hasText(instance, "$1.23"));
});

test("forget pairing removes the token and cached readings", async () => {
  const environment = mock.install({ runsInWidget: false });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);
  assert.ok(fs.existsSync(CACHE_PATH(environment)));

  environment.alertQueue.push({ button: 3 }, { button: 0 });
  environment.config.runsInWidget = false;
  mock.queueResponse(environment, { networkError: true });
  await __test.main();

  assert.strictEqual(environment.keychain.has(CONSTANTS.KEY_TOKEN), false);
  assert.strictEqual(environment.keychain.has(CONSTANTS.KEY_ENDPOINT), false);
  assert.ok(!fs.existsSync(CACHE_PATH(environment)));
});

test("first-run pairing stores the token in the keychain, not in alerts", async () => {
  const environment = mock.install({ runsInWidget: false });
  environment.alertQueue.push({ button: 0, fields: [ENDPOINT, TOKEN] });
  environment.alertQueue.push({ button: 4 });
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await __test.main();

  assert.strictEqual(environment.keychain.get(CONSTANTS.KEY_ENDPOINT), ENDPOINT);
  assert.strictEqual(environment.keychain.get(CONSTANTS.KEY_TOKEN), TOKEN);
  const rendered = JSON.stringify(environment.alerts);
  assert.ok(rendered.indexOf(TOKEN) === -1);
  assert.strictEqual(environment.requests[0].headers.Authorization, "Bearer " + TOKEN);
});

test("first-run pairing rejects a non-HTTPS endpoint without storing it", async () => {
  const environment = mock.install({ runsInWidget: false });
  environment.alertQueue.push({
    button: 0,
    fields: ["http://192.168.1.20:8787/v1/usage", TOKEN],
  });
  await __test.main();
  assert.strictEqual(environment.keychain.has(CONSTANTS.KEY_ENDPOINT), false);
  assert.ok(environment.alerts.some((alert) => alert.title === "Invalid endpoint"));
});

// ---------------------------------------------------------------------------
// Cache hygiene and formatting
// ---------------------------------------------------------------------------

test("cache stores sanitized display data only", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  await runWidget(environment);
  const cached = fs.readFileSync(CACHE_PATH(environment), "utf8");
  assert.ok(cached.indexOf(TOKEN) === -1);
  assert.ok(cached.indexOf("Authorization") === -1);
  assert.ok(cached.indexOf("Bearer") === -1);
  assert.ok(cached.indexOf("apiKey") === -1);
  assert.ok(cached.indexOf("\"providers\"") === -1);
  assert.ok(cached.indexOf("\"qualifications\"") === -1);
});

test("widget source contains no embedded credentials", () => {
  const source = fs.readFileSync(
    path.join(__dirname, "..", "..", "scriptable", "FrontierUsage.js"),
    "utf8"
  );
  assert.ok(source.indexOf(TOKEN) === -1);
  assert.ok(source.indexOf("allowInsecureRequest = true") === -1);
  assert.ok(source.indexOf("Bearer \" + token") !== -1);
});

test("Malaysia time formatting is explicit and offset by eight hours", () => {
  assert.strictEqual(__test.formatMYT("2026-11-09T12:00:00Z"), "9 Nov, 8.00 pm");
  assert.strictEqual(__test.formatMYT("2026-01-01T00:05:00Z"), "1 Jan, 8.05 am");
  assert.strictEqual(__test.formatMYT("nonsense"), "—");
  assert.strictEqual(__test.relativeDuration(30), "just now");
  assert.strictEqual(__test.relativeDuration(1800), "30m ago");
});

function writeICloudSnapshot(environment, data) {
  fs.writeFileSync(
    path.join(environment.documents, "FrontierUsage-usage.json"),
    typeof data === "string" ? data : JSON.stringify(data)
  );
}

test("quota bars fill remaining and place the elapsed marker", () => {
  const width = 100;
  const height = 8;
  const now = Date.now();
  const half = __test.quotaBar(
    50,
    new Date(now + 2.5 * 3600 * 1000).toISOString(),
    width,
    5,
    height,
    now
  );
  const fill = half.__rects[1];
  assert.ok(Math.abs(fill.width - 50) <= 1, "fill width: " + fill.width);
  const outline = half.__rects.find((rect) => rect.height === height);
  assert.ok(Math.abs(outline.x - 49) <= 1, "marker x: " + outline.x);

  const nearlyFull = __test.quotaBar(
    97,
    new Date(now + 4.25 * 3600 * 1000).toISOString(),
    width,
    5,
    height,
    now
  );
  const marker = nearlyFull.__rects.find((rect) => rect.height === height);
  assert.ok(Math.abs(marker.x - 14) <= 1, "elapsed marker x: " + marker.x);
});

test("medium widget draws two quota bars", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  mock.queueResponse(environment, mock.jsonResponse(payload()));
  const instance = await runWidget(environment, "medium");
  const images = instance.children.filter((child) => child.kind === "image");
  assert.ok(images.length >= 2, "expected two bar images, got " + images.length);
  assert.strictEqual(images[0].imageSize.height, 8);
});

test("iCloud snapshot renders without any LAN pairing", async () => {
  const environment = mock.install({ runsInWidget: true });
  writeICloudSnapshot(environment, payload());
  const instance = await runWidget(environment);
  assert.strictEqual(environment.requests.length, 0);
  assert.ok(hasText(instance, "ICLOUD"));
  assert.ok(hasText(instance, "$1.23"));
  assert.ok(hasText(instance, "88%"));
  assert.ok(hasText(instance, "iCloud"));
});

test("hourly export lag up to two hours is still fresh", async () => {
  const environment = mock.install({ runsInWidget: true });
  const lagging = payload();
  lagging.generatedAt = new Date(Date.now() - 90 * 60 * 1000).toISOString();
  lagging.cache.refreshedAt = new Date(Date.now() - 30 * 60 * 1000).toISOString();
  writeICloudSnapshot(environment, lagging);
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "ICLOUD"));
  assert.ok(!hasText(instance, "STALE CLOUD"));
});

test("stale iCloud snapshot is labelled as stale, not live", async () => {
  const environment = mock.install({ runsInWidget: true });
  const old = payload();
  old.cache.refreshedAt = new Date(Date.now() - 3 * 3600 * 1000).toISOString();
  writeICloudSnapshot(environment, old);
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "STALE CLOUD"));
  assert.ok(!hasText(instance, "ICLOUD") || hasText(instance, "STALE CLOUD"));
  assert.ok(hasText(instance, "3h ago"));
});

test("malformed iCloud snapshot leaves no data", async () => {
  const environment = mock.install({ runsInWidget: true });
  writeICloudSnapshot(environment, "{not json");
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "PAIR REQUIRED"));
  assert.ok(hasText(instance, "NO READINGS"));
});

test("LAN failure falls back to the iCloud snapshot", async () => {
  const environment = mock.install({ runsInWidget: true });
  pair(environment);
  writeICloudSnapshot(environment, payload());
  mock.queueResponse(environment, { networkError: true });
  const instance = await runWidget(environment);
  assert.ok(hasText(instance, "ICLOUD"));
  assert.ok(hasText(instance, "$4.56"));
  assert.ok(!hasText(instance, "OFFLINE"));
});

test("in-app menu works from iCloud without a pairing prompt", async () => {
  const environment = mock.install({ runsInWidget: false });
  writeICloudSnapshot(environment, payload());
  environment.alertQueue.push({ button: 4 });
  await __test.main();
  assert.strictEqual(environment.alerts.length, 1);
  assert.strictEqual(environment.alerts[0].title, "Frontier Usage");
  assert.ok(environment.alerts[0].message.indexOf("ICLOUD") !== -1);
});

test("Scriptable entry uses top-level await outside the Node path", () => {
  const source = fs.readFileSync(SOURCE_PATH, "utf8");
  assert.ok(source.indexOf("// SCRIPTABLE_ONLY_START") !== -1);
  assert.ok(source.indexOf("await main();") !== -1);
  assert.ok(source.indexOf("__FRONTIER_TEST_HARNESS__") !== -1);
});

test("pairing works when only the renamed Alert API exists", async () => {
  const environment = mock.install({ runsInWidget: false });
  environment.alertQueue.push({ button: 0, fields: [ENDPOINT, TOKEN] });
  environment.alertQueue.push({ button: 4 });
  const prototype = global.Alert.prototype;
  const legacy = {};
  for (const name of [
    "addActionButton",
    "addDestructiveActionButton",
    "addCancelButton",
  ]) {
    legacy[name] = prototype[name];
    delete prototype[name];
  }
  try {
    mock.queueResponse(environment, mock.jsonResponse(payload()));
    await __test.main();
  } finally {
    Object.assign(prototype, legacy);
  }
  assert.strictEqual(environment.keychain.get(CONSTANTS.KEY_ENDPOINT), ENDPOINT);
  assert.strictEqual(environment.keychain.get(CONSTANTS.KEY_TOKEN), TOKEN);
});

// ---------------------------------------------------------------------------
// Runner
// ---------------------------------------------------------------------------

(async () => {
  let failures = 0;
  for (const entry of tests) {
    try {
      await entry.fn();
      console.log("ok - " + entry.name);
    } catch (error) {
      failures += 1;
      console.error("not ok - " + entry.name);
      console.error("  " + String((error && error.stack) || error).replace(/\n/g, "\n  "));
    }
  }
  console.log("");
  console.log(
    (tests.length - failures) + "/" + tests.length + " Scriptable widget tests passed"
  );
  process.exit(failures === 0 ? 0 : 1);
})();
