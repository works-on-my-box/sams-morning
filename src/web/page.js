// Sam's Morning: the first screen of Sam's page. It reads three answers of the API with Sam's login -
// GET /dashboard (tasks 1-4, the data loaded, Friday's snapshot and the weekend), GET /morning/numbers (the three
// tiers: the usable stock count) and GET /morning/decisions (the strip and the decisions, from their SCO issues) -
// and builds the page from their fields. Every value goes into the page as text (textContent, new elements);
// the page counts nothing itself.
"use strict";
(function () {
  const cfg = window.HOLIDAYRUSH || {};
  const API = "/api/holidayrush";
  // the IRIS BI dashboard printed as Sam's Monday sheet (GET /bi/pdf)
  const MONDAY_SHEET = "Holiday Rush/Warehouse";
  const SCREEN_HOUR = "07:00";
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
  const weatherSource = (s, asOf) => s === "saved" ? "forecast saved " + wdm(asOf) + " " + SCREEN_HOUR + ", Open-Meteo"
    : s === "open-meteo" ? "live forecast" : "sample forecast";

  // ---- the API
  function get(path) {
    return fetch(API + path, {headers: auth ? {Authorization: auth} : {}, credentials: "omit"}).then(r => {
      if (r.status === 401) { const e = new Error("sign in"); e.login = true; throw e; }
      if (!r.ok) throw new Error(path + " answered " + r.status);
      return r.json();
    });
  }

  function showLogin(message) {
    $("today").hidden = true;
    $("tabs").hidden = true;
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

  function load() {
    Promise.all([get("/dashboard"), get("/morning/numbers"), get("/morning/decisions")])
      .then(([dash, count, dec]) => render({dash, count, dec}))
      .catch(e => {
        if (e.login) {
          try { sessionStorage.removeItem("holidayrush.auth"); } catch (err) { /* no storage */ }
          showLogin(auth ? "Wrong user name or password." : "");
        } else showError(e.message);
      });
  }

  // ---- tabs: Today and CrunchCo rules
  function tab(which) {
    $("today").hidden = which !== "today";
    $("rules").hidden = which !== "rules";
    $("since").hidden = which !== "today" || !$("since").textContent;
    $("tabToday").classList.toggle("on", which === "today");
    $("tabRules").classList.toggle("on", which === "rules");
  }
  $("tabToday").addEventListener("click", e => { e.preventDefault(); tab("today"); });
  $("tabRules").addEventListener("click", e => { e.preventDefault(); tab("rules"); });

  function render(ctx) {
    const {dash, count, dec} = ctx;
    ctx.fri = dash.snapshot || null;
    ctx.finding = {};
    for (const f of count.findings || []) ctx.finding[f.key] = f;
    $("login").hidden = true;
    $("error").hidden = true;
    $("tabs").hidden = false;

    const day = $("day");
    day.textContent = longDay(count.asOf) + ", " + SCREEN_HOUR;
    if (dash.dataset === "snapshot") day.append(el("span", "tag", "the contest snapshot"));
    const since = $("since");
    since.textContent = "";
    if (dash.weekend) {
      const w = dash.weekend;
      since.append("Since Friday's snapshot: ", el("b", null, num(w.shipmentsArrived)), " shipments arrived \u00b7 ",
        el("b", null, num(w.newStoreOrders)), " new store orders \u00b7 ", el("b", null, num(w.ordersShipped)), " orders shipped");
    }
    $("tiers").replaceChildren(tierOrders(ctx), tierPlan(ctx), tierStock(ctx));
    $("strip").replaceChildren(...strip(dec.strip));
    $("list").replaceChildren(...list(ctx));
    $("bottom").replaceChildren(...bottom(ctx));
    $("rules").replaceChildren(...rules(ctx));
    tab($("tabRules").classList.contains("on") ? "rules" : "today");
  }

  // ---- tier 1: this week's store orders, covered or not
  function tierOrders(ctx) {
    const o = ctx.count.openOrders, f = ctx.fri && ctx.fri.openOrders, w = ctx.count.week;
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
      cell(covered(o.short), o.short.orders === 0 ? "nothing short" : "cannot be made", f && covered(f.short), o.short.orders === 0 ? "good" : ""),
      el("span", "sep"),
      cell(num(o.pastDue.orders), "past their ship date", f && num(f.pastDue.orders))));
    const s = ctx.dash.safety;
    if (s && s.weekShort && s.weekShort.orders === 0 && o.week.orders > 0) {
      t.append(el("p", "note", "All " + num(o.week.orders) + " ship even if every one of the " + num(s.shipmentsMoved)
        + " shipments in transit arrives " + (s.shiftDays === 7 ? "a week" : num(s.shiftDays) + " days") + " late."));
    }
    return t;
  }

  // ---- tier 2: the plan of the next weeks
  function tierPlan(ctx) {
    const p = ctx.count.plan, f = ctx.fri && ctx.fri.plan;
    const t = el("div", "tier");
    t.append(el("h2", null, "Next weeks \u2014 plan", el("span", "sub", "to " + dm(p.to)), el("span", "src", "plan")));
    t.append(el("div", "big", el("b", null, num(p.short)), " of " + num(p.baskets) + " plan baskets cannot be built",
      el("span", "flag", "plan, not orders"), f ? el("span", "fri", "Fri " + num(f.short) + " of " + num(f.baskets)) : null));
    const comps = Object.entries(p.byComponent || {}).sort((a, b) => String(a[1].firstShortDay).localeCompare(String(b[1].firstShortDay)));
    for (const [id, c] of comps) {
      const finding = ctx.finding["1-" + id];
      const fc = f && f.byComponent ? f.byComponent[id] : null;
      t.append(el("div", "comp", (finding && finding.name ? finding.name + " (" + id + ")" : id) + " runs out on ",
        el("b", null, wdm(c.firstShortDay)), " \u00b7 " + num(c.short) + " baskets",
        f ? el("span", "fri", "Fri " + (fc ? (fc.firstShortDay === ctx.fri.asOf ? "already " + dm(fc.firstShortDay) : wdm(fc.firstShortDay))
          + " \u00b7 " + num(fc.short) + " baskets" : "-")) : null));
    }
    if (!comps.length) t.append(el("p", "note", "Every plan basket can be built."));
    return t;
  }

  // ---- tier 3: stock that will not ship
  function tierStock(ctx) {
    const s = ctx.count.stock, f = ctx.fri && ctx.fri.stock;
    const t = el("div", "tier");
    t.append(el("h2", null, "Stock", el("span", "sub", "units and dollars"), el("span", "src", "stock")));
    for (const [key, label] of [["wontMakeIt", "will not ship before their ship-by day"],
                                ["pastBoundary", "already past their ship-by day"], ["expired", "expired"]]) {
      t.append(el("div", "srow", el("span", "lbl", label), el("span", "val", lotsLine(s[key])),
        f ? el("span", "fri", "Fri " + lotsLine(f[key])) : null));
    }
    t.append(el("p", "note", "Ship-by day: " + num(ctx.count.rules.minDays) + " days of shelf life left. The second and the "
      + "third together are the task 4 indicator below (expiring inventory)."));
    return t;
  }

  // ---- the strip of decisions
  function strip(s) {
    const b = v => el("b", null, v);
    const wd = s.withoutDecision, dw = s.decidedWaiting, z = s.tooLateToday ? s.tooLateToday.baskets : 0;
    const parts = [
      el("span", null, "Decisions: ", b(num(s.made)), " of " + num(s.decisions) + " made"),
      el("span", null, "without a decision: ", b(num(wd.baskets)), " baskets (orders " + num(wd.orders) + " \u00b7 plan " + num(wd.plan) + ")"),
      el("span", null, "decided, waiting: ", b(num(dw.baskets)),
        dw.coveredToday || dw.nextOrderBy ? el("span", "cap", " (covered by today's order: " + num(dw.coveredToday)
          + (dw.nextOrderBy ? " \u00b7 next order by " + dm(dw.nextOrderBy) : "") + ")") : null),
      el("span", null, "too late for any decision today: ", b(z ? num(z) + " baskets" : "none"))];
    return parts;
  }

  // ---- the list of decisions: due by the Sunday of the screen's week first, then later
  const KIND = {1: "Order now", 2: "Shipments", 3: "Lots", 4: "Late orders", 5: "Damp air"};
  const FIRST_SCREEN = 8;

  function list(ctx) {
    const out = [el("p", "sort", ctx.dec.sortRule || "")];
    const decisions = ctx.dec.decisions || [];
    const sunday = ctx.count.week.to;
    let shown = 0, more = null;
    // more than FIRST_SCREEN decisions: the rest folded under one line
    const put = node => {
      if (!more && shown >= FIRST_SCREEN) {
        more = el("details", "more", el("summary", null, "More decisions"));
        out.push(more);
      }
      if (more) more.append(node); else out.push(node);
    };
    for (const [group, title] of [["by Sunday", "Due by " + wdm(sunday)], ["later", "Due after " + wdm(sunday)]]) {
      const rows = decisions.filter(x => x.group === group);
      if (!rows.length) continue;
      put(el("h3", "group", title));
      for (const x of rows) {
        put(row(x, ctx));
        shown += 1;
      }
    }
    if (!decisions.length) out.push(el("p", "note", "No decision waits for Sam."));
    return out;
  }

  function title(x, ctx) {
    const d = (x.analysis && x.analysis.data) || {};
    if (x.type === 1) {
      const f = ctx.finding[x.decision] || {};
      return "Order " + (f.name ? f.name + " (" + x.id + ")" : x.label) + " \u00b7 " + num(x.baskets) + " plan baskets short"
        + (f.firstShortDay ? " from " + dm(f.firstShortDay) : "");
    }
    if (x.type === 4) {
      const pd = ctx.count.openOrders.pastDue;
      return num(d.orders) + " orders past due (" + num(pd.notStarted.orders) + " not started \u00b7 " + num(pd.partlyShipped.orders)
        + " remainders of partly shipped) \u00b7 " + num(x.baskets) + " baskets \u00b7 " + num(d.stores) + " stores";
    }
    if (x.type === 3) return x.label + " \u00b7 " + lotsLine(d.row);
    if (x.type === 5) {
      return x.label + " \u00b7 goods sensitive to damp air on the shelf: " + lotsLine(d.exposed) + " \u00b7 "
        + weatherSource(d.weatherSource, ctx.count.asOf);
    }
    return x.label + " \u00b7 " + num(x.baskets) + " baskets";
  }

  function row(x, ctx) {
    const today = !!x.deadlineToday;
    const r = el("details", "row" + (today ? " today" : ""));
    r.dataset.decision = x.decision;
    r.append(el("summary", null, el("span", "kind", KIND[x.type] || "Decision"), el("span", "what", title(x, ctx)),
      el("span", "due", today ? "today" : "by " + wdm(x.deadline))));
    r.append(body(x, ctx));
    return r;
  }

  function body(x, ctx) {
    const a = x.analysis || {}, d = a.data || {};
    const b = el("div", "body");
    if (a.why) b.append(el("p", "why", a.why));
    if (a.impact) b.append(el("p", "impact", a.impact));
    const rb = d.recommendedBy || {};
    const same = Object.keys(rb).length > 1 && new Set(Object.values(rb)).size === 1;
    b.append(el("p", "rec", same ? "Recommended: the same option under both rules \u00b7 from the SCO issue analysis"
      : "Recommended under '" + ctx.dec.priority + "' \u00b7 from the SCO issue analysis"));
    const ol = el("ol", "options");
    for (const o of x.options || []) ol.append(option(x, o, d));
    b.append(ol);
    const pre = el("pre", "sco");
    pre.hidden = true;
    b.append(el("div", "links", link("Issue in SCO", "#", () => issue(x, pre))), pre);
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
      out.push(num(e.units) + " units", usd(e.usd), "arrives " + wdm(e.arrival),
        "closes " + num(e.closes) + (d.window ? " of " + range(d.window[0], d.window[1]) : ""),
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

  function option(x, o, d) {
    const li = el("li", "opt" + (o.recommended ? " recommended" : ""));
    li.append(el("div", "oname", el("b", null, o.name), o.recommended ? el("span", "badge", "recommended") : null));
    li.append(el("div", "facts", ...facts(x, o, d).map(s => el("span", null, s))));
    const loss = o.effect && o.effect.lossByOrderDay;
    if (loss) {
      const days = Object.keys(loss).sort(), top = Math.max(...days.map(k => loss[k]));
      li.append(el("div", "note", "Baskets" + (d.window ? " of " + range(d.window[0], d.window[1]) : "")
        + " lost if the order is placed on:"));
      const w = el("div", "wait");
      for (const k of days) {
        w.append(el("span", "c" + (loss[k] === 0 ? " zero" : loss[k] === top ? " all" : ""), el("small", null, wdm(k)), num(loss[k])));
      }
      li.append(w);
    }
    if (o.description) li.append(el("p", "desc", o.description));
    return li;
  }

  // "Issue in SCO": the answer of the SCO data API for the issue, as it is
  function issue(x, pre) {
    if (!pre.hidden) { pre.hidden = true; return; }
    pre.hidden = false;
    pre.textContent = x.state === "deciding" ? "SCO is closing this issue\n" : "Loading the SCO answer for issue " + x.issue + "...";
    get("/morning/issue/" + encodeURIComponent(x.issue))
      .then(answer => { pre.textContent = (x.state === "deciding" ? "SCO is closing this issue\n" : "") + JSON.stringify(answer, null, 1); })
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

  function bottom(ctx) {
    const d = ctx.dash, k = d.kpis, ex = k.expiringInventory, so = k.supplierOnTime;
    const pct = v => typeof v === "number" ? v.toFixed(1) + "%" : "-";
    const tiles = el("div", "tiles");
    for (const [name, value, note] of [
      ["Late store orders", num(k.lateStoreOrders), "delivered or expected more than a day after the promised date"],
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
      el("div", "card", el("h3", null, "Late orders by store"), table([["Store"], ["Late orders", 1]],
        d.lateOrdersByStore.slice().sort((a, b) => b.value - a.value).map(s => [s.label, num(s.value)]))),
      el("div", "card", el("h3", null, "Revenue by product"), table([["Product"], ["Revenue", 1]],
        d.revenueByProduct.slice().sort((a, b) => b.value - a.value).map(p => [p.label, usd(p.value)]))));
    const bi = el("a", null, "Open in IRIS BI");
    bi.href = d.irisBiDashboard;
    bi.target = "_blank";
    bi.rel = "noopener";
    const links = el("p", "links", link("Monday sheet (PDF)", "#", pdf), bi,
      cfg.demoLogin ? el("span", "note", "(IRIS sign-in: " + cfg.demoLogin.user + " / " + cfg.demoLogin.password + ")") : null);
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

  // ---- the rules of CrunchCo, as values
  function rules(ctx) {
    const r = ctx.count.rules, dr = ctx.dash.rules || {}, sup = ctx.count.suppliers || {};
    const allow = [...new Set(Object.values(sup).map(s => s.allowanceDays))];
    let offerDays = null;
    for (const x of ctx.dec.decisions || []) for (const o of x.options || []) {
      if (o.effect && o.effect.kind === "offer") offerDays = o.effect.shelfLifeDays;
    }
    const items = (dr.dampItems || []).map(i => i.name + ", " + i.id);
    const rows = [
      ["Priority of the recommended option", ctx.dec.priority,
        "customer first: the option that protects the most baskets, orders and stores; cheapest: the one with the fewest dollars."],
      ["Allowance for a supplier's delay", r.delay,
        "cautious: the 80th percentile of the supplier's delays on its delivered shipments; normal: their median. Now "
        + (allow.length === 1 ? num(allow[0]) + " days for every supplier" : Object.entries(sup).map(([k, s]) => k + " " + num(s.allowanceDays)).join(", ")) + "."],
      ["Shelf life a store requires", num(r.minDays) + " days", "The same for every store: a lot ships only with at least this much shelf life left."],
      ["Shelf life in an offer to stores", offerDays === null ? "-" : num(offerDays) + " days", "The store rule minus a week."],
      ["Very damp air", dr.veryDampFrom === undefined ? "-" : num(dr.veryDampFrom) + "% humidity and above", "An hour of the forecast at this humidity or more is very damp."],
      ["Goods sensitive to damp air", dr.dampCategory ? "the category " + dr.dampCategory + (items.length ? " and " + items.join(", ") : "") : "-",
        "The goods the damp-air decision covers."]];
    return [el("h2", null, "CrunchCo rules"), table([["Rule"], ["Value"], ["What it means"]], rows)];
  }

  load();
})();
