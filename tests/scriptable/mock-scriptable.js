"use strict";

// Marks the Node harness so the widget imports instead of auto-running.
globalThis.__FRONTIER_TEST_HARNESS__ = true;

// Minimal Scriptable API mock. It exists only to exercise the widget logic in
// Node; it is not a Scriptable emulator and makes no network requests.

const fs = require("fs");
const os = require("os");
const path = require("path");

class WidgetText {
  constructor(value) {
    this.text = String(value);
    this.font = null;
    this.textColor = null;
    this.lineLimit = null;
    this.minimumScaleFactor = null;
    this.url = null;
  }
}

class WidgetStack {
  constructor(kind) {
    this.kind = kind;
    this.children = [];
    this.layout = null;
    this.spacing = 0;
    this.padding = null;
    this.sizeValue = null;
    this.backgroundColor = null;
  }

  addText(value) {
    const element = new WidgetText(value);
    this.children.push(element);
    return element;
  }

  addStack() {
    const stack = new WidgetStack("stack");
    this.children.push(stack);
    return stack;
  }

  addSpacer(amount) {
    this.children.push({ kind: "spacer", amount: amount === undefined ? null : amount });
  }

  addImage(image) {
    const element = { kind: "image", image, imageSize: null };
    this.children.push(element);
    return element;
  }

  layoutHorizontally() {
    this.layout = "horizontal";
  }

  layoutVertically() {
    this.layout = "vertical";
  }

  centerAlignContent() {
    this.align = "center";
  }

  setPadding(top, leading, bottom, trailing) {
    this.padding = [top, leading, bottom, trailing];
  }

  set size(value) {
    this.sizeValue = value;
  }

  get size() {
    return this.sizeValue;
  }
}

class ListWidget extends WidgetStack {
  constructor() {
    super("widget");
    this.refreshAfterDate = null;
    this.url = null;
  }

  async presentSmall() {
    this.presentedAs = "small";
  }

  async presentMedium() {
    this.presentedAs = "medium";
  }

  async presentLarge() {
    this.presentedAs = "large";
  }
}

class Rect {
  constructor(x, y, width, height) {
    this.x = x;
    this.y = y;
    this.width = width;
    this.height = height;
  }
}

class DrawContext {
  constructor() {
    this.size = new Size(0, 0);
    this.opaque = true;
    this.respectScreenScale = false;
    this.rects = [];
  }

  setFillColor(color) {
    this.fillColor = color;
  }

  fillRect(rect) {
    this.rects.push({
      x: rect.x,
      y: rect.y,
      width: rect.width,
      height: rect.height,
    });
  }

  getImage() {
    return { size: this.size, __bar: true, __rects: this.rects };
  }
}

class Size {
  constructor(width, height) {
    this.width = width;
    this.height = height;
  }
}

class Color {
  constructor(hex, alpha) {
    this.hex = hex;
    this.alpha = alpha;
  }

  static dynamic(light, dark) {
    return light;
  }

  static white() {
    return new Color("#FFFFFF", 1);
  }

  static black() {
    return new Color("#000000", 1);
  }

  static gray() {
    return new Color("#8E8E93", 1);
  }
}

const Font = {
  systemFont: (size) => ({ family: "system", size }),
  boldSystemFont: (size) => ({ family: "bold", size }),
  semiboldSystemFont: (size) => ({ family: "semibold", size }),
  semiboldMonospacedSystemFont: (size) => ({ family: "mono-semibold", size }),
  mediumMonospacedSystemFont: (size) => ({ family: "mono-medium", size }),
};

class LocalFileManager {
  constructor(directory) {
    this.directory = directory;
  }

  documentsDirectory() {
    return this.directory;
  }

  joinPath(...parts) {
    return path.join(...parts);
  }

  fileExists(target) {
    return fs.existsSync(target);
  }

  readString(target) {
    return fs.readFileSync(target, "utf8");
  }

  writeString(target, value) {
    fs.writeFileSync(target, value, "utf8");
  }

  remove(target) {
    fs.rmSync(target, { force: true });
  }

  async downloadFileFromiCloud() {
    return true;
  }

  isFileDownloaded() {
    return true;
  }

  isFileStoredIniCloud() {
    return true;
  }
}

class Alert {
  constructor(state) {
    this.state = state;
    this.title = "";
    this.message = "";
    this.fields = [];
    this.buttons = [];
    this.cancelIndex = -1;
  }

  addTextField(placeholder, text) {
    this.fields.push({ placeholder, text: text || "", value: text || "" });
  }

  textFieldValue(index) {
    const field = this.fields[index];
    return field ? field.value : null;
  }

  addAction(title) {
    this.buttons.push(title);
  }

  addDestructiveAction(title) {
    this.buttons.push(title);
  }

  addCancelAction(title) {
    this.cancelIndex = this.buttons.length;
    this.buttons.push(title);
  }

  addActionButton(title) {
    this.buttons.push(title);
  }

  addDestructiveActionButton(title) {
    this.buttons.push(title);
  }

  addCancelButton(title) {
    this.cancelIndex = this.buttons.length;
    this.buttons.push(title);
  }

  async present() {
    const scripted = this.state.alertQueue.shift() || { button: -1 };
    if (Array.isArray(scripted.fields)) {
      scripted.fields.forEach((value, index) => {
        if (this.fields[index]) this.fields[index].value = value;
      });
    }
    this.state.alerts.push({
      title: this.title,
      message: this.message,
      buttons: this.buttons.slice(),
      fields: this.fields.map((field) => field.placeholder),
    });
    return scripted.button === undefined ? -1 : scripted.button;
  }
}

class Request {
  constructor(state, url) {
    this.state = state;
    this.url = url;
    this.method = "GET";
    this.headers = {};
    this.body = null;
    this.timeoutInterval = 60;
    this.allowInsecureRequest = false;
    this.response = null;
  }

  async loadString() {
    return this._perform();
  }

  async loadJSON() {
    return JSON.parse(await this._perform());
  }

  async _perform() {
    this.state.requests.push({
      url: this.url,
      method: this.method,
      headers: Object.assign({}, this.headers),
      timeoutInterval: this.timeoutInterval,
      allowInsecureRequest: this.allowInsecureRequest,
    });
    const scripted = this.state.responses.shift();
    if (!scripted) throw new Error("No scripted response");
    if (scripted.networkError) throw new Error("Simulated network failure");
    const finalUrl = scripted.finalUrl === undefined ? this.url : scripted.finalUrl;
    this.response = {
      url: finalUrl,
      statusCode: scripted.status === undefined ? 200 : scripted.status,
      headers: scripted.headers || {},
    };
    return scripted.body === undefined ? "" : scripted.body;
  }
}

function install(options) {
  const settings = options || {};
  const state = {
    keychain: new Map(settings.keychain || []),
    documents: settings.documents || fs.mkdtempSync(path.join(os.tmpdir(), "frontier-widget-")),
    responses: (settings.responses || []).slice(),
    requests: [],
    widgets: [],
    alerts: [],
    alertQueue: (settings.alerts || []).slice(),
    completed: false,
    presented: null,
    shortcutOutput: null,
    scriptName: settings.scriptName || "FrontierUsage",
  };
  const fileManager = new LocalFileManager(state.documents);

  global.Keychain = {
    ACCESSIBILITY: {
      AFTER_FIRST_UNLOCK: "afterFirstUnlock",
      WHEN_UNLOCKED: "whenUnlocked",
      ALWAYS: "always",
    },
    contains: (key) => state.keychain.has(key),
    get: (key) => (state.keychain.has(key) ? state.keychain.get(key) : null),
    set: (key, value) => {
      state.keychain.set(key, value);
    },
    remove: (key) => {
      state.keychain.delete(key);
    },
  };

  global.Request = class MockRequest extends Request {
    constructor(url) {
      super(state, url);
    }
  };

  global.Script = {
    name: () => state.scriptName,
    setWidget: (widget) => {
      state.widgets.push(widget);
    },
    complete: () => {
      state.completed = true;
    },
    setShortcutOutput: (value) => {
      state.shortcutOutput = value;
    },
  };

  global.ListWidget = ListWidget;
  global.Size = Size;
  global.Rect = Rect;
  global.DrawContext = DrawContext;
  global.Color = Color;
  global.Font = Font;
  global.Device = { isUsingDarkAppearance: () => true };
  global.FileManager = {
    local: () => fileManager,
    iCloud: () => fileManager,
  };
  global.Alert = class MockAlert extends Alert {
    constructor() {
      super(state);
    }
  };

  state.config = {
    runsInWidget: settings.runsInWidget !== false,
    runsInApp: settings.runsInWidget === false,
    widgetFamily: settings.widgetFamily || "medium",
    widgetParameter: settings.widgetParameter || null,
  };
  state.args = { widgetParameter: state.config.widgetParameter };
  global.config = state.config;
  global.args = state.args;
  global.URLScheme = { allParameters: {} };

  state.fileManager = fileManager;
  state.toString = () => "[mock environment]";
  return state;
}

function collectText(widget) {
  const values = [];
  const walk = (node) => {
    if (!node || !Array.isArray(node.children)) return;
    for (const child of node.children) {
      if (child instanceof WidgetText) values.push(child.text);
      else walk(child);
    }
  };
  walk(widget);
  return values;
}

function queueResponse(environment, response) {
  environment.responses.push(response);
}

function jsonResponse(payload, extra) {
  return Object.assign(
    {
      status: 200,
      body: JSON.stringify(payload),
      headers: { "Content-Type": "application/json" },
    },
    extra || {}
  );
}

module.exports = {
  install,
  collectText,
  queueResponse,
  jsonResponse,
  WidgetText,
  WidgetStack,
  ListWidget,
};
