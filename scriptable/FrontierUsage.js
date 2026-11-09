// Variables used by Scriptable.
// These must be the first lines in the file.
// icon-color: gray; icon-glyph: chart.bar;
//
// Frontier Usage - Home Screen widget for the Frontier Model Token Dashboard.
//
// Reads the Mac companion's read-only HTTPS API. The widget token is stored in
// the iOS Keychain and is only ever sent in the Authorization header. Provider
// credentials never reach this script.
//
// Install: copy to Scriptable, run once in the app to pair, then add a
// Scriptable widget. See docs/local-widget/README.md in the dashboard repo.

const SCHEMA_VERSION = 1;
const CACHE_VERSION = 1;
const KEY_ENDPOINT = "frontier-usage.endpoint";
const KEY_TOKEN = "frontier-usage.token";
const CACHE_FILE = "frontier-usage-cache.json";
const ICLOUD_FILE = "FrontierUsage-usage.json";
const REQUEST_TIMEOUT_SECONDS = 8;
const MAX_RESPONSE_BYTES = 65536;
const DEFAULT_STALE_AFTER_SECONDS = 1800;
// The snapshot is exported hourly; allow two hours before the bridge is stale.
const ICLOUD_MAX_AGE_SECONDS = 7200;
const REFRESH_MINUTES = 15;

const COLOR_BACKGROUND = "#000000";
const COLOR_PRIMARY = "#FFFFFF";
const COLOR_SECONDARY = "#9A9A9A";
const COLOR_TERTIARY = "#6E6E6E";
const COLOR_SEPARATOR = "#3A3A3A";

const MONTHS = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun",
  "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

const ENDPOINT_PATTERN =
  /^https:\/\/(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?)(?::([0-9]{1,5}))?\/v1\/usage$/;
const TOKEN_PATTERN = /^[A-Za-z0-9_-]{43,128}$/;

// ---------------------------------------------------------------------------
// Small utilities
// ---------------------------------------------------------------------------

function taggedError(code) {
  const error = new Error(code);
  error.code = code;
  return error;
}

function pad2(value) {
  return value < 10 ? "0" + value : String(value);
}

function parseISO(value) {
  if (typeof value !== "string" || !value) return null;
  const date = new Date(value);
  if (isNaN(date.getTime())) return null;
  return date;
}

function numberOrNull(value, minimum, maximum) {
  if (typeof value !== "number" || !isFinite(value)) return null;
  if (value < minimum || value > maximum) return null;
  return value;
}

function integerOrNull(value, minimum, maximum) {
  if (typeof value !== "number" || !isFinite(value) || Math.floor(value) !== value) {
    return null;
  }
  if (value < minimum || value > maximum) return null;
  return value;
}

function objectOrEmpty(value) {
  return value && typeof value === "object" && !Array.isArray(value) ? value : {};
}

function formatMYT(value, options) {
  const date = value instanceof Date ? value : parseISO(value);
  if (!date) return "\u2014";
  const myt = new Date(date.getTime() + 8 * 3600 * 1000);
  const day = myt.getUTCDate();
  const month = MONTHS[myt.getUTCMonth()];
  let hours = myt.getUTCHours();
  const suffix = hours >= 12 ? "pm" : "am";
  hours = hours % 12;
  if (hours === 0) hours = 12;
  const time = hours + "." + pad2(myt.getUTCMinutes()) + " " + suffix;
  if (options && options.timeOnly === true) return time;
  return day + " " + month + ", " + time;
}

function relativeDuration(seconds) {
  if (!isFinite(seconds) || seconds < 0) return "unknown";
  if (seconds < 60) return "just now";
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return minutes + "m ago";
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (hours < 24) return rest === 0 ? hours + "h ago" : hours + "h " + rest + "m ago";
  const days = Math.floor(hours / 24);
  return days + "d ago";
}

function formatUsd(value) {
  if (value === null || value === undefined) return "\u2014";
  return "$" + value.toFixed(2);
}

function formatPercent(value) {
  if (value === null || value === undefined) return "\u2014";
  const rounded = Math.round(value * 10) / 10;
  return (Math.floor(rounded) === rounded ? String(rounded) : rounded.toFixed(1)) + "%";
}

function formatTokens(value) {
  if (value === null || value === undefined) return "\u2014";
  if (value < 1000) return String(value);
  if (value < 1000000) return (value / 1000).toFixed(1) + "K";
  return (value / 1000000).toFixed(1) + "M";
}

function color(hex) {
  return new Color(hex, 1);
}

// ---------------------------------------------------------------------------
// Pairing (Keychain) and sanitized local cache
// ---------------------------------------------------------------------------

function keychainGet(key) {
  try {
    return Keychain.contains(key) ? Keychain.get(key) : null;
  } catch (error) {
    return null;
  }
}

function keychainSet(key, value) {
  try {
    Keychain.set(key, value, {
      accessibility: Keychain.ACCESSIBILITY.AFTER_FIRST_UNLOCK,
    });
  } catch (error) {
    Keychain.set(key, value);
  }
}

function keychainRemove(key) {
  try {
    if (Keychain.contains(key)) Keychain.remove(key);
  } catch (error) {
    // Nothing to remove.
  }
}

function cacheFilePath() {
  const manager = FileManager.local();
  return manager.joinPath(manager.documentsDirectory(), CACHE_FILE);
}

function endpointKey(endpoint) {
  // FNV-1a: a cache-isolation key, not a security primitive.
  let hash = 0x811c9dc5;
  for (let index = 0; index < endpoint.length; index += 1) {
    hash ^= endpoint.charCodeAt(index);
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return ("00000000" + hash.toString(16)).slice(-8);
}

function loadPairing() {
  const endpoint = keychainGet(KEY_ENDPOINT);
  const token = keychainGet(KEY_TOKEN);
  if (!endpoint || !token) return null;
  const normalized = normalizeEndpoint(endpoint);
  if (!normalized || !TOKEN_PATTERN.test(token)) return null;
  return { endpoint: normalized, token: token };
}

function clearCache() {
  try {
    const manager = FileManager.local();
    const path = cacheFilePath();
    if (manager.fileExists(path)) manager.remove(path);
  } catch (error) {
    // Cache removal is best effort; a stale cache is also isolated by key.
  }
}

function savePairing(endpoint, token) {
  keychainSet(KEY_ENDPOINT, endpoint);
  keychainSet(KEY_TOKEN, token);
  clearCache();
}

function forgetPairing() {
  keychainRemove(KEY_ENDPOINT);
  keychainRemove(KEY_TOKEN);
  clearCache();
}

function loadCache(endpoint) {
  try {
    const manager = FileManager.local();
    const path = cacheFilePath();
    if (!manager.fileExists(path)) return null;
    const document = JSON.parse(manager.readString(path));
    if (!document || document.cacheVersion !== CACHE_VERSION) return null;
    if (document.schemaVersion !== SCHEMA_VERSION) return null;
    if (document.endpointKey !== endpointKey(endpoint)) return null;
    return normalizeCachedModel(document.data);
  } catch (error) {
    return null;
  }
}

function normalizeCachedModel(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const refreshedAt = parseISO(raw.refreshedAt);
  if (!refreshedAt) return null;
  const readCachedWindow = (value) => {
    const window = objectOrEmpty(value);
    const reset = parseISO(window.resetsAt);
    return {
      remainingPercent: numberOrNull(window.remainingPercent, 0, 100),
      resetsAt: reset ? reset.toISOString() : null,
      resetPassed: window.resetPassed === true,
    };
  };
  return {
    fetchedAt: parseISO(raw.fetchedAt) ? raw.fetchedAt : new Date().toISOString(),
    generatedAt: parseISO(raw.generatedAt) ? raw.generatedAt : null,
    refreshedAt: refreshedAt.toISOString(),
    staleAfterSeconds:
      integerOrNull(raw.staleAfterSeconds, 60, 86400) || DEFAULT_STALE_AFTER_SECONDS,
    deepseekUsd: numberOrNull(raw.deepseekUsd, 0, 1000000),
    minimaxUsd: numberOrNull(raw.minimaxUsd, 0, 1000000),
    minimaxPromptsRemaining: integerOrNull(raw.minimaxPromptsRemaining, 0, 1000000000),
    minimaxPromptsTotal: integerOrNull(raw.minimaxPromptsTotal, 0, 1000000000),
    openai5h: readCachedWindow(raw.openai5h),
    openaiWeekly: readCachedWindow(raw.openaiWeekly),
    openaiInputTokens: integerOrNull(raw.openaiInputTokens, 0, 1000000000000000),
    deepseekInputTokens: integerOrNull(raw.deepseekInputTokens, 0, 1000000000000000),
    tokensPeriodStart: parseISO(raw.tokensPeriodStart) ? raw.tokensPeriodStart : null,
    tokensPeriodEnd: parseISO(raw.tokensPeriodEnd) ? raw.tokensPeriodEnd : null,
    usageHistoryIncomplete: raw.usageHistoryIncomplete === true,
    providerFreshnessKnown: raw.providerFreshnessKnown === true,
  };
}

function saveCache(endpoint, data) {
  try {
    const manager = FileManager.local();
    const document = {
      cacheVersion: CACHE_VERSION,
      schemaVersion: SCHEMA_VERSION,
      endpointKey: endpointKey(endpoint),
      fetchedAt: new Date().toISOString(),
      data: data,
    };
    manager.writeString(cacheFilePath(), JSON.stringify(document));
  } catch (error) {
    // The widget still works without a cache; it just cannot show offline data.
  }
}

// ---------------------------------------------------------------------------
// Endpoint and payload validation
// ---------------------------------------------------------------------------

function normalizeEndpoint(raw) {
  if (typeof raw !== "string") return null;
  const text = raw.trim();
  const match = ENDPOINT_PATTERN.exec(text);
  if (!match) return null;
  const host = match[1];
  if (host.indexOf("@") !== -1) return null;
  if (match[2] !== undefined) {
    const port = Number(match[2]);
    if (!isFinite(port) || port < 1 || port > 65535) return null;
  }
  return "https://" + host + (match[2] === undefined ? "" : ":" + match[2]) + "/v1/usage";
}

function sameEndpoint(first, second) {
  const normalize = (value) => String(value || "").replace(/\/+$/, "").toLowerCase();
  return normalize(first) === normalize(second);
}

function readWindow(raw) {
  const window = objectOrEmpty(raw);
  const reset = parseISO(window.resetsAt);
  return {
    remainingPercent: numberOrNull(window.remainingPercent, 0, 100),
    resetsAt: reset ? reset.toISOString() : null,
    resetPassed: window.resetPassed === true,
  };
}

function normalizePayload(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    throw taggedError("invalid");
  }
  if (raw.schemaVersion !== SCHEMA_VERSION) throw taggedError("invalid");
  const generatedAt = parseISO(raw.generatedAt);
  if (!generatedAt) throw taggedError("invalid");
  const cache = objectOrEmpty(raw.cache);
  const refreshedAt = parseISO(cache.refreshedAt);
  if (!refreshedAt) throw taggedError("invalid");

  const providers = objectOrEmpty(raw.providers);
  const deepseek = objectOrEmpty(providers.deepseek);
  const minimax = objectOrEmpty(providers.minimax);
  const openai = objectOrEmpty(providers.openai);
  const tokens = objectOrEmpty(raw.recentInputTokens);
  const openaiTokens = objectOrEmpty(tokens.openai);
  const deepseekTokens = objectOrEmpty(tokens.deepseek);
  const qualifications = objectOrEmpty(raw.qualifications);

  return {
    fetchedAt: new Date().toISOString(),
    generatedAt: generatedAt.toISOString(),
    refreshedAt: refreshedAt.toISOString(),
    staleAfterSeconds:
      integerOrNull(cache.staleAfterSeconds, 60, 86400) || DEFAULT_STALE_AFTER_SECONDS,
    deepseekUsd: numberOrNull(deepseek.balanceUsd, 0, 1000000),
    minimaxUsd: numberOrNull(minimax.creditUsd, 0, 1000000),
    minimaxPromptsRemaining: integerOrNull(minimax.promptsRemaining, 0, 1000000000),
    minimaxPromptsTotal: integerOrNull(minimax.promptsTotal, 0, 1000000000),
    openai5h: readWindow(openai.fiveHour),
    openaiWeekly: readWindow(openai.weekly),
    openaiInputTokens: integerOrNull(openaiTokens.inputTokens, 0, 1000000000000000),
    deepseekInputTokens: integerOrNull(deepseekTokens.inputTokens, 0, 1000000000000000),
    tokensPeriodStart: parseISO(tokens.periodStart) ? tokens.periodStart : null,
    tokensPeriodEnd: parseISO(tokens.periodEnd) ? tokens.periodEnd : null,
    usageHistoryIncomplete:
      qualifications.usageHistoryIncomplete === true ||
      tokens.sourceStatus === "incomplete",
    providerFreshnessKnown: qualifications.providerFreshnessKnown === true,
  };
}

async function fetchUsage(endpoint, token) {
  const request = new Request(endpoint);
  request.method = "GET";
  request.timeoutInterval = REQUEST_TIMEOUT_SECONDS;
  request.allowInsecureRequest = false;
  request.headers = {
    Authorization: "Bearer " + token,
    Accept: "application/json",
  };

  let body;
  try {
    body = await request.loadString();
  } catch (error) {
    throw taggedError("network");
  }

  const response = request.response;
  if (!response) throw taggedError("network");
  if (response.url && !sameEndpoint(response.url, endpoint)) {
    // Redirects are refused so the Authorization header cannot be forwarded.
    throw taggedError("redirect");
  }
  const status = Number(response.statusCode);
  if (status === 401 || status === 403) throw taggedError("auth");
  if (status !== 200) throw taggedError("http");
  if (typeof body !== "string" || body.length > MAX_RESPONSE_BYTES) {
    throw taggedError("invalid");
  }

  let raw;
  try {
    raw = JSON.parse(body);
  } catch (error) {
    throw taggedError("invalid");
  }
  return normalizePayload(raw);
}

// ---------------------------------------------------------------------------
// State resolution, including honest offline/stale handling
// ---------------------------------------------------------------------------

function icloudFilePath() {
  const manager = FileManager.iCloud();
  return manager.joinPath(manager.documentsDirectory(), ICLOUD_FILE);
}

async function loadICloudSnapshot() {
  try {
    const manager = FileManager.iCloud();
    const path = icloudFilePath();
    if (typeof manager.downloadFileFromiCloud === "function") {
      try {
        await manager.downloadFileFromiCloud(path);
      } catch (error) {
        // Offline or already local; use whatever is on disk.
      }
    }
    if (!manager.fileExists(path)) return null;
    const text = manager.readString(path);
    if (!text || text.length > MAX_RESPONSE_BYTES) return null;
    return normalizePayload(JSON.parse(text));
  } catch (error) {
    return null;
  }
}

async function resolveState() {
  const pairing = loadPairing();
  const cached = pairing ? loadCache(pairing.endpoint) : null;

  if (pairing) {
    try {
      const data = await fetchUsage(pairing.endpoint, pairing.token);
      saveCache(pairing.endpoint, data);
      return { kind: "live", data: data };
    } catch (error) {
      const cloud = await loadICloudSnapshot();
      if (cloud) {
        return {
          kind: "icloud",
          data: cloud,
          lanError: (error && error.code) || "network",
        };
      }
      return {
        kind: (error && error.code) || "network",
        data: cached,
        endpoint: pairing.endpoint,
      };
    }
  }

  const cloud = await loadICloudSnapshot();
  if (cloud) return { kind: "icloud", data: cloud };
  return { kind: "unpaired", data: null };
}

function buildView(state, now) {
  const data = state.data || null;
  let mode = "no-data";
  let status = "NO DATA";
  let detail = "Open in Scriptable to set up";

  if (state.kind === "live" && data) {
    const age = Math.max(0, Math.floor((now.getTime() - parseISO(data.refreshedAt).getTime()) / 1000));
    if (age > data.staleAfterSeconds) {
      mode = "stale";
      status = "STALE CACHE";
      detail = "Mac reachable \u00b7 dashboard cache is old";
    } else {
      mode = "live";
      status = "LIVE";
      detail = "Mac reachable";
    }
  } else if (state.kind === "icloud" && data) {
    const age = Math.max(
      0,
      Math.floor((now.getTime() - parseISO(data.refreshedAt).getTime()) / 1000)
    );
    const exported = parseISO(data.generatedAt) || parseISO(data.refreshedAt);
    const exportAge = Math.max(
      0,
      Math.floor((now.getTime() - exported.getTime()) / 1000)
    );
    if (exportAge > ICLOUD_MAX_AGE_SECONDS || age > ICLOUD_MAX_AGE_SECONDS) {
      mode = "cloud-stale";
      status = "STALE CLOUD";
      detail = "Hourly iCloud snapshot is old";
    } else {
      mode = "icloud";
      status = "ICLOUD";
      detail = "Hourly iCloud snapshot";
    }
  } else if (state.kind === "network") {
    if (data) {
      mode = "offline";
      status = "OFFLINE";
      detail = "Cached readings \u00b7 Mac unreachable";
    } else {
      mode = "no-data";
      status = "NO DATA";
      detail = "Mac unreachable \u00b7 no cached readings yet";
    }
  } else if (state.kind === "auth" ) {
    mode = data ? "offline" : "no-data";
    status = "AUTH FAILED";
    detail = data ? "Cached readings \u00b7 token rejected" : "Token rejected";
  } else if (state.kind === "invalid") {
    mode = data ? "offline" : "no-data";
    status = "INVALID RESPONSE";
    detail = data ? "Cached readings \u00b7 response not accepted" : "Response not accepted";
  } else if (state.kind === "redirect") {
    mode = data ? "offline" : "no-data";
    status = "BLOCKED REDIRECT";
    detail = data ? "Cached readings \u00b7 redirect refused" : "Redirect refused";
  } else if (state.kind === "http") {
    mode = data ? "offline" : "no-data";
    status = "MAC ERROR";
    detail = data ? "Cached readings \u00b7 Mac returned an error" : "Mac returned an error";
  } else if (state.kind === "unpaired") {
    mode = "unpaired";
    status = "PAIR REQUIRED";
    detail = "Open Scriptable and run this script";
  }

  let cacheAgeSeconds = null;
  let stale = false;
  if (data) {
    cacheAgeSeconds = Math.max(
      0,
      Math.floor((now.getTime() - parseISO(data.refreshedAt).getTime()) / 1000)
    );
    const staleThreshold =
      state.kind === "icloud" ? ICLOUD_MAX_AGE_SECONDS : data.staleAfterSeconds;
    stale = cacheAgeSeconds > staleThreshold;
  }

  return {
    mode: mode,
    status: status,
    detail: detail,
    data: data,
    cacheAgeSeconds: cacheAgeSeconds,
    stale: stale,
    fetchedAt: data && data.fetchedAt ? parseISO(data.fetchedAt) : null,
    now: now,
  };
}

// ---------------------------------------------------------------------------
// Rendering (monochrome, matching the Mac dashboard)
// ---------------------------------------------------------------------------

function addText(container, value, size, hex, weight) {
  const element = container.addText(String(value));
  if (weight === "bold") element.font = Font.boldSystemFont(size);
  else if (weight === "mono") element.font = Font.semiboldMonospacedSystemFont(size);
  else element.font = Font.systemFont(size);
  element.textColor = color(hex);
  element.lineLimit = 1;
  element.minimumScaleFactor = 0.6;
  return element;
}

function statusGlyph(mode) {
  if (mode === "live") return "\u25CF";
  if (mode === "icloud") return "\u25CE";
  if (mode === "stale") return "\u25D0";
  if (mode === "cloud-stale") return "\u25D0";
  if (mode === "offline") return "\u25CB";
  if (mode === "unpaired" || mode === "no-data") return "\u25CB";
  return "\u00D7";
}

function addHeader(container, view) {
  const row = container.addStack();
  row.layoutHorizontally();
  row.centerAlignContent();
  addText(row, "FRONTIER", 9, COLOR_SECONDARY, "bold");
  row.addSpacer();
  addText(row, statusGlyph(view.mode), 10, COLOR_SECONDARY, "regular");
  const label = addText(row, " " + view.status, 9, COLOR_SECONDARY, "bold");
  label.lineLimit = 1;
  container.addSpacer(6);
}

function addMetricCell(container, label, value, size) {
  container.spacing = 0;
  addText(container, label, 8, COLOR_TERTIARY, "bold");
  addText(container, value, size, COLOR_PRIMARY, "mono");
}

function addMetricRow(container, left, right, size) {
  const row = container.addStack();
  row.layoutHorizontally();
  row.spacing = 8;
  const leftStack = row.addStack();
  leftStack.layoutVertically();
  leftStack.spacing = 0;
  addMetricCell(leftStack, left.label, left.value, size);
  row.addSpacer();
  const rightStack = row.addStack();
  rightStack.layoutVertically();
  rightStack.spacing = 0;
  addMetricCell(rightStack, right.label, right.value, size);
}

function addSeparator(container) {
  container.addSpacer(6);
  const line = container.addStack();
  line.layoutHorizontally();
  line.backgroundColor = color(COLOR_SEPARATOR);
  line.size = new Size(0, 1);
  container.addSpacer(6);
}

function addFooter(container, view, includeDetail) {
  if (!view.data) {
    addText(container, view.detail, 9, COLOR_SECONDARY, "regular");
    return;
  }
  if (includeDetail) {
    addText(container, view.detail, 9, COLOR_SECONDARY, "regular");
    container.addSpacer(2);
  }
  const age = view.cacheAgeSeconds === null ? "unknown" : relativeDuration(view.cacheAgeSeconds);
  const source =
    view.mode === "icloud" || view.mode === "cloud-stale" ? " \u00b7 iCloud" : "";
  addText(
    container,
    "Refreshed " + formatMYT(view.data.refreshedAt) + " MYT \u00b7 " + age + source,
    9,
    COLOR_SECONDARY,
    "regular"
  );
}

function metricRows(view) {
  const data = view.data;
  return {
    deepseek: formatUsd(data.deepseekUsd),
    minimax: formatUsd(data.minimaxUsd),
    fiveHour: formatPercent(data.openai5h.remainingPercent),
    weekly: formatPercent(data.openaiWeekly.remainingPercent),
  };
}

function resetLine(label, window) {
  if (!window || window.remainingPercent === null) return label + " unavailable";
  if (window.resetPassed) return label + " reset passed \u00b7 awaiting refresh";
  if (!window.resetsAt) return label + " reset unknown";
  return label + " resets " + formatMYT(window.resetsAt);
}

function quotaBar(percent, resetsAt, width, cycleHours, height, nowMillis) {
  const context = new DrawContext();
  context.size = new Size(width, height);
  context.opaque = false;
  context.respectScreenScale = true;

  const thickness = 4;
  const y = (height - thickness) / 2;
  context.setFillColor(new Color(COLOR_SEPARATOR, 1));
  context.fillRect(new Rect(0, y, width, thickness));

  if (percent !== null && percent !== undefined) {
    const fraction = Math.max(0, Math.min(1, percent / 100));
    context.setFillColor(new Color(COLOR_PRIMARY, 1));
    context.fillRect(new Rect(0, y, Math.max(1, width * fraction), thickness));
  }

  const reset = parseISO(resetsAt);
  if (reset) {
    const now = typeof nowMillis === "number" ? nowMillis : Date.now();
    const remainingHours = Math.max(0, (reset.getTime() - now) / 3600000);
    const elapsed = Math.max(
      0,
      Math.min(1, (cycleHours - remainingHours) / cycleHours)
    );
    const markerX = Math.max(0, Math.min(width - 2, width * elapsed));
    // Black outline keeps the marker visible over both the fill and the track.
    context.setFillColor(new Color(COLOR_BACKGROUND, 1));
    context.fillRect(new Rect(markerX - 1, 0, 4, height));
    context.setFillColor(new Color(COLOR_PRIMARY, 1));
    context.fillRect(new Rect(markerX, 1, 2, height - 2));
  }

  return context.getImage();
}

function addBarImage(container, image, width, height) {
  const element = container.addImage(image);
  if (element && typeof element === "object" && "imageSize" in element) {
    element.imageSize = new Size(width, height);
  }
  return element;
}

function addQuotaBlock(
  container,
  label,
  resetLabel,
  window,
  cycleHours,
  width,
  valueSize,
  labelSize,
  barHeight,
  nowMillis
) {
  const row = container.addStack();
  row.layoutHorizontally();
  row.centerAlignContent();
  addText(row, label, labelSize, COLOR_TERTIARY, "bold");
  row.addSpacer();
  addText(row, formatPercent(window.remainingPercent), valueSize, COLOR_PRIMARY, "mono");
  container.addSpacer(2);
  addBarImage(
    container,
    quotaBar(
      window.remainingPercent,
      window.resetsAt,
      width,
      cycleHours,
      barHeight,
      nowMillis
    ),
    width,
    barHeight
  );
  container.addSpacer(2);
  addText(container, resetLine(resetLabel, window), labelSize, COLOR_SECONDARY, "regular");
}

function addSmall(widget, view) {
  addHeader(widget, view);
  if (!view.data) {
    widget.addSpacer();
    addText(widget, "NO READINGS", 12, COLOR_PRIMARY, "bold");
    addText(widget, "Open Scriptable", 9, COLOR_SECONDARY, "regular");
    return;
  }
  const values = metricRows(view);
  addMetricRow(
    widget,
    { label: "DEEPSEEK", value: values.deepseek },
    { label: "MINIMAX", value: values.minimax },
    15
  );
  widget.addSpacer(4);
  addMetricRow(
    widget,
    { label: "OPENAI 5H", value: values.fiveHour },
    { label: "WEEKLY", value: values.weekly },
    15
  );
  widget.addSpacer();
  const age = view.cacheAgeSeconds === null ? "unknown" : relativeDuration(view.cacheAgeSeconds);
  addText(widget, age, 8, COLOR_SECONDARY, "regular");
}

function addMedium(widget, view) {
  addHeader(widget, view);
  if (!view.data) {
    widget.addSpacer();
    addText(widget, "NO READINGS YET", 14, COLOR_PRIMARY, "bold");
    addText(widget, view.detail, 9, COLOR_SECONDARY, "regular");
    addText(widget, "Run this script in Scriptable to pair or refresh.", 9, COLOR_TERTIARY, "regular");
    widget.addSpacer();
    return;
  }
  const values = metricRows(view);
  addMetricRow(
    widget,
    { label: "DEEPSEEK", value: values.deepseek },
    { label: "MINIMAX", value: values.minimax },
    15
  );
  widget.addSpacer(4);
  addQuotaBlock(widget, "OPENAI 5H", "5h", view.data.openai5h, 5, 260, 12, 8, 8, view.now.getTime());
  widget.addSpacer(2);
  addQuotaBlock(widget, "OPENAI WEEKLY", "Weekly", view.data.openaiWeekly, 168, 260, 12, 8, 8, view.now.getTime());
  widget.addSpacer();
  addFooter(widget, view, false);
}

function addLarge(widget, view) {
  addHeader(widget, view);
  if (!view.data) {
    widget.addSpacer();
    addText(widget, "NO READINGS YET", 16, COLOR_PRIMARY, "bold");
    addText(widget, view.detail, 10, COLOR_SECONDARY, "regular");
    addText(widget, "Run this script in Scriptable to pair or refresh.", 10, COLOR_TERTIARY, "regular");
    widget.addSpacer();
    return;
  }
  const data = view.data;
  const values = metricRows(view);
  addMetricRow(
    widget,
    { label: "DEEPSEEK BALANCE", value: values.deepseek },
    { label: "MINIMAX CREDIT", value: values.minimax },
    20
  );
  widget.addSpacer(6);
  addQuotaBlock(widget, "OPENAI 5H REMAINING", "5h", data.openai5h, 5, 300, 16, 9, 10, view.now.getTime());
  widget.addSpacer(4);
  addQuotaBlock(widget, "OPENAI WEEKLY REMAINING", "Weekly", data.openaiWeekly, 168, 300, 16, 9, 10, view.now.getTime());
  if (data.openai5h.resetPassed || data.openaiWeekly.resetPassed) {
    addText(widget, "A passed reset keeps the last reading until refresh.", 9, COLOR_TERTIARY, "regular");
  }

  addSeparator(widget);

  const promptText =
    data.minimaxPromptsRemaining === null
      ? "MiniMax prompts unavailable"
      : "MiniMax prompts " +
        data.minimaxPromptsRemaining +
        " / " +
        (data.minimaxPromptsTotal === null ? "?" : data.minimaxPromptsTotal);
  addText(widget, promptText, 10, COLOR_PRIMARY, "regular");
  widget.addSpacer(2);
  const tokenLabel =
    data.tokensPeriodStart && data.tokensPeriodEnd
      ? "24h input tokens \u00b7 " +
        formatMYT(data.tokensPeriodStart, { timeOnly: true }) +
        "\u2013" +
        formatMYT(data.tokensPeriodEnd, { timeOnly: true }) +
        " MYT"
      : "24h input tokens";
  addText(widget, tokenLabel, 9, COLOR_SECONDARY, "regular");
  addText(
    widget,
    "OpenAI " + formatTokens(data.openaiInputTokens) + " \u00b7 DeepSeek " + formatTokens(data.deepseekInputTokens),
    12,
    COLOR_PRIMARY,
    "mono"
  );
  if (data.usageHistoryIncomplete) {
    addText(widget, "Usage history incomplete for part of this window.", 9, COLOR_TERTIARY, "regular");
  }

  widget.addSpacer();
  addSeparator(widget);
  addFooter(widget, view, true);
  if (view.stale) {
    addText(widget, "Stale: recheck when the Mac dashboard refreshes.", 9, COLOR_TERTIARY, "regular");
  }
}

function buildWidget(view, family) {
  const widget = new ListWidget();
  widget.backgroundColor = color(COLOR_BACKGROUND);
  widget.setPadding(14, 14, 12, 14);
  widget.refreshAfterDate = new Date(Date.now() + REFRESH_MINUTES * 60 * 1000);
  widget.url = "scriptable:///run/" + encodeURIComponent(Script.name());
  if (family === "small") addSmall(widget, view);
  else if (family === "large") addLarge(widget, view);
  else addMedium(widget, view);
  return widget;
}

// ---------------------------------------------------------------------------
// In-app pairing and maintenance UI
// ---------------------------------------------------------------------------

// Scriptable renamed the Alert methods. Support both the current
// addAction/addCancelAction/addDestructiveAction API and older builds.
function addAlertAction(alert, title) {
  if (typeof alert.addAction === "function") {
    alert.addAction(title);
    return;
  }
  alert.addActionButton(title);
}

function addAlertDestructiveAction(alert, title) {
  if (typeof alert.addDestructiveAction === "function") {
    alert.addDestructiveAction(title);
    return;
  }
  alert.addDestructiveActionButton(title);
}

function addAlertCancelAction(alert, title) {
  if (typeof alert.addCancelAction === "function") {
    alert.addCancelAction(title);
    return;
  }
  alert.addCancelButton(title);
}

async function showMessage(title, message) {
  const alert = new Alert();
  alert.title = title;
  alert.message = message;
  addAlertAction(alert, "OK");
  await alert.present();
}

async function promptSetup(currentEndpoint, tokenOnly) {
  const alert = new Alert();
  alert.title = tokenOnly ? "Replace widget token" : "Pair Frontier Usage";
  alert.message =
    "Enter the HTTPS endpoint printed by the Mac companion and the widget token. " +
    "The token is kept in the iOS Keychain and sent only in the Authorization header.";
  let endpointField = null;
  if (!tokenOnly) {
    alert.addTextField("https://192.168.1.20:8787/v1/usage", currentEndpoint || "");
  }
  alert.addTextField("Widget token", "");
  addAlertAction(alert, "Save");
  addAlertCancelAction(alert, "Cancel");
  const choice = await alert.present();
  if (choice === -1) return false;

  const token = String(alert.textFieldValue(tokenOnly ? 0 : 1) || "").trim();
  const endpoint = tokenOnly
    ? currentEndpoint
    : normalizeEndpoint(alert.textFieldValue(0));

  if (!endpoint) {
    await showMessage(
      "Invalid endpoint",
      "Use https://<Mac address or IP>:<port>/v1/usage with no query string or trailing slash."
    );
    return false;
  }
  if (!TOKEN_PATTERN.test(token)) {
    await showMessage(
      "Invalid token",
      "The widget token must be the 64-character token generated by the companion (43\u2013128 URL-safe characters)."
    );
    return false;
  }
  savePairing(endpoint, token);
  return true;
}

function statusText(view) {
  if (!view.data) return view.status + " \u2014 " + view.detail;
  const age = view.cacheAgeSeconds === null ? "unknown" : relativeDuration(view.cacheAgeSeconds);
  return (
    view.status +
    " \u2014 " +
    view.detail +
    "\nDashboard refreshed " +
    formatMYT(view.data.refreshedAt) +
    " MYT (" +
    age +
    ")"
  );
}

async function showPreview() {
  const view = buildView(await resolveState(), new Date());
  const widget = buildWidget(view, "medium");
  await widget.presentMedium();
}

async function runInApp() {
  let pairing = loadPairing();
  let state = await resolveState();

  if (!pairing && state.kind === "unpaired") {
    const paired = await promptSetup(null, false);
    if (!paired) {
      Script.complete();
      return;
    }
    pairing = loadPairing();
    state = await resolveState();
  }

  const view = buildView(state, new Date());
  const alert = new Alert();
  alert.title = "Frontier Usage";
  alert.message = statusText(view);
  addAlertAction(alert, "Refresh & preview");
  addAlertAction(alert, pairing ? "Change endpoint" : "Pair Mac endpoint");
  addAlertAction(alert, pairing ? "Replace token" : "Pair with token");
  addAlertAction(alert, "Forget pairing & clear cache");
  addAlertCancelAction(alert, "Cancel");
  const choice = await alert.present();

  if (choice === 0) {
    await showPreview();
  } else if (choice === 1) {
    const endpoint = pairing ? pairing.endpoint : null;
    if (await promptSetup(endpoint, false)) await showPreview();
  } else if (choice === 2) {
    const endpoint = pairing ? pairing.endpoint : null;
    if (await promptSetup(endpoint, pairing ? true : false)) await showPreview();
  } else if (choice === 3) {
    const confirm = new Alert();
    confirm.title = "Forget pairing?";
    confirm.message =
      "This removes the LAN endpoint, token and local cache from this iPhone. " +
      "The hourly iCloud snapshot is not deleted.";
    addAlertDestructiveAction(confirm, "Forget");
    addAlertCancelAction(confirm, "Cancel");
    const confirmed = await confirm.present();
    if (confirmed === 0) {
      forgetPairing();
      await showMessage("Pairing removed", "Run this script again to pair from scratch.");
    }
  }
  Script.complete();
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

async function main() {
  const family = (config.widgetFamily || "medium").toLowerCase();

  if (config.runsInWidget) {
    const view = buildView(await resolveState(), new Date());
    Script.setWidget(buildWidget(view, family));
    Script.complete();
    return;
  }

  await runInApp();
}

const IS_TEST_HARNESS =
  typeof globalThis !== "undefined" && globalThis.__FRONTIER_TEST_HARNESS__ === true;

if (IS_TEST_HARNESS) {
  // Node test harness: expose the pure pieces instead of running the widget.
  module.exports = {
    __test: {
      main: main,
      resolveState: resolveState,
      buildView: buildView,
      buildWidget: buildWidget,
      normalizePayload: normalizePayload,
      normalizeEndpoint: normalizeEndpoint,
      fetchUsage: fetchUsage,
      loadCache: loadCache,
      saveCache: saveCache,
      clearCache: clearCache,
      loadPairing: loadPairing,
      savePairing: savePairing,
      forgetPairing: forgetPairing,
      endpointKey: endpointKey,
      formatMYT: formatMYT,
      quotaBar: quotaBar,
      relativeDuration: relativeDuration,
      runInApp: runInApp,
    },
    constants: {
      SCHEMA_VERSION: SCHEMA_VERSION,
      CACHE_FILE: CACHE_FILE,
      KEY_ENDPOINT: KEY_ENDPOINT,
      KEY_TOKEN: KEY_TOKEN,
      REQUEST_TIMEOUT_SECONDS: REQUEST_TIMEOUT_SECONDS,
      MAX_RESPONSE_BYTES: MAX_RESPONSE_BYTES,
      REFRESH_MINUTES: REFRESH_MINUTES,
    },
  };
} else {
  // SCRIPTABLE_ONLY_START
  // Scriptable supports top-level await, and awaiting main() keeps the
  // runtime alive until the pairing alert has actually been presented.
  try {
    await main();
  } catch (error) {
    const message = String((error && (error.message || error)) || "unknown error");
    if (config.runsInWidget) {
      const widget = new ListWidget();
      widget.backgroundColor = color(COLOR_BACKGROUND);
      widget.setPadding(14, 14, 12, 14);
      addText(widget, "FRONTIER", 9, COLOR_SECONDARY, "bold");
      widget.addSpacer();
      addText(widget, "WIDGET ERROR", 12, COLOR_PRIMARY, "bold");
      addText(widget, "Open Scriptable and run this script.", 9, COLOR_SECONDARY, "regular");
      Script.setWidget(widget);
    } else {
      try {
        const alert = new Alert();
        alert.title = "Frontier Usage failed";
        alert.message = message;
        addAlertAction(alert, "OK");
        await alert.present();
      } catch (ignored) {
        // No UI left to show the failure.
      }
    }
    Script.complete();
  }
  // SCRIPTABLE_ONLY_END
}
