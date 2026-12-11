/**
 * selftest.js - headless smoke test for the SlimNaotu port.
 * SLIM-CHANGES: part of the Swift-native port.
 *
 * Loaded only when the shell is launched with `--selftest` (see node-shim.js).
 * It exercises the real modules from dist/ — importJson, saveKm, openKm,
 * exportData (text / svg / png), FreeMind export and .mm import — through the
 * same bridge the UI uses, then reports every result to the unified log.
 */
(function () {
  "use strict";

  var results = [];
  function check(name, ok, detail) {
    results.push({ name: name, ok: !!ok, detail: detail == null ? "" : String(detail).slice(0, 200) });
  }

  function ready() {
    return !!(window.minder && window.editor);
  }

  function waitFor(test, timeoutMs, label) {
    return new Promise(function (resolve, reject) {
      var start = Date.now();
      (function poll() {
        var value = false;
        try { value = test(); } catch (e) { value = false; }
        if (value) return resolve(value);
        if (Date.now() - start > timeoutMs) return reject(new Error("timeout: " + label));
        setTimeout(poll, 150);
      })();
    });
  }

  function run() {
    var fs = window.require("fs");
    var io = window.require("./core/io");
    var fileMod = window.require("./lib/file");
    var mindmap = window.require("./lib/mindmap");
    var base = window.require("./lib/base");
    var dir = "/tmp/slimnaotu-selftest";

    var kmPath = dir + "/smoke.km";
    var mmPath = dir + "/smoke.mm";
    var pngPath = dir + "/smoke.png";

    var report = { kind: "selftest", results: results };

    waitFor(ready, 15000, "minder ready").then(function () {
      try { fs.mkdirSync(dir); } catch (e) {}
      check("mkdir", fs.existsSync(dir));

      var sample = {
        root: {
          data: { text: "测试中心" },
          children: [
            { data: { text: "子节点一" } },
            { data: { text: "子节点二", note: "备注内容", priority: 2 } }
          ]
        },
        template: "filetree",
        theme: "fresh-blue"
      };

      window.minder.importJson(sample);
      check("importJson", window.minder.getAllNode().length === 3, window.minder.getAllNode().length);

      fileMod.saveKm(kmPath);
      var exists = fs.existsSync(kmPath);
      check("saveKm exists", exists);

      if (exists) {
        var saved = io.readJson(kmPath);
        check("saveKm content", saved && saved.root && saved.root.data.text === "测试中心");
        check("saveKm children", saved && saved.root.children && saved.root.children.length === 2);
        check("saveKm currentKm", base.naotuBase.getCurrentKm() === kmPath);
      }

      // Export protocols (text / svg / png) - the same calls exportDialog makes.
      return window.minder.exportData("text", { download: true, filename: "smoke.txt" })
        .then(function (text) {
          check("export text", typeof text === "string" && text.indexOf("测试中心") >= 0, text && text.slice(0, 40));
        }, function (e) { check("export text", false, e && e.message); })
        .then(function () {
          return window.minder.exportData("svg", { download: true, filename: "smoke.svg" });
        })
        .then(function (svg) {
          check("export svg", typeof svg === "string" && svg.indexOf("<svg") >= 0, svg && svg.length);
        }, function (e) { check("export svg", false, e && e.message); })
        .then(function () {
          return window.minder.exportData("png", { download: true, filename: "smoke.png" });
        })
        .then(function (png) {
          var okB64 = typeof png === "string" && png.indexOf("base64,") >= 0;
          check("export png", okB64);
          if (okB64) {
            var raw = png.replace(/^data:image\/\w+;base64,/, "");
            fs.writeFileSync(pngPath, new Buffer(raw, "base64"));
            check("write png buffer", fs.existsSync(pngPath) && fs.statSync(pngPath).size > 1000,
                  fs.existsSync(pngPath) ? fs.statSync(pngPath).size : 0);
          }
        }, function (e) { check("export png", false, e && e.message); })
        .then(function () {
          var mmXml = mindmap.exportMindmap(window.minder.exportJson());
          check("export FreeMind xml", typeof mmXml === "string" && mmXml.indexOf("<map") >= 0, mmXml.length);
          io.writeText(mmPath, mmXml);
          check("write .mm", fs.existsSync(mmPath));

          var imported = mindmap.loadMindmap(mmPath);
          check("import .mm nodes", imported && imported.root && imported.root.children
                ? 1 + imported.root.children.length : 0,
                imported && imported.root && imported.root.data.text);
        })
        .then(function () {
          // XMind import: build a minimal modern .xmind (zip with content.json).
          var xmindPath = dir + "/smoke.xmind";
          var zip = new window.JSZip();
          zip.file("content.json", JSON.stringify([{
            id: "sheet-1", class: "sheet", title: "Sheet",
            rootTopic: {
              id: "root", class: "topic", title: "XMind根",
              children: { attached: [{ id: "c1", class: "topic", title: "子主题" }] }
            }
          }]));

          var xmindMod = window.require("./lib/xmind");
          return zip.generateAsync({ type: "base64" }).then(function (b64) {
            fs.writeFileSync(xmindPath, new Buffer(b64, "base64"));
            check("write .xmind", fs.existsSync(xmindPath));
            return xmindMod.loadXmind(xmindPath);
          }).then(function (km) {
            check("xmind import", km && km.root && km.root.data.text === "XMind根" &&
                  km.root.children && km.root.children.length === 1,
                  km && km.root && km.root.data.text);
          }, function (e) { check("xmind import", false, e && e.message); });
        }, function (e) { check("xmind", false, e && e.message); })
        .then(function () {
          // Re-open the saved .km exactly like File > Open does.
          fileMod.openKm(kmPath);
          check("openKm nodes", window.minder.getAllNode().length === 3);
          check("openKm currentKm", base.naotuBase.getCurrentKm() === kmPath, base.naotuBase.getCurrentKm());
        }, function (e) { check("openKm", false, e && e.message); })
        .then(function () {
          report.results = results;
          window.webkit.messageHandlers.naotuBridge.postMessage(
            JSON.stringify({ id: "selftest-report", op: "diag", args: report })
          );
        })
        .catch(function (e) {
          check("exception", false, e && (e.message || e));
          report.results = results;
          window.webkit.messageHandlers.naotuBridge.postMessage(
            JSON.stringify({ id: "selftest-report", op: "diag", args: report })
          );
        });
    }, function (error) {
      check("boot", false, error.message);
      report.results = results;
      window.webkit.messageHandlers.naotuBridge.postMessage(
        JSON.stringify({ id: "selftest-report", op: "diag", args: report })
      );
    });
  }

  setTimeout(run, 1500);
})();
