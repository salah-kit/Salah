/* Salah website progressive enhancement:
   1. Selects the current prayer sky from the visitor's local clock (never asks for location).
   2. Renders the Hero day arc for the active period and eases the sun into place over 900 ms
      (skipped under prefers-reduced-motion: reduce).
   3. Highlights the active section in the Privacy Policy table of contents while scrolling. */
(function () {
  "use strict";

  var VALID_PHASES = { fajr: true, dhuhr: true, asr: true, maghrib: true, isha: true };

  function phaseForClock(date) {
    var minutes = date.getHours() * 60 + date.getMinutes();
    if (minutes >= 240 && minutes < 360) return "fajr";
    if (minutes >= 360 && minutes < 930) return "dhuhr";
    if (minutes >= 930 && minutes < 1110) return "asr";
    if (minutes >= 1110 && minutes < 1200) return "maghrib";
    return "isha";
  }

  var hasOwn = Object.prototype.hasOwnProperty;

  function resolvePhase() {
    try {
      var param = new URLSearchParams(window.location.search).get("phase");
      if (param && hasOwn.call(VALID_PHASES, param)) return param;
    } catch (_) {
      /* ignore URLSearchParams errors */
    }
    return phaseForClock(new Date());
  }

  var phase = resolvePhase();
  document.documentElement.setAttribute("data-phase", phase);

  /* ------------------------------------------------------------------------
     Hero Day Arc (Makkah, 2 June 2026)
     ------------------------------------------------------------------------ */
  var SUNRISE = 338; /* 5:38 AM */
  var MAGHRIB = 1140; /* 7:00 PM */
  var SPAN = MAGHRIB - SUNRISE; /* 802 min */
  var T_MIN = -0.19;
  var T_MAX = 1.19;

  var PRAYERS = [
    { key: "fajr", minutes: 251, en: ["Fajr", "4:11"], ar: ["الفجر", "٤:١١"] },
    { key: "sunrise", minutes: 338, en: ["Sunrise", "5:38"], ar: ["الشروق", "٥:٣٨"] },
    { key: "dhuhr", minutes: 739, en: ["Dhuhr", "12:19"], ar: ["الظهر", "١٢:١٩"] },
    { key: "asr", minutes: 935, en: ["Asr", "3:35"], ar: ["العصر", "٣:٣٥"] },
    { key: "maghrib", minutes: 1140, en: ["Maghrib", "7:00"], ar: ["المغرب", "٧:٠٠"] },
    { key: "isha", minutes: 1230, en: ["Isha", "8:30"], ar: ["العشاء", "٨:٣٠"] }
  ];

  var PHASE_STATE = {
    fajr: { sunMinutes: 260, next: "dhuhr" },
    dhuhr: { sunMinutes: 799, next: "asr" },
    asr: { sunMinutes: 975, next: "maghrib" },
    maghrib: { sunMinutes: 1160, next: "isha" },
    isha: { sunMinutes: 1290, next: null }
  };

  function toParam(minutes) {
    return (minutes - SUNRISE) / SPAN;
  }

  function pointOnArc(cfg, t, isRtl) {
    var x = cfg.x0 + cfg.span * t;
    if (isRtl) x = cfg.width - x;
    var y = cfg.horizon - cfg.amp * Math.sin(Math.PI * t);
    return { x: x, y: y };
  }

  function buildArcPath(cfg, tStart, tEnd, isRtl, steps) {
    var parts = [];
    for (var i = 0; i <= steps; i++) {
      var t = tStart + ((tEnd - tStart) * i) / steps;
      var pt = pointOnArc(cfg, t, isRtl);
      parts.push((i === 0 ? "M" : "L") + pt.x.toFixed(2) + " " + pt.y.toFixed(2));
    }
    return parts.join(" ");
  }

  function svgEl(tag, attrs) {
    var el = document.createElementNS("http://www.w3.org/2000/svg", tag);
    if (attrs) {
      for (var k in attrs) {
        if (Object.prototype.hasOwnProperty.call(attrs, k)) {
          el.setAttribute(k, String(attrs[k]));
        }
      }
    }
    return el;
  }

  var CONFIGS = {
    desktop: {
      width: 1440,
      height: 880,
      x0: 220,
      span: 1000,
      horizon: 600,
      amp: 470,
      dotPassed: 5,
      dotFuture: 4.25,
      dotNext: 6.75,
      sunHalo: 28,
      sunDot: 7.5,
      labels: {
        fajr: { dx: 14, dy: 5, anchor: "start" },
        sunrise: { dx: -8, dy: -20, anchor: "end" },
        dhuhr: { dx: 0, dy: -22, anchor: "middle" },
        asr: { dx: 16, dy: 6, anchor: "start" },
        maghrib: { dx: 8, dy: -20, anchor: "start" },
        isha: { dx: -14, dy: 5, anchor: "end" }
      }
    },
    phone: {
      width: 390,
      height: 430,
      x0: 68,
      span: 254,
      horizon: 292,
      amp: 202,
      dotPassed: 4,
      dotFuture: 3.25,
      dotNext: 4.75,
      sunHalo: 19,
      sunDot: 5.25,
      labels: {
        fajr: { dx: 11, dy: 4, anchor: "start" },
        sunrise: { dx: 6, dy: 20, anchor: "start" },
        dhuhr: { dx: 0, dy: -18, anchor: "middle" },
        asr: { dx: 12, dy: 4, anchor: "start" },
        maghrib: { dx: -6, dy: 20, anchor: "end" },
        isha: { dx: -11, dy: 4, anchor: "end" }
      }
    }
  };

  function renderDayArc(svg, cfg, activePhase, isRtl) {
    var state = PHASE_STATE[activePhase] || PHASE_STATE.dhuhr;
    var sunT = toParam(state.sunMinutes);
    var startT = sunT >= 0 ? 0 : T_MIN;

    while (svg.firstChild) svg.removeChild(svg.firstChild);

    /* Horizon line */
    svg.appendChild(
      svgEl("line", {
        class: "arc-horizon",
        x1: 0,
        y1: cfg.horizon,
        x2: cfg.width,
        y2: cfg.horizon
      })
    );

    /* Full track ahead */
    svg.appendChild(
      svgEl("path", {
        class: "arc-track",
        d: buildArcPath(cfg, T_MIN, T_MAX, isRtl, 84)
      })
    );

    /* Path so far (animated) */
    var progressPath = svgEl("path", {
      class: "arc-progress",
      d: buildArcPath(cfg, T_MIN, sunT, isRtl, 64)
    });
    svg.appendChild(progressPath);

    /* Prayer marks & labels */
    for (var i = 0; i < PRAYERS.length; i++) {
      var p = PRAYERS[i];
      var pt = pointOnArc(cfg, toParam(p.minutes), isRtl);
      var isNext = state.next === p.key;
      var isPassed = p.minutes <= state.sunMinutes;

      var dotClass = isNext
        ? "arc-dot-next"
        : isPassed
        ? "arc-dot-passed"
        : "arc-dot-future";
      var dotRadius = isNext
        ? cfg.dotNext
        : isPassed
        ? cfg.dotPassed
        : cfg.dotFuture;

      svg.appendChild(
        svgEl("circle", {
          class: dotClass,
          cx: pt.x.toFixed(2),
          cy: pt.y.toFixed(2),
          r: dotRadius
        })
      );

      var placement = cfg.labels[p.key];
      var lx = pt.x + (isRtl ? -placement.dx : placement.dx);
      var ly = pt.y + placement.dy;
      var pair = isRtl ? p.ar : p.en;

      var textEl = svgEl("text", {
        class: isNext ? "arc-label arc-label-next" : "arc-label",
        x: lx.toFixed(2),
        y: ly.toFixed(2),
        "text-anchor": placement.anchor
      });

      if (isRtl) {
        textEl.setAttribute("direction", "rtl");
      }

      var nameSpan = svgEl("tspan", { class: "arc-label-name" });
      nameSpan.textContent = pair[0];
      textEl.appendChild(nameSpan);

      var sepSpan = svgEl("tspan", { class: "arc-label-time" });
      sepSpan.textContent = "\u2002";
      textEl.appendChild(sepSpan);

      var timeSpan = svgEl("tspan", { class: "arc-label-time" });
      timeSpan.textContent = pair[1];
      textEl.appendChild(timeSpan);

      svg.appendChild(textEl);
    }

    /* Sun halo & dot */
    var sunPos = pointOnArc(cfg, sunT, isRtl);
    var sunHalo = svgEl("circle", {
      class: "arc-sun-halo",
      cx: sunPos.x.toFixed(2),
      cy: sunPos.y.toFixed(2),
      r: cfg.sunHalo
    });
    var sunDot = svgEl("circle", {
      class: "arc-sun-dot",
      cx: sunPos.x.toFixed(2),
      cy: sunPos.y.toFixed(2),
      r: cfg.sunDot
    });
    svg.appendChild(sunHalo);
    svg.appendChild(sunDot);

    /* Single site animation: ease sun along arc from sunrise to now in 900 ms */
    var reduceMotion =
      window.matchMedia &&
      window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (reduceMotion || typeof window.requestAnimationFrame !== "function") {
      return;
    }

    var duration = 900;
    var startTime = null;

    function tick(now) {
      if (startTime === null) startTime = now;
      var elapsed = now - startTime;
      var progress = Math.min(1, elapsed / duration);
      var eased = 1 - Math.pow(1 - progress, 3);
      var t = startT + (sunT - startT) * eased;
      var pos = pointOnArc(cfg, t, isRtl);

      sunHalo.setAttribute("cx", pos.x.toFixed(2));
      sunHalo.setAttribute("cy", pos.y.toFixed(2));
      sunDot.setAttribute("cx", pos.x.toFixed(2));
      sunDot.setAttribute("cy", pos.y.toFixed(2));
      progressPath.setAttribute("d", buildArcPath(cfg, T_MIN, t, isRtl, 56));

      if (progress < 1) {
        window.requestAnimationFrame(tick);
      }
    }

    /* Set initial frame at sunrise before first animation frame */
    var initPos = pointOnArc(cfg, startT, isRtl);
    sunHalo.setAttribute("cx", initPos.x.toFixed(2));
    sunHalo.setAttribute("cy", initPos.y.toFixed(2));
    sunDot.setAttribute("cx", initPos.x.toFixed(2));
    sunDot.setAttribute("cy", initPos.y.toFixed(2));
    progressPath.setAttribute("d", buildArcPath(cfg, T_MIN, startT, isRtl, 40));

    window.requestAnimationFrame(tick);
  }

  function initDayArcs() {
    var arcs = document.querySelectorAll("svg[data-day-arc]");
    if (!arcs.length) return;
    var isRtl = document.documentElement.dir === "rtl";
    for (var i = 0; i < arcs.length; i++) {
      var kind = arcs[i].getAttribute("data-day-arc");
      if (CONFIGS[kind]) {
        renderDayArc(arcs[i], CONFIGS[kind], phase, isRtl);
      }
    }
  }

  /* ------------------------------------------------------------------------
     Privacy Policy Table of Contents Scroll-Spy
     ------------------------------------------------------------------------ */
  function initPrivacyToc() {
    var links = document.querySelectorAll(".toc-link[href^='#']");
    if (!links.length) return;

    var linkById = Object.create(null);
    var sectionById = Object.create(null);
    var sections = [];
    for (var i = 0; i < links.length; i++) {
      var id = decodeHashId(links[i].getAttribute("href"));
      var target = document.getElementById(id);
      if (target) {
        linkById[id] = links[i];
        sectionById[id] = target;
        sections.push({ id: id, el: target });
      }
    }
    if (!sections.length) return;

    var pinnedId = null;
    var pinnedY = null;
    var settleTimer = null;

    function decodeHashId(hash) {
      var raw = hash ? hash.slice(1) : "";
      try {
        return decodeURIComponent(raw);
      } catch (e) {
        return raw;
      }
    }

    function setActive(id) {
      if (!linkById[id]) return;
      for (var k in linkById) {
        if (k === id) {
          linkById[k].setAttribute("aria-current", "true");
        } else {
          linkById[k].removeAttribute("aria-current");
        }
      }
    }

    function clearSettleTimer() {
      if (settleTimer !== null) {
        window.clearTimeout(settleTimer);
        settleTimer = null;
      }
    }

    function clearPin() {
      clearSettleTimer();
      pinnedId = null;
      pinnedY = null;
    }

    function finishSettle() {
      clearSettleTimer();
      if (!pinnedId) return;
      var targetEl = sectionById[pinnedId];
      if (targetEl) {
        var scrollMargin = parseFloat(window.getComputedStyle(targetEl).scrollMarginTop) || 0;
        var maxY = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        var expectedY = Math.max(
          0,
          Math.min(maxY, window.scrollY + targetEl.getBoundingClientRect().top - scrollMargin)
        );
        if (Math.abs(window.scrollY - expectedY) > 60) {
          clearPin();
          updateFromScroll();
          return;
        }
      }
      pinnedY = window.scrollY;
    }

    function scheduleSettle(delay) {
      clearSettleTimer();
      settleTimer = window.setTimeout(finishSettle, delay);
    }

    function pin(id) {
      if (!linkById[id]) return;
      pinnedId = id;
      pinnedY = null;
      setActive(id);
      scheduleSettle(350);
    }

    function updateFromScroll() {
      if (pinnedId) {
        if (pinnedY === null) return;
        if (Math.abs(window.scrollY - pinnedY) < 40) return;
        clearPin();
      }
      var y = window.scrollY;
      var activeId = sections[0].id;
      for (var s = 0; s < sections.length; s++) {
        if (sections[s].el.getBoundingClientRect().top <= 140) {
          activeId = sections[s].id;
        }
      }
      var atBottom =
        window.innerHeight + y >=
        document.documentElement.scrollHeight - 4;
      if (atBottom && sections[sections.length - 1].el.getBoundingClientRect().top <= window.innerHeight * 0.65) {
        activeId = sections[sections.length - 1].id;
      }
      setActive(activeId);
    }

    for (var j = 0; j < links.length; j++) {
      links[j].addEventListener("click", function (e) {
        if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) {
          return;
        }
        var hashId = decodeHashId(this.getAttribute("href"));
        pin(hashId);
      });
    }

    window.addEventListener("wheel", clearPin, { passive: true });
    window.addEventListener("touchmove", clearPin, { passive: true });
    window.addEventListener("keydown", function (e) {
      var key = e.key;
      if (
        key === "ArrowUp" ||
        key === "ArrowDown" ||
        key === "PageUp" ||
        key === "PageDown" ||
        key === "Home" ||
        key === "End" ||
        key === " "
      ) {
        clearPin();
      }
    });
    window.addEventListener("scrollend", function () {
      if (pinnedId && pinnedY === null) {
        finishSettle();
      }
    });
    window.addEventListener("hashchange", function () {
      var hashId = decodeHashId(window.location.hash);
      if (hashId && linkById[hashId]) {
        pin(hashId);
      } else {
        clearPin();
        updateFromScroll();
      }
    });

    var initialHashId = decodeHashId(window.location.hash);
    if (initialHashId && linkById[initialHashId]) {
      pin(initialHashId);
    } else {
      updateFromScroll();
    }

    var scheduled = false;
    window.addEventListener(
      "scroll",
      function () {
        if (pinnedId && pinnedY === null) {
          scheduleSettle(180);
        }
        if (scheduled) return;
        scheduled = true;
        window.requestAnimationFrame(function () {
          scheduled = false;
          updateFromScroll();
        });
      },
      { passive: true }
    );
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", function () {
      initDayArcs();
      initPrivacyToc();
    });
  } else {
    initDayArcs();
    initPrivacyToc();
  }
})();
