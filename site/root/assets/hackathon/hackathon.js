/* The December Hackathon's page, /hackathon/: its clock and schedule, the copy buttons of its
   commands, and "Try the pot", which answers a request the way the validator does.

   The answers are scripts/hackathon/htcpcp.py's, rule for rule: answer(), additions() and
   pot_of() below are that file's, ported. scripts/tests/test_hackathon_page.py runs both on
   the same requests and checks that they agree, which is why this file also loads in node
   (module.exports) and touches the page only in a browser. Everything here is an extra: the
   page reads the same without it. */
(function () {
  "use strict";

  // ── The answer, as scripts/hackathon/htcpcp.py gives it ─────────────────────
  var MENU = ["Cream", "Half-and-half", "Whole-milk", "Part-Skim", "Skim", "Non-Dairy",
              "Vanilla", "Almond", "Raspberry", "Chocolate",
              "Whisky", "Rum", "Kahlua", "Aquavit"];
  var ALCOHOL = ["Whisky", "Rum", "Kahlua", "Aquavit"];
  var SCHEMES = ["koffie", "q%C3%A6hv%C3%A6", "%D9%82%D9%87%D9%88%D8%A9", "akeita", "koffee",
                 "kahva", "kafe", "caf%C3%E8", "%E5%92%96%E5%95%A1", "kava", "k%C3%A1va", "kaffe",
                 "coffee", "kafo", "kohv", "kahvi", "%4Baffee", "%CE%BA%CE%B1%CF%86%CE%AD",
                 "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80", "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC",
                 "%EC%BB%A4%ED%94%BC", "%D0%BA%D0%BE%D1%84%D0%B5", "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F"];
  var CONTENT_TYPES = ["message/coffeepot", "application/coffee-pot-command"];
  var HOST = "localhost:8080";
  var REASONS = { 200: "OK", 406: "Not Acceptable", 418: "I'm a teapot" };

  // str.strip(): Python's whitespace, which is not quite JavaScript's trim()
  var WS = "\\t\\n\\x0b\\x0c\\r\\x1c-\\x1f \\x85\\xa0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000";
  var STRIP = new RegExp("^[" + WS + "]+|[" + WS + "]+$", "g");
  function strip(s) { return s.replace(STRIP, ""); }

  // float(): what Python reads as a number, underscores between digits included
  var FLOAT = /^[+-]?(?:\d(?:_?\d)*(?:\.(?:\d(?:_?\d)*)?)?|\.\d(?:_?\d)*)(?:[eE][+-]?\d(?:_?\d)*)?$/;
  var SPECIAL = /^([+-]?)(inf|infinity|nan)$/i;
  function pyFloat(s) {
    var m = SPECIAL.exec(s);
    if (FLOAT.test(s)) return Number(s.replace(/_/g, ""));
    if (m) return m[2].toLowerCase() === "nan" ? NaN : m[1] === "-" ? -Infinity : Infinity;
    throw new Error("the weight " + JSON.stringify(s) + " is not a number");
  }

  // pot_of(): the pot a request-target names, /pot-N or <coffee-scheme>://<host>/pot-N (its digits)
  function potOf(target) {
    var t = target;
    if (t.charAt(0) !== "/") {
      var i = t.indexOf("://");
      if (i < 0 || SCHEMES.indexOf(t.slice(0, i)) < 0) throw new Error("not a coffee URI: " + target);
      var rest = t.slice(i + 3), j = rest.indexOf("/");
      if (j < 0) throw new Error("not a coffee URI: " + target);
      t = rest.slice(j);
    }
    if (t.slice(0, 5) !== "/pot-" || !/^[0-9]+$/.test(t.slice(5))) throw new Error("not a pot: " + target);
    return t.slice(5);
  }

  // additions(): Accept-Additions as [name, q] pairs, in the order they were asked for
  function additions(header) {
    var out = [];
    String(header == null ? "" : header).split(",").forEach(function (item) {
      if (!strip(item)) return;
      var parts = item.split(";").map(strip), q = 1;
      for (var i = 1; i < parts.length; i++) {
        var p = parts[i], eq = p.indexOf("=");
        if (strip(eq < 0 ? p : p.slice(0, eq)).toLowerCase() === "q") q = pyFloat(strip(eq < 0 ? "" : p.slice(eq + 1)));
      }
      out.push([parts[0], q]);
    });
    return out;
  }

  // answer(): [status, Safe header or null, body]; BREW and POST, and both content types, alike
  function answer(target, body, acceptAdditions) {
    if (/^0+$/.test(potOf(target))) return [418, null, "short and stout"];
    var adds = additions(acceptAdditions), safe = "if-user-awake", i;
    for (i = 0; i < adds.length; i++) if (MENU.indexOf(adds[i][0]) < 0) return [406, null, MENU.join(", ")];
    for (i = 0; i < adds.length; i++) if (ALCOHOL.indexOf(adds[i][0]) >= 0 && adds[i][1] > 0) safe = "no";
    if (body === "stop") return [200, safe, "stopped"];
    var wanted = adds.map(function (a, n) { return { name: a[0], q: a[1], n: n }; })
      .sort(function (a, b) { return -a.q < -b.q ? -1 : -b.q < -a.q ? 1 : a.n - b.n; })  // stable, as sorted()
      .filter(function (a) { return a.q > 0; })
      .map(function (a) { return a.name; });
    return [200, safe, wanted.join(", ") || "black"];
  }

  function utf8Length(s) { return new TextEncoder().encode(s).length; }

  // request(): the bytes a pot receives, as htcpcp.py's request() writes them
  function request(method, target, contentType, body, acceptAdditions) {
    var lines = [method + " " + target + " HTTP/1.1", "Host: " + HOST, "Content-Type: " + contentType];
    if (acceptAdditions != null) lines.push("Accept-Additions: " + acceptAdditions);
    lines.push("Content-Length: " + utf8Length(body));
    return lines.join("\r\n") + "\r\n\r\n" + body;
  }

  // response(): an answer as the pot sends it
  function response(a) {
    var lines = ["HTTP/1.1 " + a[0] + " " + REASONS[a[0]], "Content-Type: text/plain"];
    if (a[1] != null) lines.push("Safe: " + a[1]);
    lines.push("Content-Length: " + utf8Length(a[2]));
    return lines.join("\r\n") + "\r\n\r\n" + a[2];
  }

  // explain(): why the pot answers what it does, in a sentence or two, for Try the pot
  function quote(s) { return "\u201c" + s + "\u201d"; }
  function explain(a, header) {
    var list = additions(header), i;
    if (a[0] === 418) return "pot-0 is a teapot: it answers 418 to every request, whatever else the request asks for.";
    if (a[0] === 406) {
      for (i = 0; i < list.length; i++) if (MENU.indexOf(list[i][0]) < 0) break;
      var name = list[i][0];
      return (name ? quote(name) : "An addition without a name") + " is not on the RFC's menu, so the pot answers 406, with the menu as the body.";
    }
    var drink = a[2] === "stopped" ? "The body is stop, so the pot answers stopped."
      : a[2] === "black" ? "Nothing goes in the cup with a q above 0, so the coffee is black."
      : "In the cup: every addition with a q above 0, highest q first; equal weights keep the order they were asked for.";
    var booze = null;
    for (i = 0; i < list.length; i++) if (ALCOHOL.indexOf(list[i][0]) >= 0 && list[i][1] > 0) { booze = list[i][0]; break; }
    return drink + (booze ? " Safe: no, since " + booze + " is alcohol." : " Safe: if-user-awake, since there is no alcohol with a q above 0.");
  }

  var htcpcp = { MENU: MENU, ALCOHOL: ALCOHOL, SCHEMES: SCHEMES, CONTENT_TYPES: CONTENT_TYPES, HOST: HOST,
                 potOf: potOf, additions: additions, answer: answer, request: request, response: response,
                 explain: explain };
  if (typeof module === "object" && module.exports) module.exports = htcpcp;
  if (typeof document === "undefined") return;

  // ── The page ─────────────────────────────────────────────────────────────────
  function $(s, r) { return (r || document).querySelector(s); }
  function $$(s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); }

  // The clock in the hero, and the schedule under it: what phase the hackathon is in, from the
  // dates hackathon.json gives (data-start, data-deadline) and whether the results are out
  // (data-results, set when the page was generated with the final run's numbers).
  (function () {
    var clock = $(".hk-clock");
    if (!clock) return;
    var start = Date.parse(clock.getAttribute("data-start")),
        deadline = Date.parse(clock.getAttribute("data-deadline")),
        published = clock.getAttribute("data-results") === "1",
        label = $(".hk-clock-l", clock), last = "";
    var digits = {};
    $$("[data-u]", clock).forEach(function (b) { digits[b.getAttribute("data-u")] = b; });
    var LABEL = { vote: "Starts in", build: "Pull requests close in", final: "Final run", results: "Results are in" };
    // each step of the schedule, by phase: done, now, or still to come
    var STEPS = { vote: { vote: "now" },
                  build: { vote: "done", build: "now", prs: "now" },
                  final: { vote: "done", build: "done", prs: "done", final: "now" },
                  results: { vote: "done", build: "done", prs: "done", final: "done", results: "now" } };
    var FILL = { vote: 0, build: 2, final: 3, results: 4 };    // how many legs of the line are lit

    function phase(t) { return t < start ? "vote" : t < deadline ? "build" : published ? "results" : "final"; }
    function two(n) { return n < 10 ? "0" + n : String(n); }
    function set(u, n) {
      var b = digits[u], s = two(n);
      if (b && b.textContent !== s) { b.textContent = s; b.setAttribute("data-g", s.replace(/\d/g, "8")); }
    }
    function show(p) {
      clock.setAttribute("data-phase", p);
      document.documentElement.setAttribute("data-hk-phase", p);
      if (label) label.textContent = LABEL[p];
      $$(".hk-ph").forEach(function (li) {
        var st = STEPS[p][li.getAttribute("data-ph")] || "";
        li.classList.toggle("done", st === "done");
        li.classList.toggle("now", st === "now");
        if (st === "now") li.setAttribute("aria-current", "step"); else li.removeAttribute("aria-current");
      });
      var line = $(".hk-phases");
      if (line) line.style.setProperty("--hk-fill", String(FILL[p]));
      // the poll closes when the hackathon starts: until hackathon.json names the language, the
      // button shows the poll's result instead
      var vote = $("[data-vote] span");
      if (vote) vote.textContent = p === "vote" ? "Vote for the language" : "See the poll's result";
    }
    function tick() {
      var t = Date.now(), p = phase(t);
      if (p !== last) { show(p); last = p; }
      if (p !== "vote" && p !== "build") return;
      var s = Math.max(0, Math.floor(((p === "vote" ? start : deadline) - t) / 1000));
      set("d", Math.floor(s / 86400)); set("h", Math.floor(s % 86400 / 3600));
      set("m", Math.floor(s % 3600 / 60)); set("s", s % 60);
    }
    tick();
    // on the second, every second
    setTimeout(function () { tick(); setInterval(tick, 1000); }, 1000 - Date.now() % 1000);
  })();

  // A question of the FAQ named in the address opens.
  function openAsked() {
    var id = decodeURIComponent(location.hash.slice(1)), d = id && document.getElementById(id);
    if (d && d.tagName === "DETAILS") d.open = true;
  }
  openAsked();
  window.addEventListener("hashchange", openAsked);

  // Copy buttons on the commands to get started.
  var said = $("#hkSaid");
  function copied(b, ok) {
    b.textContent = ok ? "Copied" : "Press Ctrl+C";
    b.classList.toggle("ok", ok);
    if (said) said.textContent = ok ? "Copied to the clipboard" : "";
    clearTimeout(b._t);
    b._t = setTimeout(function () { b.textContent = "Copy"; b.classList.remove("ok"); }, 1600);
  }
  $$(".hk-code").forEach(function (box) {
    var code = $("code", box);
    if (!code) return;
    var b = document.createElement("button");
    b.type = "button"; b.className = "hk-copy"; b.textContent = "Copy";
    b.setAttribute("aria-label", "Copy " + (box.getAttribute("data-what") || "this"));
    b.addEventListener("click", function () {
      var text = code.textContent;
      if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(text).then(function () { copied(b, true); }, function () { copied(b, false); });
        return;
      }
      var r = document.createRange();
      r.selectNodeContents(code);
      var sel = window.getSelection();
      sel.removeAllRanges(); sel.addRange(r);
      var ok = false;
      try { ok = document.execCommand("copy"); } catch (e) { ok = false; }
      if (ok) sel.removeAllRanges();
      copied(b, ok);
    });
    box.appendChild(b);
  });

  // Try the pot: the request the form describes, and the answer the validator wants for it.
  (function () {
    var form = $("#hkTry");
    if (!form) return;
    var box = form.closest(".hk-try") || form;
    var adds = form.elements.adds, req = $("#hkReq"), res = $("#hkRes"), code = $("#hkCode"), why = $("#hkWhy");
    function val(n) { return form.elements[n].value; }
    function render() {
      var target = (val("scheme") ? val("scheme") + "://" + HOST : "") + "/pot-" + val("pot"),
          body = (form.querySelector("input[name='body']:checked") || {}).value || "start",
          header = strip(adds.value) ? adds.value : null;
      req.textContent = request(val("method"), target, val("ctype"), body, header).replace(/\r\n/g, "\n");
      try {
        var a = answer(target, body, header);
        res.textContent = response(a).replace(/\r\n/g, "\n");
        code.textContent = a[0] + " " + REASONS[a[0]];
        code.className = "hk-status s" + a[0];
        why.textContent = explain(a, header);
      } catch (e) {
        res.textContent = "";
        code.textContent = "no answer";
        code.className = "hk-status bad";
        why.textContent = "The validator never sends this: " + e.message + ".";
      }
    }
    function pick(list) { return list[Math.floor(Math.random() * list.length)]; }
    function shuffle() {
      var kind = Math.random(), names = MENU.slice().sort(function () { return Math.random() - 0.5; }).slice(0, Math.floor(Math.random() * 4));
      if (kind < 0.12) names.splice(Math.floor(Math.random() * (names.length + 1)), 0, pick(["Sugar", "Ketchup", "Honey", "Salt"]));
      form.elements.method.value = Math.random() < 0.25 ? "POST" : "BREW";
      form.elements.ctype.value = Math.random() < 0.25 ? CONTENT_TYPES[1] : CONTENT_TYPES[0];
      form.elements.pot.value = String(kind > 0.88 ? 0 : 1 + Math.floor(Math.random() * 9));
      form.elements.scheme.value = Math.random() < 0.4 ? pick(SCHEMES) : "";
      (form.querySelector("input[name='body'][value='" + (Math.random() < 0.15 ? "stop" : "start") + "']") || {}).checked = true;
      adds.value = names.map(function (n) { var r = Math.random(); return r < 0.4 ? n : n + ";q=" + (r < 0.5 ? "0" : "0." + Math.floor(Math.random() * 10)); }).join(", ");
      render();
    }
    form.addEventListener("input", render);
    form.addEventListener("change", render);
    form.addEventListener("submit", function (e) { e.preventDefault(); });
    box.addEventListener("click", function (e) {
      var b = e.target.closest ? e.target.closest("button") : null;
      if (!b) return;
      if (b.hasAttribute("data-add")) {
        var v = adds.value.replace(/[\s,]+$/, "");
        adds.value = (v ? v + ", " : "") + b.getAttribute("data-add");
      } else if (b.hasAttribute("data-clear")) {
        adds.value = "";
      } else if (b.hasAttribute("data-shuffle")) {
        shuffle();
        return;
      } else return;
      render();
    });
    render();
  })();
})();
