/**
 * node-shim.js - Node/Electron compatibility layer for the SlimNaotu shell.
 * SLIM-CHANGES: part of the Swift-native port.
 *
 * The renderer bundle in dist/ was written for Electron with
 * nodeIntegration=true: every module uses require(), fs.*Sync, @electron/remote
 * and ipcRenderer. Instead of rewriting that logic (and risking behaviour
 * drift), this shim provides the same API surface on top of the native
 * bridge:
 *
 *   require("<npm>")        -> small shims below (winston / moment / jszip / ejs)
 *   require("./x")          -> synchronous load of the original dist module
 *   fs.*Sync                -> loopback HTTP -> Swift (BridgeRouter.handleSync)
 *   electron / @electron/remote -> bridge messages handled by the shell
 *
 * It is a no-op unless the native shell injected window.__SLIM_NATIVE, so the
 * original Electron build keeps working unchanged.
 */
(function () {
  "use strict";

  var boot = window.__SLIM_NATIVE;
  if (!boot) return; // Electron path: use the real require/fs.

  var PAGE_BASE = "/dist";

  // ------------------------------------------------------------------
  // Transport
  // ------------------------------------------------------------------

  /** Synchronous bridge call (used by fs.*Sync). */
  function apiSync(op, args) {
    var xhr = new XMLHttpRequest();
    xhr.open("POST", "/api", false);
    xhr.setRequestHeader("Content-Type", "application/json");
    xhr.send(JSON.stringify({ op: op, args: args || {} }));
    if (xhr.status !== 200) {
      throw new Error("bridge " + op + " failed: " + xhr.status + " " + xhr.responseText);
    }
    return JSON.parse(xhr.responseText);
  }

  /** Asynchronous bridge call (used by the electron/remote shims). */
  var pendingCalls = {};
  var callSeq = 0;

  function post(op, args) {
    return new Promise(function (resolve, reject) {
      var id = "r" + (++callSeq);
      pendingCalls[id] = { resolve: resolve, reject: reject };
      try {
        window.webkit.messageHandlers.naotuBridge.postMessage(
          JSON.stringify({ id: id, op: op, args: args || {} })
        );
      } catch (e) {
        delete pendingCalls[id];
        reject(e);
      }
    });
  }

  window.__naotuBridgeReply = function (res) {
    var call = pendingCalls[res.id];
    if (!call) return;
    delete pendingCalls[res.id];
    if (res.ok) call.resolve(res.data);
    else call.reject(new Error(res.error || "bridge error"));
  };

  // ------------------------------------------------------------------
  // ipcRenderer event channel (Swift -> renderer)
  // ------------------------------------------------------------------

  var listeners = {};
  var earlyEvents = [];

  window.__naotuEmit = function (channel, payload) {
    var list = listeners[channel];
    if (!list || !list.length) {
      earlyEvents.push([channel, payload]);
      return;
    }
    for (var i = 0; i < list.length; i++) {
      try {
        list[i]({ channel: channel }, payload);
      } catch (e) {
        console.error(e);
      }
    }
  };

  function flushEarlyEvents() {
    var queue = earlyEvents;
    earlyEvents = [];
    for (var i = 0; i < queue.length; i++) {
      window.__naotuEmit(queue[i][0], queue[i][1]);
    }
  }

  document.addEventListener("DOMContentLoaded", flushEarlyEvents);

  // Swift entry points -------------------------------------------------

  /** ipc "open-file": renderer side (file association / Dock drop). */
  window.__naotuDispatchOpenFile = function (info) {
    var paths = (info && info.paths) || [];
    for (var i = 0; i < paths.length; i++) {
      if (/\.(km|xmind|mm)$/i.test(paths[i])) {
        window.__naotuEmit("open-file", paths[i]);
      }
    }
  };

  /** ipc "action":"exit": run the save check, then answer via confirmExit. */
  window.__naotuRequestExit = function () {
    window.__naotuEmit("action", "exit");
  };

  // ------------------------------------------------------------------
  // Buffer
  // ------------------------------------------------------------------

  function slimBuffer(input, encoding) {
    if (!(this instanceof slimBuffer)) return new slimBuffer(input, encoding);
    this.__slimBuffer = true;
    if (input && input.__slimBuffer) {
      this.b64 = input.b64;
    } else if (typeof input === "string" && encoding === "base64") {
      this.b64 = input;
    } else if (typeof input === "string") {
      this.b64 = b64OfUnicode(input);
    } else {
      this.b64 = "";
    }
  }

  function b64OfUnicode(text) {
    try {
      return btoa(unescape(encodeURIComponent(text)));
    } catch (e) {
      return "";
    }
  }

  function base64ToBytes(b64) {
    var raw = atob(b64 || "");
    var bytes = new Uint8Array(raw.length);
    for (var i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    return bytes;
  }

  function bytesToBase64(bytes) {
    var chunks = [];
    for (var i = 0; i < bytes.length; i += 8192) {
      chunks.push(String.fromCharCode.apply(null, bytes.subarray(i, i + 8192)));
    }
    return btoa(chunks.join(""));
  }

  window.Buffer = slimBuffer;

  // ------------------------------------------------------------------
  // path
  // ------------------------------------------------------------------

  var pathModule = (function () {
    function normalize(input) {
      var value = String(input || "").replace(/\\/g, "/");
      var absolute = value.charAt(0) === "/";
      var parts = value.split("/");
      var out = [];
      for (var i = 0; i < parts.length; i++) {
        var part = parts[i];
        if (!part || part === ".") continue;
        if (part === "..") {
          if (out.length && out[out.length - 1] !== "..") out.pop();
          else if (!absolute) out.push("..");
        } else {
          out.push(part);
        }
      }
      var joined = out.join("/");
      return (absolute ? "/" : "") + joined;
    }

    function basename(p, ext) {
      var value = normalize(p);
      var name = value.slice(value.lastIndexOf("/") + 1);
      if (ext && name.slice(-ext.length) === ext) name = name.slice(0, -ext.length);
      return name;
    }

    function extname(p) {
      var name = basename(p);
      var index = name.lastIndexOf(".");
      if (index <= 0) return "";
      return name.slice(index);
    }

    function dirname(p) {
      var value = normalize(p);
      var index = value.lastIndexOf("/");
      if (index <= 0) return "/";
      return value.slice(0, index);
    }

    var api = {
      sep: "/",
      delimiter: ":",
      normalize: normalize,
      basename: basename,
      extname: extname,
      dirname: dirname,
      join: function () {
        var parts = Array.prototype.slice.call(arguments);
        return normalize(parts.join("/"));
      },
      resolve: function () {
        var parts = Array.prototype.slice.call(arguments);
        var value = parts.join("/");
        if (value.charAt(0) !== "/") value = boot.userData + "/" + value;
        return normalize(value);
      },
      isAbsolute: function (p) { return String(p).charAt(0) === "/"; },
      relative: function (from, to) { return normalize(to); }
    };
    return api;
  })();

  // ------------------------------------------------------------------
  // fs (all synchronous, served over the loopback bridge)
  // ------------------------------------------------------------------

  var fsModule = {
    existsSync: function (p) {
      if (!p) return false;
      try { return apiSync("fsExists", { path: String(p) }).exists === true; }
      catch (e) { return false; }
    },
    readFileSync: function (p, options) {
      var encoding = typeof options === "string" ? options : (options && options.encoding);
      var asText = !!(encoding && encoding !== "binary");
      var result = apiSync("fsRead", { path: String(p), b64: !asText });
      if (asText) return result.text;
      return base64ToBytes(result.b64);
    },
    writeFileSync: function (p, data, options) {
      if (data && data.__slimBuffer) {
        apiSync("fsWrite", { path: String(p), b64: data.b64 });
      } else if (data instanceof Uint8Array) {
        apiSync("fsWrite", { path: String(p), b64: bytesToBase64(data) });
      } else {
        var encoding = options && options.encoding ? "" : "";
        apiSync("fsWrite", { path: String(p), text: String(data) + encoding });
      }
    },
    appendFileSync: function (p, data) {
      apiSync("fsAppend", { path: String(p), text: String(data) });
    },
    mkdirSync: function (p) {
      apiSync("fsMkdir", { path: String(p) });
    },
    readdirSync: function (p) {
      var result = apiSync("fsList", { path: String(p) });
      return (result.entries || []).map(function (entry) { return entry.name; });
    },
    statSync: function (p) {
      var result = apiSync("fsStat", { path: String(p) });
      return {
        mtimeMs: result.mtimeMs,
        mtime: new Date(result.mtimeMs),
        size: result.size,
        isDirectory: function () { return result.isDir === true; },
        isFile: function () { return result.isDir !== true; }
      };
    },
    unlinkSync: function (p) {
      apiSync("fsDelete", { path: String(p) });
    },
    rmSync: function (p) {
      apiSync("fsDelete", { path: String(p) });
    },
    createReadStream: function () {
      return { pipe: function () { return this; }, on: function () { return this; } };
    },
    createWriteStream: function () {
      return { on: function () { return this; }, end: function () {}, write: function () {} };
    },
    constants: {}
  };

  // ------------------------------------------------------------------
  // os
  // ------------------------------------------------------------------

  var osModule = {
    EOL: "\n",
    homedir: function () { return boot.home; },
    tmpdir: function () { return "/tmp"; },
    platform: function () { return "darwin"; },
    type: function () { return "Darwin"; },
    arch: function () { return "arm64"; }
  };

  // ------------------------------------------------------------------
  // child_process
  // ------------------------------------------------------------------

  var childProcessModule = {
    exec: function (command, options, callback) {
      if (typeof options === "function") { callback = options; options = {}; }
      post("exec", { command: String(command) }).then(function () {
        if (callback) callback(null, "", "");
      }, function (err) {
        if (callback) callback(err, "", String(err));
      });
      return { on: function () { return this; } };
    }
  };

  // ------------------------------------------------------------------
  // winston shim (dist/core/logger.js only needs create/add + file transport)
  // ------------------------------------------------------------------

  function WinstonLogger(options) {
    var self = this;
    var transportList = [];
    var level = (options && options.level) || "info";

    function emit(levelName, message, error) {
      var text = String(message == null ? "" : message) + (error ? " " + String(error) : "");
      for (var i = 0; i < transportList.length; i++) {
        var transport = transportList[i];
        if (transport && transport.__file) {
          if (transport.__file.level && transport.__file.level !== levelName) continue;
          try { fsModule.appendFileSync(transport.__file.filename, text + "\n"); } catch (e) {}
        }
      }
      if (window.__NAOTU_DEBUG__) console.log("[" + levelName + "] " + text);
    }

    this.log = function (levelName, message, error) { emit(levelName, message, error); };
    this.error = function (m, e) { emit("error", m, e); };
    this.warn = function (m, e) { emit("warn", m, e); };
    this.info = function (m, e) { emit("info", m, e); };
    this.debug = function (m, e) { if (level === "debug") emit("debug", m, e); };
    this.http = function (m, e) { emit("http", m, e); };
    this.add = function (transport) { if (transport) transportList.push(transport); };
    this.remove = function () {};
    this.close = function () {};
    self.level = level;
  }

  var winstonShim = {
    Logger: WinstonLogger,
    createLogger: function (options) { return new WinstonLogger(options); },
    format: {
      combine: function () { return { __format: "combine" }; },
      timestamp: function () { return { __format: "timestamp" }; },
      printf: function (fn) { return { __format: "printf", fn: fn }; },
      simple: function () { return { __format: "simple" }; },
      json: function () { return { __format: "json" }; }
    },
    transports: {
      File: function (options) { this.__file = options || {}; },
      Console: function () { this.__console = true; }
    }
  };

  // ------------------------------------------------------------------
  // electron / @electron/remote
  // ------------------------------------------------------------------

  var shellModule = {
    openExternal: function (url) { return post("openExternal", { url: String(url) }); },
    showItemInFolder: function (p) { return post("showItemInFolder", { path: String(p) }); }
  };

  var ipcRenderer = {
    on: function (channel, fn) {
      (listeners[channel] = listeners[channel] || []).push(fn);
      // Deliver anything that arrived before this listener was registered.
      setTimeout(flushEarlyEvents, 0);
      return ipcRenderer;
    },
    once: function (channel, fn) {
      var wrapped = function (event, payload) {
        ipcRenderer.removeListener(channel, wrapped);
        fn(event, payload);
      };
      return ipcRenderer.on(channel, wrapped);
    },
    removeListener: function (channel, fn) {
      var list = listeners[channel];
      if (!list) return ipcRenderer;
      var index = list.indexOf(fn);
      if (index >= 0) list.splice(index, 1);
      return ipcRenderer;
    },
    send: function () { return true; },
    sendSync: function (channel, payload) {
      if (channel === "reqaction" && payload === "exit") {
        post("confirmExit", {});
      }
      return true;
    },
    postMessage: function () {}
  };

  var appModule = {
    getPath: function (name) {
      if (name === "userData" || name === "appData") return boot.userData;
      if (name === "home") return boot.home;
      if (name === "logs") return boot.logDir;
      return boot.userData;
    },
    getLocale: function () { return boot.locale; },
    getVersion: function () { return boot.version; },
    getName: function () { return "desktopnaotu"; },
    quit: function () { return post("quit", {}); },
    exit: function () { return post("quit", {}); },
    whenReady: function () { return Promise.resolve(); },
    on: function () {},
    isPackaged: true
  };

  var webContentsStub = {
    toggleDevTools: function () { return post("toggleDevTools", {}); },
    openDevTools: function () { return post("toggleDevTools", {}); },
    send: function (channel, payload) { window.__naotuEmit(channel, payload); },
    executeJavaScript: function () { return Promise.resolve(); }
  };

  var browserWindowStub = {
    setTitle: function (title) { return post("setTitle", { title: String(title) }); },
    getTitle: function () { return document.title; },
    maximize: function () { return post("maximize", {}); },
    miximize: function () { return post("maximize", {}); },
    minimize: function () { return post("minimize", {}); },
    isDestroyed: function () { return false; },
    setSize: function () {},
    getSize: function () { return [window.outerWidth, window.outerHeight]; },
    webContents: webContentsStub,
    loadURL: function () {},
    show: function () {},
    focus: function () {},
    on: function () {},
    close: function () { return post("confirmExit", {}); }
  };

  var BrowserWindowFactory = function () { return browserWindowStub; };
  BrowserWindowFactory.getFocusedWindow = function () { return browserWindowStub; };
  BrowserWindowFactory.getAllWindows = function () { return [browserWindowStub]; };
  BrowserWindowFactory.fromWebContents = function () { return browserWindowStub; };

  // ---- Menu -------------------------------------------------------

  var menuCallbacks = {};
  var menuModels = {};
  var menuSeq = 0;
  var applicationMenuModel = null;

  function serializeOptions(options) {
    var out = {};
    if (!options || typeof options !== "object") return out;
    if (options.title) out.title = String(options.title);
    if (options.defaultPath) out.defaultPath = String(options.defaultPath);
    if (options.properties) out.properties = options.properties;
    if (Array.isArray(options.filters)) {
      out.filters = options.filters.map(function (filter) {
        return { name: String(filter.name || ""), extensions: filter.extensions || [] };
      });
    }
    return out;
  }

  function buildMenuModel(template) {
    function buildOne(dict) {
      var id = "menuitem-" + (++menuSeq);
      var enabledValue = dict.enabled !== false;
      var checkedValue = !!dict.checked;
      var model = {
        id: id,
        label: dict.label || "",
        type: dict.type || "normal",
        role: dict.role,
        accelerator: dict.accelerator,
        visible: true,
        submenu: undefined
      };
      Object.defineProperty(model, "enabled", {
        get: function () { return enabledValue; },
        set: function (value) {
          enabledValue = !!value;
          if (!dict.role) post("menuEnabled", { id: id, enabled: enabledValue });
        }
      });
      Object.defineProperty(model, "checked", {
        get: function () { return checkedValue; },
        set: function (value) { checkedValue = !!value; }
      });
      Object.defineProperty(model, "click", {
        get: function () { return menuCallbacks[id]; },
        set: function (fn) { menuCallbacks[id] = fn; }
      });
      if (dict.click) menuCallbacks[id] = dict.click;
      menuModels[id] = model;
      if (Array.isArray(dict.submenu)) {
        model.submenu = { items: dict.submenu.map(buildOne) };
      }
      return model;
    }
    return { items: (template || []).map(buildOne) };
  }

  function serializeMenuModel(model) {
    return (model.items || []).map(function (item) {
      var dict = {
        id: item.id,
        label: item.label,
        type: item.type,
        enabled: !!item.enabled,
        checked: !!item.checked
      };
      if (item.accelerator) dict.accelerator = item.accelerator;
      if (item.role) dict.role = item.role;
      if (item.submenu) dict.submenu = serializeMenuModel(item.submenu);
      return dict;
    });
  }

  var menuModule = {
    buildFromTemplate: function (template) { return buildMenuModel(template); },
    setApplicationMenu: function (menu) {
      applicationMenuModel = menu;
      post("setMenu", { template: serializeMenuModel(menu) });
    },
    getApplicationMenu: function () { return applicationMenuModel; },
    setApplicationMenuAsync: function (menu) { return menuModule.setApplicationMenu(menu); }
  };

  window.__naotuMenuClick = function (id, checked) {
    var model = menuModels[id];
    if (model && model.type === "checkbox") {
      model.checked = !!checked;
    }
    var callback = menuCallbacks[id];
    if (typeof callback === "function") {
      try {
        callback(model || { label: "" });
      } catch (e) {
        console.error("menu callback failed", e);
      }
    }
  };

  // ---- remote -----------------------------------------------------

  var remoteModule = {
    app: appModule,
    shell: shellModule,
    dialog: {
      showOpenDialog: function (options) {
        return post("dialogOpen", { options: serializeOptions(options) }).then(function (result) {
          var paths = (result && result.filePaths) || [];
          return { canceled: paths.length === 0, filePaths: paths };
        });
      },
      showSaveDialog: function (options) {
        return post("dialogSave", { options: serializeOptions(options) }).then(function (result) {
          var path = (result && result.filePath) || "";
          return { canceled: path.length === 0, filePath: path };
        });
      },
      showMessageBox: function (options) {
        var text = (options && (options.message || options.title)) || "";
        window.alert(text);
        return Promise.resolve({ response: 0 });
      }
    },
    BrowserWindow: BrowserWindowFactory,
    Menu: menuModule,
    process: null // filled below
  };

  var processModule = {
    argv: boot.argv || [],
    execPath: boot.execPath,
    platform: boot.platform || "darwin",
    arch: "arm64",
    pid: 1,
    env: { NODE_ENV: "production" },
    versions: { node: "20.0.0", electron: "33.0.0", chrome: "120" },
    cwd: function () { return boot.userData; },
    nextTick: function (fn) { setTimeout(fn, 0); },
    on: function () { return processModule; },
    once: function () { return processModule; }
  };
  remoteModule.process = processModule;

  var electronModule = {
    app: appModule,
    shell: shellModule,
    ipcRenderer: ipcRenderer,
    remote: remoteModule,
    BrowserWindow: BrowserWindowFactory,
    Menu: menuModule,
    dialog: remoteModule.dialog,
    clipboard: {
      readText: function () { return ""; },
      writeText: function () {}
    }
  };

  // ------------------------------------------------------------------
  // require()
  // ------------------------------------------------------------------

  var builtins = {
    fs: fsModule,
    path: pathModule,
    os: osModule,
    child_process: childProcessModule,
    electron: electronModule,
    "@electron/remote": remoteModule,
    "electron/remote": remoteModule,
    winston: winstonShim,
    moment: null,   // resolved lazily to the global bundle
    jszip: null,
    ejs: null,
    buffer: { Buffer: slimBuffer }
  };

  function globalModule(name) {
    if (name === "moment") return window.moment;
    if (name === "jszip") return window.JSZip;
    if (name === "ejs") return window.ejs;
    return null;
  }

  var moduleCache = {};

  function resolveId(request, baseDir) {
    if (request.charAt(0) === "/") return pathModule.normalize(request);
    return pathModule.normalize(baseDir + "/" + request);
  }

  function findModuleFile(id) {
    if (fsModule.existsSync(id)) return id;
    if (fsModule.existsSync(id + ".js")) return id + ".js";
    if (fsModule.existsSync(id + "/index.js")) return id + "/index.js";
    return null;
  }

  function requireFrom(baseDir, request) {
    if (builtins.hasOwnProperty(request)) {
      var builtin = builtins[request];
      if (builtin === null) {
        var resolved = globalModule(request);
        if (!resolved) throw new Error("module " + request + " is not available");
        return resolved;
      }
      return builtin;
    }

    var id = resolveId(request, baseDir);
    var file = findModuleFile(id);
    if (!file) throw new Error("cannot find module '" + request + "' from " + baseDir);

    if (moduleCache[file]) return moduleCache[file].exports;

    var code = fsModule.readFileSync(file, "utf8");
    var module = { exports: {}, id: file, filename: file };
    moduleCache[file] = module;

    var dir = pathModule.dirname(file);
    var localRequire = function (next) { return requireFrom(dir, next); };

    try {
      var factory = new Function(
        "require", "module", "exports", "__dirname", "__filename",
        "Buffer", "process", "global", "window",
        code + "\n//# sourceURL=http://127.0.0.1:" + boot.port + file
      );
      factory(localRequire, module, module.exports, dir, file,
              slimBuffer, processModule, window, window);
    } catch (e) {
      delete moduleCache[file];
      throw e;
    }

    return module.exports;
  }

  // Globals the Electron renderer had under nodeIntegration.
  window.require = function (request) { return requireFrom(PAGE_BASE, request); };
  window.process = processModule;
  window.global = window;
  window.__dirname = PAGE_BASE;
  window.__filename = PAGE_BASE + "/index.html";

  // Warm up the early-event queue for the cold-start open-file case.
  if (boot.openFile) {
    setTimeout(function () { window.__naotuDispatchOpenFile({ paths: [boot.openFile] }); }, 0);
  }

  // Headless smoke test (--selftest): load lazily, never part of normal runs.
  if (boot.selftest) {
    var script = document.createElement("script");
    script.src = "/dist/js/selftest.js";
    document.head.appendChild(script);
  }

  window.__NAOTU_DEBUG__ = false;

  // ------------------------------------------------------------------
  // Self-diagnostics (surfaced in the unified log via the diag bridge op)
  // ------------------------------------------------------------------

  window.addEventListener("error", function (event) {
    post("diag", {
      kind: "js-error",
      message: String(event.message),
      source: String(event.filename) + ":" + String(event.lineno) + ":" + String(event.colno)
    }).catch(function () {});
  });

  window.addEventListener("unhandledrejection", function (event) {
    var reason = event.reason;
    post("diag", {
      kind: "js-rejection",
      message: String(reason && reason.message ? reason.message : reason),
      stack: String(reason && reason.stack ? reason.stack : "")
    }).catch(function () {});
  });

  setTimeout(function () {
    var minder = window.minder || (window.editor && window.editor.minder);
    var state = {
      editor: !!window.editor,
      minder: !!minder,
      nodes: (minder && typeof minder.getAllNode === "function") ? minder.getAllNode().length : -1,
      topTab: !!document.querySelector(".top-tab"),
      home: !!document.getElementById("naotu-home"),
      title: document.title,
      vendor: !!window.kityminder,
      angular: !!window.angular,
      jquery: !!window.jQuery,
      bootbox: !!window.bootbox
    };
    post("diag", { kind: "boot-state", state: state }).catch(function () {});
  }, 3000);
})();
