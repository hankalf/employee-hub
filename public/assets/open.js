/* Shows one tile's form inside the hub (iframe), then returns home after a while so the kiosk resets. */
(function () {
  "use strict";
  var H = window.Hub;
  var $ = function (id) { return document.getElementById(id); };
  var m = /^\/open\/t\/([^/]+)$/.exec(location.pathname);
  var id = m ? decodeURIComponent(m[1]) : "";
  var WARN_SECONDS = 30;

  var token = new URLSearchParams(location.search).get("k") || "";
  if (!token) { try { token = sessionStorage.getItem("hub-unlock-" + id) || ""; } catch (e) { /* ignore */ } }

  H.startHeartbeat();
  H.fetchJson("/api/hub?device=" + encodeURIComponent(H.deviceId())).then(function (hub) {
    H.resolveLang(hub.settings);
    H.applyAppearance(hub.appearance);
    H.applyKioskMode(hub.settings, hub.device);
    H.applyLayout(H.resolveLayout(hub));
    var item = hub.tiles.filter(function (x) { return x.id === id; })[0];
    if (item && item.phoneQr) setUpPhoneQr(item);
    document.title = H.pick(hub.settings.hubName) || "Employee Hub";
    $("back-label").textContent = H.t("backToHub");
    if (!item) return showMessage(H.t("notFound"));
    $("title").textContent = H.pick(item.title);
    document.title = H.pick(item.title) + " · " + document.title;
    if (!item.hasLink) return showMessage(H.t("linkMissing"));
    // PIN-protected tiles don't reveal their link until the PIN token is checked.
    if (item.locked) {
      return H.fetchJson("/api/tiles/" + encodeURIComponent(id) + "/link?k=" + encodeURIComponent(token))
        .then(function (link) { show(hub, { id: item.id, title: item.title, description: item.description, open: link.open, locked: true, url: link.url, embedUrl: link.embedUrl, fullPage: link.fullPage }); })
        .catch(function (err) { showMessage(err.status === 403 ? H.t("pinExpired") : H.t("couldNotLoad")); });
    }
    show(hub, item);
  }).catch(function () {
    showMessage(H.t("couldNotLoad"));
  });

  /** A QR code tile: the code, big, for people to scan. Goes home by itself; nobody taps Back after scanning. */
  function showScan(item) {
    var src = "/qr.svg?tile=" + encodeURIComponent(item.id);
    if (item.locked) src += "&k=" + encodeURIComponent(token);
    $("scan-qr").src = src;
    $("scan-qr").alt = H.t("scanTitle");
    $("scan-eyebrow").textContent = H.t("scanTitle");
    $("scan-title").textContent = H.pick(item.title);
    var about = H.pick(item.description);
    $("scan-about").textContent = about || "";
    $("scan-about").hidden = !about;
    $("scan-body").textContent = H.t("scanBody");
    $("scan").hidden = false;
    startIdleTimer(120, { quiet: true });
  }

  function show(hub, item) {
    if (!item.url) return showMessage(H.t("linkMissing"));
    if (item.open === "qr") {
      if (!H.isPhone) return showScan(item);
      item = { title: item.title, url: item.url, fullPage: true }; // already on a phone: just go there
    }
    // The server found that this page refuses to be shown inside another site: open it on its own.
    if (item.fullPage) {
      if (H.wallScreen()) {
        // Wall screen: opening it needs a tap, and it gets its own window that the hub can close again.
        var box = $("frame-msg");
        box.innerHTML = "";
        var go = H.el("button", { type: "button", class: "btn", text: H.pick(item.title) + " ↗" });
        go.addEventListener("click", function () { H.openAway(item.url, hub.settings, function () { location.href = "/kiosk"; }); });
        box.appendChild(go);
        box.hidden = false;
        startIdleTimer(60);
        return;
      }
      if (!H.framed) { location.replace(item.url); return; }
      // Inside a monday.com frame: offer a new tab instead (browsers block opening one without a tap).
      var msg = $("frame-msg");
      msg.innerHTML = "";
      msg.appendChild(H.el("a", { class: "btn", href: item.url, target: "_blank", rel: "noopener", text: H.t("openNewTab") + " ↗" }));
      msg.hidden = false;
      return;
    }

    var newtab = $("newtab");
    newtab.href = item.url;
    newtab.textContent = (H.framed ? H.t("openNewTab") : H.t("openFull")) + " ↗";
    if (H.framed) { newtab.target = "_blank"; newtab.rel = "noopener"; }
    newtab.hidden = false;

    var frame = $("frame");
    frame.title = H.pick(item.title);
    frame.src = item.embedUrl || item.url;
    frame.hidden = false;
    // A site that refuses to be framed shows nothing (the browser blocks it silently) — give people a way out.
    setTimeout(function () {
      var msg = $("frame-msg");
      msg.textContent = H.t("frameBlocked");
      msg.hidden = false;
      msg.className = "frame-msg frame-msg--hint";
    }, 8000);

    startIdleTimer(hub.settings.idleReturnSeconds);
  }

  /** "On your phone" button: a big QR code of this form, so people can finish it on their own phone. */
  function setUpPhoneQr(item) {
    var btn = $("phone-btn"), overlay = $("phone-overlay");
    $("phone-label").textContent = H.t("onPhone");
    btn.hidden = false;
    btn.addEventListener("click", function () {
      $("phone-qr").src = "/qr.svg?tile=" + encodeURIComponent(item.id);
      $("phone-qr").alt = H.t("phoneTitle");
      $("phone-title").textContent = H.t("phoneTitle");
      $("phone-body").textContent = H.t("phoneBody");
      $("phone-close").textContent = H.t("close");
      overlay.hidden = false;
    });
    overlay.addEventListener("click", function () { overlay.hidden = true; });
  }

  function showMessage(text) {
    var msg = $("frame-msg");
    msg.textContent = text;
    msg.hidden = false;
    startIdleTimer(30);
  }

  /**
   * After `total` seconds without any tap on this page, go home. The last 30 seconds show a warning that any tap cancels.
   * `quiet` keeps the warning to the small countdown in the top bar, so nothing covers a QR code someone is scanning.
   */
  function startIdleTimer(total, opts) {
    total = Number(total) || 0;
    if (total <= 0) return;
    var quiet = Boolean(opts && opts.quiet);
    var deadline = Date.now() + total * 1000;
    var overlay = $("idle"), countdown = $("countdown");
    function reset() {
      deadline = Date.now() + total * 1000;
      overlay.hidden = true;
    }
    ["pointerdown", "touchstart", "keydown", "mousemove", "scroll"].forEach(function (ev) { window.addEventListener(ev, reset, { passive: true }); });
    // Taps inside the iframe are invisible to us, but focusing it moves focus away from the page: count that as activity.
    window.addEventListener("blur", reset);
    window.addEventListener("focus", reset);
    setInterval(function () {
      var left = Math.ceil((deadline - Date.now()) / 1000);
      if (left <= 0) { location.href = "/kiosk"; return; }
      if (left <= WARN_SECONDS) {
        overlay.hidden = quiet;
        $("idle-title").textContent = H.t("returning", left);
        $("idle-sub").textContent = H.t("tapToStay");
        countdown.hidden = false;
        countdown.textContent = left + "s";
      } else {
        overlay.hidden = true;
        countdown.hidden = true;
      }
    }, 500);
  }
})();
