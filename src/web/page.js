// Sam's Morning: Sam's page. It reads three answers of the API with Sam's login - GET /dashboard (tasks 1-4, the
// data loaded, Friday's snapshot and the weekend), GET /morning/numbers (the three tiers: the usable stock count) and
// GET /morning/decisions (the strip and the decisions, from their SCO issues) - and builds the page from their
// fields. Every value goes into the page as text (textContent, new elements). Sam decides with POST /morning/decide:
// the row and the strip change at once, SCO's confirmation comes into the row about 5 s later; the priority rule
// (POST /morning/rules) changes the recommended option at once; Start over (POST /morning/start-over) is a request
// to the keeper of the state, the page follows it until the decisions are ready again. On the open demo each visitor
// takes a seat first (POST /morning/seat, a cookie): the decisions, the rule and Start over are his seat's own; with
// every seat busy the page is read only.
"use strict";
(function () {
  const cfg = window.HOLIDAYRUSH || {};
  const API = "/api/holidayrush";
  // the IRIS BI dashboard printed as Sam's Monday sheet (GET /bi/pdf)
  const MONDAY_SHEET = "Holiday Rush/Monday sheet";
  // the video of the app, linked next to the read-only line of the demo when set
  const VIDEO_URL = "";
  const SCREEN_HOUR = "07:00";
  // how often the list is read: while a Decide waits for SCO, while the page starts over, otherwise
  const POLL_DECIDING_MS = 2000, POLL_RESETTING_MS = 1000, POLL_IDLE_MS = 15000;
  let auth = null;
  try { auth = sessionStorage.getItem("holidayrush.auth"); } catch (e) { /* no storage: sign in again */ }
  if (!auth && cfg.demoLogin) auth = "Basic " + btoa(cfg.demoLogin.user + ":" + cfg.demoLogin.password);

  const $ = id => document.getElementById(id);
  // an element with a class and children: strings become text nodes, never markup
  function el(tag, cls, ...kids) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    for (const k of kids) {
      if (k === null || k === undefined || k === false) continue;
      e.append(k instanceof Node ? k : String(k));
    }
    return e;
  }
  function link(text, href, onClick) {
    const a = el("a", null, text);
    a.href = href || "#";
    if (onClick) a.addEventListener("click", e => { e.preventDefault(); onClick(a); });
    return a;
  }
  function button(text, cls, onClick) {
    const b = el("button", cls, text);
    b.type = "button";
    b.addEventListener("click", e => { e.preventDefault(); e.stopPropagation(); onClick(b); });
    return b;
  }

  // ---- formatting
  const num = x => typeof x === "number" ? x.toLocaleString("en-US") : "-";
  const usd = x => typeof x === "number" ? "$" + x.toLocaleString("en-US", {minimumFractionDigits: 2, maximumFractionDigits: 2}) : "-";
  const DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  const LONGDAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const asDate = iso => new Date(String(iso).slice(0, 10) + "T00:00:00Z");
  const dm = iso => iso ? asDate(iso).getUTCDate() + " " + MONTHS[asDate(iso).getUTCMonth()] : "-";
  const wdm = iso => iso ? DAYS[asDate(iso).getUTCDay()] + " " + dm(iso) : "-";
  const longDay = iso => LONGDAYS[asDate(iso).getUTCDay()] + " " + dm(iso);
  const range = (a, b) => asDate(a).getUTCMonth() === asDate(b).getUTCMonth()
    ? asDate(a).getUTCDate() + "\u2013" + dm(b) : dm(a) + " \u2013 " + dm(b);
  const lotsLine = g => g ? num(g.lots) + " lots \u00b7 " + num(g.units) + " units \u00b7 " + usd(g.usd) : "-";
  const days = d => num(d) + (d === 1 ? " day" : " days");
  const weatherSource = (s, asOf) => s === "saved" ? "Open-Meteo forecast for the warehouse, saved " + wdm(asOf) + " " + String(asOf).slice(0, 4)
    : s === "open-meteo" ? "live forecast" : "sample weather data";

  // ---- the state of the page
  const S = {
    dash: null, count: null, dec: null,
    pending: {},     // decision -> {option, issue}: Decides sent, not answered yet (the row shows them at once)
    failed: {},      // decision -> reason: the last Decide of the row was refused
    open: new Set(), // rows opened by Sam
    sco: new Set(),  // rows with the SCO answer shown
    scoText: {},     // decision -> the last SCO answer shown
    scoAnswer: {},   // decision -> the same answer, for the line of its fields
    mine: false,     // this page decided or started over: no "Decided here ... ago"
    readOnly: false, // every demo seat is busy: the buttons are off
    seat: false,     // the visitor decides on a demo seat of his own, not on Sam's own page
    timer: null
  };

  // ---- the API
  function call(path, method, body) {
    const headers = auth ? {Authorization: auth} : {};
    if (body !== undefined) headers["Content-Type"] = "application/json";
    // same-origin: the cookie of the demo seat goes with the calls
    return fetch(API + path, {method: method || "GET", headers, credentials: "same-origin", body: body === undefined ? undefined : JSON.stringify(body)})
      .then(r => r.text().then(text => {
        let json = null;
        try { json = text ? JSON.parse(text) : null; } catch (e) { json = null; }
        if (r.status === 401) { const e = new Error("sign in"); e.login = true; throw e; }
        if (!r.ok) {
          const e = new Error((json && (json.error || json.reason)) || (path + " answered " + r.status));
          e.status = r.status;
          e.reason = json && json.reason;
          throw e;
        }
        return json;
      }));
  }
  const get = path => call(path);

  function showLogin(message) {
    $("today").hidden = true;
    $("tabs").hidden = true;
    $("startOver").hidden = true;
    $("login").hidden = false;
    $("loginError").textContent = message || "";
  }
  function showError(message) {
    const e = $("error");
    e.textContent = "Could not load the numbers: " + message;
    e.hidden = false;
  }

  $("login").addEventListener("submit", e => {
    e.preventDefault();
    auth = "Basic " + btoa($("user").value + ":" + $("password").value);
    try { sessionStorage.setItem("holidayrush.auth", auth); } catch (err) { /* no storage */ }
    load();
  });

  // the visitor's demo seat: his own (seat), none on a local install (shared), or none free (readOnly)
  function takeSeat() {
    // no answer about the seat: read only until the next read asks again
    return call("/morning/seat", "POST").then(s => { S.readOnly = !!s && s.mode === "readOnly"; S.seat = !!s && s.mode === "seat"; })
      .catch(e => { if (e.login) throw e; S.readOnly = true; S.seat = false; });
  }
  // a seat that is no longer the visitor's (given to another visitor, or freed after 30 minutes): take one again
  const lost = e => e && e.reason === "seatLost" ? takeSeat() : Promise.resolve();

  function load() {
    Promise.all([get("/dashboard"), get("/morning/numbers"), takeSeat().then(() => get("/morning/decisions"))])
      .then(([dash, count, dec]) => {
        // the first load: the top decision is open, its options and Decide on the first screen
        if (!S.dec) {
          const first = (dec.decisions || []).find(x => x.group === "top") || (dec.decisions || [])[0];
          if (first) S.open.add(first.decision);
        }
        S.dash = dash; S.count = count; S.dec = dec; render();
      })
      .catch(e => {
        if (e.login) {
          try { sessionStorage.removeItem("holidayrush.auth"); } catch (err) { /* no storage */ }
          showLogin(auth ? "Wrong user name or password." : "");
        } else showError(e.message);
      });
  }

  // the list is read again: often while a Decide waits or the page starts over, rarely otherwise (another visitor,
  // the start over by idleness)
  function schedule() {
    clearTimeout(S.timer);
    // a row stays deciding after the Decide answered when SCO closes the issue late (202): read often until it is decided
    const deciding = Object.keys(S.pending).length || (S.dec && (S.dec.decisions || []).some(d => d.state === "deciding"));
    const ms = S.dec && S.dec.state === "resetting" ? POLL_RESETTING_MS : deciding ? POLL_DECIDING_MS : POLL_IDLE_MS;
    S.timer = setTimeout(refresh, ms);
  }
  function refresh() {
    // read only: a seat may have come free
    return (S.readOnly ? takeSeat() : Promise.resolve()).then(() => get("/morning/decisions")).then(dec => {
      // while the keeper starts over, the rows Sam decided are reopened one by one: the list stays as it was until ready
      if (dec.state === "resetting" && S.dec) Object.assign(dec, {decisions: S.dec.decisions, strip: S.dec.strip, watch: S.dec.watch});
      S.dec = dec;
      renderDecisions();
    })
      .catch(e => lost(e).catch(() => {}) /* the next read tries again */)
      .finally(schedule);
  }

  // ---- tabs: Today and CrunchCo rules
  function tab(which) {
    $("today").hidden = which !== "today";
    $("rules").hidden = which !== "rules";
    $("basis").hidden = which !== "today" || !$("basis").textContent;
    $("since").hidden = which !== "today" || !$("since").textContent;
    $("arrived").hidden = which !== "today" || !$("arrived").childElementCount;
    $("damp").hidden = which !== "today" || !$("damp").textContent;
    $("tabToday").classList.toggle("on", which === "today");
    $("tabRules").classList.toggle("on", which === "rules");
  }
  $("tabToday").addEventListener("click", e => { e.preventDefault(); tab("today"); });
  $("tabRules").addEventListener("click", e => { e.preventDefault(); tab("rules"); });
  $("startOverButton").addEventListener("click", e => { e.preventDefault(); startOver(); });

  function render() {
    const {dash, count} = S;
    S.fri = dash.snapshot || null;
    S.finding = {};
    for (const f of count.findings || []) S.finding[f.key] = f;
    $("login").hidden = true;
    $("error").hidden = true;
    $("tabs").hidden = false;
    $("startOver").hidden = false;

    const day = $("day");
    day.textContent = longDay(count.asOf) + ", " + SCREEN_HOUR;
    if (dash.dataset === "snapshot") day.append(el("span", "tag", "the contest snapshot"));
    // where Monday comes from: the contest snapshot carried over the weekend by the five rules of tools/weekend_replay.py
    $("basis").textContent = dash.weekend && S.fri ? "This Monday is built from the contest snapshot of " + longDay(S.fri.asOf)
      + " by five rules, with no random draws." : "";
    const since = $("since");
    since.textContent = "";
    if (dash.weekend) {
      const w = dash.weekend;
      since.append("Since Friday's snapshot: ", el("b", null, num(w.shipmentsArrived)), " shipments arrived \u00b7 ",
        el("b", null, num(w.newStoreOrders)), " new store orders \u00b7 ", el("b", null, num(w.ordersShipped)), " orders shipped");
    }
    // what arrived, by supplier: the delivery records of the weekend (the table WeekendReceipt), folded; the folder
    // keeps its open state when the page reads its numbers again
    const arrived = $("arrived"), r = dash.weekend && dash.weekend.receipts;
    if (r && r.lots) {
      const late = d => typeof d === "number" && d > 0 ? num(d) : "on time";
      const most = Math.max(...r.bySupplier.map(s => s.mostDaysLate));
      const row = (tag, cells) => el("tr", null, ...cells.map((c, i) => el(tag, i ? "n" : null, c)));
      arrived.replaceChildren(el("summary", null, "What arrived"), el("table", null,
        el("thead", null, row("th", ["Supplier", "Deliveries", "Lots", "Units", "Most days late"])),
        el("tbody", null, ...r.bySupplier.map(s => row("td", [s.name, num(s.shipments), num(s.lots), num(s.units), late(s.mostDaysLate)]))),
        el("tfoot", null, row("td", ["All", num(r.shipments), num(r.lots), num(r.units), late(most)]))));
    } else {
      arrived.replaceChildren();
    }
    $("tiers").replaceChildren(tierOrders(), tierPlan(), tierStock());
    $("bottom").replaceChildren(...bottom());
    renderDecisions();
    tab($("tabRules").classList.contains("on") ? "rules" : "today");
    schedule();
  }

  // the parts that follow Sam's decisions: the strip, the list, the rules, the start-over line
  function renderDecisions() {
    // a Decide the list already shows as deciding or decided needs no local state; a refused one keeps its reason
    for (const d of S.dec.decisions || []) {
      if (S.pending[d.decision] && d.state === "decided") delete S.pending[d.decision];
    }
    // damp air under the day, on the first screen: the same line as the title of its row below
    const damp = (S.dec.decisions || []).find(x => x.type === 5);
    $("damp").textContent = damp ? title(damp) : "";
    $("damp").hidden = $("today").hidden || !damp;
    $("strip").replaceChildren(...strip());
    $("list").replaceChildren(...list());
    $("rules").replaceChildren(...rules());
    startOverLine();
  }

  // ---- tier 1: this week's store orders, covered or not
  function tierOrders() {
    const o = S.count.openOrders, f = S.fri && S.fri.openOrders, w = S.count.week;
    const fri = v => f ? el("span", "fri", "Fri " + v) : null;
    const covered = g => g.orders === 0 ? "all covered" : num(g.orders);
    const cell = (value, label, friValue, cls) => el("div", "cell" + (cls ? " " + cls : ""), el("b", null, value),
      label ? el("span", "lbl", label) : null, friValue === undefined ? null : fri(friValue));
    const arrow = () => el("span", "arrow", "\u2192");
    const t = el("div", "tier");
    t.append(el("h2", null, "This week \u2014 store orders", el("span", "sub", "due " + range(w.from, w.to)), el("span", "src", "open orders")));
    t.append(el("div", "chain",
      cell(num(o.week.orders), "orders due", f && num(f.week.orders)), arrow(),
      cell(num(o.fromStock.orders), "ship from the shelf", f && num(f.fromStock.orders)), arrow(),
      cell(num(o.waitingShipments.orders), "wait for shipments in transit", f && num(f.waitingShipments.orders)), arrow(),
      cell(covered(o.short), o.short.orders === 0 ? "nothing short" : "cannot be made", f && covered(f.short), o.short.orders === 0 ? "word" : ""),
      el("span", "sep"),
      cell(num(o.pastDue.orders), "past their ship date, still open", f && num(f.pastDue.orders), o.pastDue.orders > 0 ? "warn" : "")));
    const s = S.dash.safety;
    if (s && s.weekShort && s.weekShort.orders === 0 && o.week.orders > 0) {
      t.append(el("p", "note", "All " + num(o.week.orders) + " ship even if every one of the " + num(s.shipmentsMoved)
        + " shipments in transit arrives " + (s.shiftDays === 7 ? "a week" : num(s.shiftDays) + " days") + " late."));
    }
    return t;
  }

  // ---- tier 2: the plan of the next weeks
  function tierPlan() {
    const p = S.count.plan, f = S.fri && S.fri.plan;
    const t = el("div", "tier");
    t.append(el("h2", null, "Next weeks \u2014 plan", el("span", "sub", "to " + dm(p.to)), el("span", "src", "plan")));
    t.append(el("div", "big", el("b", null, num(p.short)), " of " + num(p.baskets) + " plan baskets cannot be built",
      el("span", "flag", "plan, not orders"), f ? el("span", "fri", "Fri " + num(f.short) + " of " + num(f.baskets)) : null));
    const comps = Object.entries(p.byComponent || {}).sort((a, b) => String(a[1].firstShortDay).localeCompare(String(b[1].firstShortDay)));
    for (const [id, c] of comps) {
      const finding = S.finding["1-" + id];
      const fc = f && f.byComponent ? f.byComponent[id] : null;
      t.append(el("div", "comp", (finding && finding.name ? finding.name + " (" + id + ")" : id) + " runs out on ",
        el("b", null, wdm(c.firstShortDay)), " \u00b7 " + num(c.short) + " baskets",
        f ? el("span", "fri", fc ? (fc.firstShortDay === S.fri.asOf ? "Fri: ran out " + dm(fc.firstShortDay) : "Fri " + wdm(fc.firstShortDay))
          + " \u00b7 " + num(fc.short) + " baskets" : "Fri -") : null));
    }
    if (!comps.length) t.append(el("p", "note", "Every plan basket can be built."));
    return t;
  }

  // ---- tier 3: stock that will not ship
  function tierStock() {
    const s = S.count.stock, f = S.fri && S.fri.stock;
    const t = el("div", "tier");
    t.append(el("h2", null, "Stock", el("span", "sub", "units and dollars"), el("span", "src", "stock")));
    for (const [key, label] of [["wontMakeIt", "will not ship before their ship-by day"],
                                ["pastBoundary", "already past their ship-by day"], ["expired", "expired"]]) {
      t.append(el("div", "srow", el("span", "lbl", label), el("span", "val", lotsLine(s[key])),
        f ? el("span", "fri", "Fri " + lotsLine(f[key])) : null));
    }
    t.append(el("p", "note", "Ship-by day: " + num(S.count.rules.minDays) + " days of shelf life left. The last two lines together "
      + "are the \"Expiring inventory\" tile below."));
    return t;
  }

  // ---- the strip of decisions: as the API counts it, and a Decide just sent counted at once
  function strip() {
    const s = JSON.parse(JSON.stringify(S.dec.strip));
    for (const d of S.dec.decisions || []) {
      const p = S.pending[d.decision];
      if (!p || d.state !== "open") continue;
      const o = (d.options || []).find(x => x.option === p.option);
      s.made += 1;
      s.withoutDecision.baskets -= d.baskets;
      if (s.withoutDecision[d.basis] !== undefined) s.withoutDecision[d.basis] -= d.baskets;
      s.decidedWaiting.baskets += d.baskets;
      if (o && o.effect && typeof o.effect.closes === "number") s.decidedWaiting.coveredToday += o.effect.closes;
      if (o && o.effect && o.effect.nextOrderBy && (!s.decidedWaiting.nextOrderBy || o.effect.nextOrderBy < s.decidedWaiting.nextOrderBy)) {
        s.decidedWaiting.nextOrderBy = o.effect.nextOrderBy;
      }
    }
    const b = v => el("b", null, v);
    const wd = s.withoutDecision, dw = s.decidedWaiting, z = s.tooLateToday ? s.tooLateToday.baskets : 0;
    // under the strip once a decision is made: what "decided, waiting" means
    const note = $("stripNote");
    note.textContent = "A decision moves its baskets from \"without a decision\" to \"decided, waiting\": they are planned for, not yet built.";
    note.hidden = !(s.made > 0);
    return [
      el("span", null, "Decisions: ", b(num(s.made)), " of " + num(s.decisions) + " made"),
      el("span", null, "without a decision: ", b(num(wd.baskets)), " baskets (orders " + num(wd.orders) + " \u00b7 plan " + num(wd.plan) + ")"),
      el("span", null, "decided, waiting: ", b(num(dw.baskets)),
        dw.coveredToday || dw.nextOrderBy ? el("span", "cap", " (today's order covers " + num(dw.coveredToday)
          + (dw.nextOrderBy ? " \u00b7 next order due by " + wdm(dw.nextOrderBy) : "") + ")") : null),
      el("span", null, "too late for any decision today: ", b(z ? num(z) + " baskets" : "none"))];
  }

  // ---- the list of decisions: the biggest decision due by the Sunday of the screen's week first, then the rest by
  // last day (the order and the groups come from the API)
  const KIND = {1: "Order", 2: "Shipments", 3: "Lots", 4: "Late orders", 5: "Damp air"};
  const FIRST_SCREEN = 8;

  function list() {
    const out = [];
    const decisions = S.dec.decisions || [];
    let shown = 0, more = null;
    // more than FIRST_SCREEN decisions: the rest folded under one line
    const put = node => {
      if (!more && shown >= FIRST_SCREEN) {
        more = el("details", "more", el("summary", null, "More decisions"));
        out.push(more);
      }
      if (more) more.append(node); else out.push(node);
    };
    for (const [group, title] of [["top", "Biggest this week"], ["rest", "The rest, by last day"]]) {
      const rows = decisions.filter(x => x.group === group);
      if (!rows.length) continue;
      // the rule of the order next to the first heading
      put(out.length || more ? el("h3", "group", title) : el("div", "listhead", el("h3", "group", title), el("span", "sort", S.dec.sortRule || "")));
      for (const x of rows) {
        put(row(x));
        shown += 1;
      }
    }
    if (!decisions.length) out.push(el("p", "note", "No decision waits for Sam."));
    if ((S.dec.watch || []).length) out.push(watch(S.dec.watch));
    return out;
  }

  // components below their lower threshold that limit no plan basket: watched, not decided
  function watch(items) {
    const r = el("details", "row watch");
    r.open = S.open.has("watch");
    r.addEventListener("toggle", () => { if (r.open) S.open.add("watch"); else S.open.delete("watch"); });
    r.append(el("summary", null, el("span", "kind", "Watch"),
      el("span", "what", el("span", "title", items.map(i => i.item + " " + i.name).join(", "))), el("span", "due", "no decision")));
    const b = el("div", "body");
    for (const i of items) {
      b.append(el("p", null, el("b", null, i.item + " " + i.name), ": usable on hand " + num(i.usableOnHand) + ", lower threshold "
        + num(i.lowerThreshold) + ", upper " + num(i.upperThreshold) + "; in transit " + num(i.inTransit) + ", open purchases "
        + num(i.openPurchases) + ". Below its lower threshold, but every plan basket with it can be built to " + dm(S.count.plan.to)
        + ", so no order is due today."));
    }
    r.append(b);
    return r;
  }

  function title(x) {
    const d = (x.analysis && x.analysis.data) || {};
    if (x.type === 1) {
      const f = S.finding[x.decision] || {};
      return "Order " + (f.name ? f.name + " (" + x.id + ")" : x.label) + " \u00b7 " + num(x.baskets) + " plan baskets short"
        + (f.firstShortDay ? " from " + dm(f.firstShortDay) : "");
    }
    if (x.type === 4) {
      const pd = S.count.openOrders.pastDue;
      return num(d.orders) + " orders past due (" + num(pd.notStarted.orders) + " not started \u00b7 " + num(pd.partlyShipped.orders)
        + " remainders of partly shipped) \u00b7 " + num(x.baskets) + " baskets \u00b7 " + num(d.stores) + " stores";
    }
    if (x.type === 3) return x.label + " \u00b7 " + lotsLine(d.row);
    if (x.type === 5) {
      return x.label + " \u00b7 sensitive goods on the shelf: " + lotsLine(d.exposed) + " \u00b7 "
        + weatherSource(d.weatherSource, S.count.asOf);
    }
    return x.label + " \u00b7 " + num(x.baskets) + " baskets";
  }

  // what an order closes: the short plan baskets of the week it protects
  const closesLine = (e, d) => "closes " + num(e.closes) + " short baskets" + (d.window ? " of " + range(d.window[0], d.window[1]) : "");

  // the main effect of an option, in one line
  function mainEffect(x, o) {
    const e = o.effect || {}, d = (x.analysis && x.analysis.data) || {};
    if (x.type === 1 && e.freeUntil === undefined) return closesLine(e, d) + " \u00b7 " + usd(e.usd);
    if (x.type === 1) return "free until " + wdm(e.freeUntil);
    return facts(x, o, d)[0];
  }

  // what Sam waits for once he has decided (the event and its day)
  function waitingFor(x, o) {
    const e = (o && o.effect) || {};
    if (x.type === 1) return e.freeUntil !== undefined ? "the next sheet: no order today" : "the order to arrive " + wdm(e.arrival);
    if (x.type === 3) {
      if (e.kind === "offer") return "the stores' answer";
      if (e.kind === "writeOff") return "the write-off today";
      return e.dueBy ? "orders until " + wdm(e.dueBy) : "the next sheet";
    }
    if (x.type === 4) return e.kind === "shipToday" ? "today's shipments" : "the stores' new date";
    if (x.type === 5) {
      const d = (x.analysis && x.analysis.data) || {};
      return e.kind === "cover" ? "the goods covered before " + String(d.firstDampHour || "").slice(11, 16) + " on " + wdm(d.firstDampHour)
        : "the end of the damp day " + wdm(d.firstDampHour);
    }
    return "the next sheet";
  }

  // the purchase order SCO holds for an order Sam chose (written before SCO closes the issue): uid, units, item,
  // supplier, the day requested
  function orderLine(x) {
    const o = x.order, l = (o.lineItems || [])[0] || {}, f = S.finding[x.decision] || {};
    const supplier = f.supplier === o.supplierId && f.supplierName ? f.supplierName + " (" + o.supplierId + ")" : o.supplierId || "-";
    return "Purchase order in SCO: " + o.uid + " \u{b7} " + num(l.quantity) + " " + (l.productId || "-") + " from " + supplier
      + " \u{b7} requested for " + wdm(o.requestedDeliveryDate);
  }

  // the state of a row: open, deciding (sent, SCO has not confirmed), decided (closed in SCO), closed
  function stateOf(x) {
    if (x.state === "decided") return {state: "decided", option: x.decided && x.decided.option, user: x.decided && x.decided.user};
    if (S.pending[x.decision]) return {state: "deciding", option: S.pending[x.decision].option};
    if (x.state === "deciding") return {state: "deciding", option: x.deciding && x.deciding.option};
    if (x.state === "closed") return {state: "closed"};
    return {state: "open"};
  }

  // why the last day of an order is that day, by the rule of the count: today when usable stock is below the lower
  // threshold; otherwise the supplier's lead time and cautious delay before the first short day (the numbers of "why"),
  // today when that day is already past
  function dueWhy(x) {
    const f = x.type === 1 ? S.finding[x.decision] : null;
    if (!f) return null;
    if (f.belowLower) {
      return "last day to order: today, usable on hand " + num(f.usableOnHand) + " is below the lower threshold " + num(Math.round(f.lowerThreshold));
    }
    if (!f.firstShortDay || typeof f.leadDays !== "number") return null;
    const allow = ((S.count.suppliers || {})[f.supplier] || {}).allowanceDays || 0;
    const rule = "lead " + days(f.leadDays - allow) + " + " + days(allow) + " cautious delay before the first short day " + wdm(f.firstShortDay);
    return f.orderBy && f.orderBy < S.count.asOf ? "last day to order: today; " + rule + " was " + wdm(f.orderBy) : "last day to order: " + rule;
  }

  function row(x) {
    const st = stateOf(x);
    const today = !!x.deadlineToday;
    const r = el("details", "row" + (x.group === "top" ? " biggest" : "") + (today ? " today" : "") + (st.state !== "open" ? " " + st.state : ""));
    r.dataset.decision = x.decision;
    r.dataset.state = st.state;
    r.open = S.open.has(x.decision);
    r.addEventListener("toggle", () => { if (r.open) S.open.add(x.decision); else S.open.delete(x.decision); });
    const what = el("span", "what", el("span", "title", title(x)));
    const chosen = (x.options || []).find(o => o.option === st.option);
    if (st.state === "deciding" || st.state === "decided") {
      what.append(el("span", "line decidedLine", "Decided: " + (chosen ? chosen.name : "option " + st.option) + " \u00b7 waiting for " + waitingFor(x, chosen)));
      if (x.type === 1 && chosen && chosen.effect) {
        const e = chosen.effect;
        what.append(el("span", "line", "closes " + num(e.closes) + " \u00b7 stays short " + num(e.remains) + " \u00b7 cannot be saved " + num(e.cantSave)
          + " \u00b7 after the week " + num(e.beyond) + ", next order by " + wdm(e.nextOrderBy)));
      }
      if (x.order) what.append(el("span", "line orderLine", orderLine(x)));
      what.append(el("span", "line sub " + st.state, st.state === "deciding" ? "Sent to SCO workflow\u2026"
        : "Closed in SCO \u00b7 resolution user " + (st.user || "-")));
    } else if (st.state === "closed") {
      what.append(el("span", "line sub", "Closed in SCO"));
    } else {
      const rec = (x.options || []).find(o => o.recommended);
      if (rec) what.append(el("span", "line rec1", "Recommended: " + rec.name + " \u00b7 " + mainEffect(x, rec)));
    }
    // refused at once (this page), or not closed by SCO in time after the Decide answered (the list)
    const failed = S.failed[x.decision] || (st.state !== "deciding" && x.failed && x.failed.reason);
    if (failed) what.append(el("span", "line failed", "Not decided: " + failed));
    const why = dueWhy(x);
    r.append(el("summary", null, el("span", "kind", KIND[x.type] || "Decision"), what,
      el("span", "due", today ? "today" : "by " + wdm(x.deadline), why ? el("small", "dueWhy", why) : null)));
    r.append(body(x, st));
    return r;
  }

  function body(x, st) {
    const a = x.analysis || {}, d = a.data || {};
    const b = el("div", "body");
    if (a.why) b.append(el("p", "why", a.why));
    if (a.impact) b.append(el("p", "impact", a.impact));
    const rb = d.recommendedBy || {};
    const same = Object.keys(rb).length > 1 && new Set(Object.values(rb)).size === 1;
    b.append(el("p", "rec", same ? "Recommended: the same option under both rules \u00b7 from the SCO issue analysis"
      : "Recommended under '" + S.dec.priority + "' \u00b7 from the SCO issue analysis"));
    const ol = el("ol", "options");
    const can = st.state === "open" && S.dec.state !== "resetting" && !S.readOnly;
    for (const o of x.options || []) ol.append(option(x, o, d, can, st));
    b.append(ol);
    // "Issue in SCO": a line of its fields, then SCO's answer as it is
    const box = el("div", "scoBox", el("p", "scoHead"), el("p", "scoNote"), el("pre", "sco"));
    // the purchase order of an order Sam chose: SCO's answer for it, as it is
    if (x.order) box.append(el("p", "scoOrderHead", "Purchase order " + x.order.uid + " in SCO"), el("pre", "scoOrder", JSON.stringify(x.order, null, 1)));
    box.hidden = !S.sco.has(x.decision);
    b.append(el("div", "links", link("Issue in SCO", "#", () => issue(x, box, true))), box);
    if (!box.hidden) issue(x, box, false);
    return b;
  }

  // what an option does, from its effect in the SCO issue analysis
  function facts(x, o, d) {
    const e = o.effect || {}, out = [];
    const none = v => !v || !(v.orders || v.lots || v.units);
    const g = v => none(v) ? "none" : num(v.orders) + " orders \u00b7 " + num(v.baskets) + " baskets \u00b7 " + num(v.stores) + " stores \u00b7 " + usd(v.usd);
    const u = v => none(v) ? "none" : num(v.units) + " units \u00b7 " + usd(v.usd);
    const l = v => none(v) ? "none" : lotsLine(v);
    if (x.type === 1 && e.freeUntil === undefined) {
      out.push(num(e.units) + " units", usd(e.usd), "arrives " + wdm(e.arrival), closesLine(e, d),
        "stays short " + num(e.remains), "cannot be saved " + num(e.cantSave),
        "after the week " + num(e.beyond) + ", next order by " + wdm(e.nextOrderBy));
    } else if (x.type === 1) {
      out.push("free until " + wdm(e.freeUntil), "closes " + num(e.closes), "stays short " + num(e.remains),
        "cannot be saved " + num(e.cantSave));
    } else if (x.type === 3 && e.kind === "offer") {
      out.push("in all " + num(e.ships.units) + " more units leave the warehouse (" + usd(e.ships.usd) + ")");
      // lots of the row that ship but take the place of other lots: shown when they are at least one unit more
      if (e.rowShips && e.rowShips.units - e.ships.units >= 1) {
        out.push("of these lots " + num(e.rowShips.units) + " units ship, taking the place of other lots");
      }
      out.push("stays " + u(e.stays), "plan baskets closed " + num(e.planBaskets), "stores take " + num(e.shelfLifeDays) + " days of shelf life");
    } else if (x.type === 3 && e.kind === "writeOff") {
      out.push("written off today: " + u(e.writtenOff));
    } else if (x.type === 3) {
      out.push("stays without an order: " + u(e.stays));
      if (e.dueBy) out.push("can still go to orders until " + wdm(e.dueBy));
    } else if (x.type === 4) {
      out.push("ships today: " + g(e.ships), "stays late: " + g(e.staysLate));
    } else if (x.type === 5) {
      out.push("covered: " + l(e.covered), "left open: " + l(e.leftOpen));
      if (e.dueBy) out.push("by " + wdm(e.dueBy));
    } else {
      out.push("cost " + usd(o.costImpact));
    }
    return out;
  }

  function option(x, o, d, can, st) {
    const li = el("li", "opt" + (o.recommended ? " recommended" : "") + (st.option === o.option && st.state !== "open" ? " chosen" : ""));
    const head = el("div", "oname", el("b", null, o.name), o.recommended ? el("span", "badge", "recommended") : null);
    if (st.state === "open") {
      // the recommended option of an order that orders units: its Decide places the purchase order in SCO
      if (x.type === 1 && o.recommended && o.effect && o.effect.units > 0) head.append(el("span", "decideNote", "Decide: SCO creates this purchase order"));
      const btn = button("Decide", "decide", () => decide(x, o));
      btn.disabled = !can;
      head.append(btn);
    } else if (st.option === o.option) {
      head.append(el("span", "badge chosenBadge", st.state === "decided" ? "decided" : "deciding"));
    }
    li.append(head);
    li.append(el("div", "facts", ...facts(x, o, d).map(s => el("span", null, s))));
    const loss = o.effect && o.effect.lossByOrderDay;
    if (loss) {
      const keys = Object.keys(loss).sort(), top = Math.max(...keys.map(k => loss[k]));
      li.append(el("div", "note", "Baskets" + (d.window ? " of " + range(d.window[0], d.window[1]) : "")
        + " lost if the order is placed on:"));
      const w = el("div", "wait");
      for (const k of keys) {
        w.append(el("span", "c" + (loss[k] === 0 ? " zero" : loss[k] === top ? " all" : ""), el("small", null, wdm(k)), num(loss[k])));
      }
      li.append(w);
    }
    if (o.description) li.append(el("p", "desc", o.description));
    return li;
  }

  // ---- Decide: the row and the strip change at once; SCO confirms in the row; a refusal puts them back
  function decide(x, o) {
    if (S.pending[x.decision] || S.dec.state === "resetting" || S.readOnly) return;
    S.pending[x.decision] = {option: o.option, issue: x.issue};
    delete S.failed[x.decision];
    S.mine = true;
    renderDecisions();
    schedule();
    call("/morning/decide", "POST", {issue: x.issue, option: o.option})
      .then(() => get("/morning/decisions"))
      .then(dec => { delete S.pending[x.decision]; S.dec = dec; renderDecisions(); })
      .catch(e => {
        delete S.pending[x.decision];
        S.failed[x.decision] = (e.status ? e.status + " - " : "") + e.message;
        return lost(e).then(() => get("/morning/decisions")).then(dec => { S.dec = dec; }).catch(() => {}).then(renderDecisions);
      })
      .finally(schedule);
  }

  // ---- the priority rule: the recommended option changes at once (the analyses hold both), then the API confirms
  function setPriority(value) {
    if (value === S.dec.priority || S.readOnly) return;
    const before = S.dec.priority;
    S.dec.priority = value;
    for (const d of S.dec.decisions || []) {
      const by = d.analysis && d.analysis.data && d.analysis.data.recommendedBy;
      if (by && by[value]) for (const o of d.options || []) o.recommended = o.option === by[value] ? 1 : 0;
    }
    S.mine = true;
    renderDecisions();
    call("/morning/rules", "POST", {priority: value})
      .then(() => get("/morning/decisions"))
      .then(dec => { S.dec = dec; renderDecisions(); })
      .catch(e => {
        $("priorityError").textContent = "The rule did not change: " + e.message;
        return lost(e).then(() => get("/morning/decisions")).then(dec => { S.dec = dec; }).catch(() => { S.dec.priority = before; }).then(renderDecisions);
      });
  }

  // ---- Start over: a request to the keeper of the state; the page follows it until the decisions are ready
  function startOver() {
    if ((S.dec && S.dec.state === "resetting") || S.readOnly) return;
    S.mine = true;
    S.failed = {};
    S.dec.state = "resetting";
    renderDecisions();
    call("/morning/start-over", "POST").catch(e => { $("startOverLine").textContent = "Start over failed: " + e.message; return lost(e); })
      .finally(() => { clearTimeout(S.timer); S.timer = setTimeout(refresh, POLL_RESETTING_MS); });
  }

  function startOverLine() {
    const line = $("startOverLine"), dec = S.dec;
    line.textContent = "";
    $("startOverButton").disabled = dec.state === "resetting" || S.readOnly;
    if (S.readOnly) {
      line.append("All demo seats are busy \u2014 the page is read-only for now");
      if (VIDEO_URL) {
        const video = link("Watch the video", VIDEO_URL);
        video.target = "_blank";
        video.rel = "noopener";
        line.append(" \u00b7 ", video);
      }
      line.hidden = false;
      return;
    }
    if (dec.state === "resetting") {
      const est = typeof dec.lastStartOverSeconds === "number" && dec.lastStartOverSeconds > 0 ? Math.ceil(dec.lastStartOverSeconds) : null;
      line.append("Starting over: SCO opens the decided issues again" + (est ? ", about " + num(est) + " s" : "") + "\u2026");
      line.hidden = false;
      return;
    }
    if (!S.mine && dec.strip && dec.strip.made > 0 && typeof dec.lastActionSecondsAgo === "number") {
      const minutes = Math.floor(dec.lastActionSecondsAgo / 60);
      line.append((minutes < 1 ? "Decided here less than a minute ago" : "Decided here " + num(minutes) + " min ago") + " \u00b7 ",
        link("Start over", "#", startOver));
      line.hidden = false;
      return;
    }
    line.hidden = true;
  }

  // "Issue in SCO": the answer of the SCO data API for the issue, as it is, under a line of its fields (a field the
  // answer does not have is left out of the line)
  function issue(x, box, toggle) {
    if (toggle && !box.hidden) { box.hidden = true; S.sco.delete(x.decision); return; }
    box.hidden = false;
    S.sco.add(x.decision);
    const head = box.querySelector(".scoHead"), note = box.querySelector(".scoNote"), pre = box.querySelector("pre.sco");
    const show = answer => {
      const a = answer || {}, parts = [];
      if (a.uid) parts.push("SCO issue " + a.uid);
      if (a.status) parts.push("status " + a.status);
      if (a.resolutionUser) parts.push("resolved by " + a.resolutionUser);
      const sc = a.latestAnalysis && Array.isArray(a.latestAnalysis.scenarios) ? a.latestAnalysis.scenarios : [];
      if (sc.length) parts.push("options " + sc.map(s => s.optionNumber + ". " + s.optionName).join("; "));
      head.textContent = parts.join(" \u00b7 ");
      head.hidden = !parts.length;
      note.textContent = "SCO stamps the real time of the click (UTC); the page shows the data's day, " + longDay(S.count.asOf) + ".";
      note.hidden = !answer;
    };
    const closing = stateOf(x).state === "deciding" ? "SCO is closing this issue\n" : "";
    show(S.scoAnswer[x.decision]);
    pre.textContent = closing + (S.scoText[x.decision] || "Loading the SCO answer for issue " + x.issue + "\u2026");
    get("/morning/issue/" + encodeURIComponent(x.issue))
      .then(answer => {
        S.scoAnswer[x.decision] = answer;
        S.scoText[x.decision] = JSON.stringify(answer, null, 1);
        show(answer);
        pre.textContent = closing + S.scoText[x.decision];
      })
      .catch(e => { pre.textContent = "The SCO answer could not be read: " + e.message; });
  }

  // ---- the bottom: tasks 1-4, the Monday sheet, IRIS BI, the data loaded
  function table(head, rows) {
    const t = el("table");
    const tr = el("tr");
    for (const [h, right] of head) tr.append(el("th", right ? "n" : null, h));
    t.append(tr);
    for (const r of rows) {
      const line = el("tr");
      r.forEach((c, i) => line.append(el("td", head[i][1] ? "n" : null, c)));
      t.append(line);
    }
    return t;
  }

  function bottom() {
    const d = S.dash, k = d.kpis, ex = k.expiringInventory, so = k.supplierOnTime;
    const pct = v => typeof v === "number" ? v.toFixed(1) + "%" : "-";
    const tiles = el("div", "tiles");
    for (const [name, value, note] of [
      ["Late store orders", num(k.lateStoreOrders), "all store orders in the data, delivered or expected more than a day after the promised date (task 4)"],
      ["Expiring inventory", pct(ex.pct), num(ex.expiredUnits) + " expired + " + num(ex.tooSoonToShipUnits) + " too soon to ship, of " + num(ex.inStockUnits) + " units"],
      ["Supplier on-time", pct(so.pct), num(so.onTime) + " of " + num(so.delivered) + " deliveries, " + num(so.late) + " late"],
      ["Very damp hours ahead", num(k.veryDampHoursAhead), "forecast hours at " + (d.rules ? d.rules.veryDampFrom : 90) + "%+ humidity"],
      ["Revenue", usd(k.revenueUsd), "value of all active store order lines"]]) {
      tiles.append(el("div", "tile", name, el("b", null, value), el("small", null, note)));
    }
    const late = {};
    for (const s of d.supplierLate || []) late[s.label] = s.value;
    const cards = el("div", "grid",
      el("div", "card", el("h3", null, "Humidity alerts"), ...(d.humidityIssues.length
        ? d.humidityIssues.map(i => el("p", "warn", i.description, i.severityText ? " (" + i.severityText + ")" : ""))
        : [el("p", null, "No damp air in the forecast.")])),
      el("div", "card", el("h3", null, "Supplier on-time delivery"), table([["Supplier"], ["On time", 1], ["Late deliveries", 1], ["Delivered", 1]],
        d.supplierOnTime.slice().sort((a, b) => a.pct - b.pct).map(s => [s.label, pct(s.pct), num(late[s.label]), num(s.whole)]))),
      el("div", "card", el("h3", null, "Next good lot per item (ships 3+ weeks before expiry)"), table([["Item"], ["Next good lot expires"], ["Units expired", 1], ["Units too soon to ship", 1]],
        d.nextLots.map(l => [l.item + " " + (l.name || ""), l.nextGoodLotExpires || "none", num(l.unitsExpired), num(l.unitsTooSoonToShip)]))),
      el("div", "card", el("h3", null, "Expiring stock by category"), table([["Category"], ["Expiring", 1], ["Units", 1], ["In stock", 1]],
        d.expiringByCategory.slice().sort((a, b) => b.pct - a.pct).map(c => [c.label, pct(c.pct), num(c.part), num(c.whole)]))),
      el("div", "card", el("h3", null, "Late orders by store \u2014 all orders in the data (task 4)"), table([["Store"], ["Late orders", 1]],
        d.lateOrdersByStore.slice().sort((a, b) => b.value - a.value).map(s => [s.label, num(s.value)]))),
      el("div", "card", el("h3", null, "Revenue by product"), table([["Product"], ["Revenue", 1]],
        d.revenueByProduct.slice().sort((a, b) => b.value - a.value).map(p => [p.label, usd(p.value)]))));
    // IRIS BI and its sign-in only when the API gives the link (not on the open demo, where IRIS BI is not open)
    let bi = null;
    if (d.irisBiDashboard) {
      bi = el("a", null, "Open in IRIS BI");
      bi.href = d.irisBiDashboard;
      bi.target = "_blank";
      bi.rel = "noopener";
    }
    // the Monday sheet prints Sam's own page: on a demo seat it does not show the visitor's decisions
    const sheet = S.seat ? "Monday sheet (PDF) \u{b7} Sam's own page, the morning before any decision" : "Monday sheet (PDF)";
    const links = el("p", "links", link(sheet, "#", pdf), bi,
      bi && cfg.demoLogin ? el("span", "note", "(IRIS sign-in: " + cfg.demoLogin.user + " / " + cfg.demoLogin.password + ")") : null);
    const data = d.data ? el("p", "data", "data: " + num(d.data.files) + " files, " + num(d.data.records) + " records, "
      + num(d.data.rejected) + " rejected") : null;
    return [el("h2", null, "Tasks 1\u20134: the warehouse indicators"), tiles, cards, links, data];
  }

  // the Monday sheet: GET /bi/pdf with Sam's login, opened in a new tab
  function pdf(a) {
    const w = window.open("", "_blank");
    fetch(API + "/bi/pdf?dashboard=" + encodeURIComponent(MONDAY_SHEET), {headers: auth ? {Authorization: auth} : {}, credentials: "omit"})
      .then(r => { if (!r.ok) throw new Error("the PDF answered " + r.status); return r.blob(); })
      .then(blob => {
        const url = URL.createObjectURL(blob);
        if (w) w.location.href = url; else window.location.href = url;
      })
      .catch(e => { if (w) w.close(); a.textContent = "Monday sheet (PDF): " + e.message; });
  }

  // ---- the rules of CrunchCo: the priority is a switch, the others are values
  function rules() {
    const r = S.count.rules, dr = S.dash.rules || {}, sup = S.count.suppliers || {};
    const allow = [...new Set(Object.values(sup).map(s => s.allowanceDays))];
    let offerDays = null;
    for (const x of S.dec.decisions || []) for (const o of x.options || []) {
      if (o.effect && o.effect.kind === "offer") offerDays = o.effect.shelfLifeDays;
    }
    const items = (dr.dampItems || []).map(i => i.name + ", " + i.id);
    const sw = el("span", "switch");
    for (const v of ["customer first", "cheapest"]) {
      const b = button(v, "sw" + (S.dec.priority === v ? " on" : ""), () => setPriority(v));
      b.setAttribute("aria-pressed", S.dec.priority === v ? "true" : "false");
      b.disabled = S.dec.state === "resetting" || S.readOnly;
      sw.append(b);
    }
    // under the switch: what the top decision recommends now and under the other value of the rule (from the analysis,
    // which holds both; no call)
    const top = (S.dec.decisions || []).find(x => x.group === "top");
    const by = top && top.analysis && top.analysis.data && top.analysis.data.recommendedBy;
    const other = S.dec.priority === "cheapest" ? "customer first" : "cheapest";
    const optionName = n => { const o = (top.options || []).find(p => String(p.option) === String(n)); return o ? o.name : "option " + n; };
    const topNow = by && by[S.dec.priority] && by[other] ? el("div", "topNow", "Top decision now recommends: " + optionName(by[S.dec.priority])
      + " (under \"" + other + "\": " + optionName(by[other]) + ")") : null;
    const rows = [
      ["Priority of the recommended option", el("div", null, sw, topNow),
        "customer first: the option that protects the most baskets, orders and stores; cheapest: the fewest dollars among the options "
          + "that place an order (waiting is the same order placed later, so it is never the cheaper one); for lots, late orders and damp "
          + "air, the fewest net dollars. The recommended option changes at once: every SCO issue analysis holds the choice under both."],
      ["Allowance for a supplier's delay", r.delay,
        "cautious: the 80th percentile of the supplier's delays on its delivered shipments; normal: their median. Now"
        + (allow.length === 1 ? " " + days(allow[0]) + " for every supplier" : ": " + Object.entries(sup).map(([k, s]) => k + " " + days(s.allowanceDays)).join(", ")) + "."],
      ["Shelf life a store requires", num(r.minDays) + " days", "The same for every store: a lot ships only with at least this much shelf life left."],
      ["Shelf life in an offer to stores", offerDays === null ? "-" : num(offerDays) + " days", "The store rule minus a week."],
      ["Very damp air", dr.veryDampFrom === undefined ? "-" : num(dr.veryDampFrom) + "% humidity and above", "An hour of the forecast at this humidity or more is very damp."],
      ["Goods sensitive to damp air", dr.dampCategory ? "the category " + dr.dampCategory + (items.length ? " and " + items.join(", ") : "") : "-",
        "The goods the damp-air decision covers."]];
    const t = table([["Rule"], ["Value"], ["What it means"]], rows);
    const err = el("p", "warn");
    err.id = "priorityError";
    return [el("h2", null, "CrunchCo rules"), t, err];
  }

  load();
})();
