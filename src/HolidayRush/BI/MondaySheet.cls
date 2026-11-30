/// The Monday sheet: the IRIS BI dashboard "Holiday Rush / Monday sheet", the numbers of the first screen of Sam's page
/// on paper (GET /api/holidayrush/bi/pdf?dashboard=Holiday%20Rush/Monday%20sheet). Its widgets read two cubes:
/// BasketsAtRiskCube, the rows this class writes into HolidayRush.Data.BasketAtRisk from the usable stock count (store
/// orders, the plan to 31 Jan, stock lots: the three tiers) and from the decisions of the page (the strip), and
/// DecisionIssueCube, the SCO cube IssueCube with the decisions (their SCO issues by type, state and who decided).
/// Sync keeps both in step with the decisions; HolidayRush.BI.SheetSync calls it every 2 s in the SCO production.
Class HolidayRush.BI.MondaySheet
{

Parameter KPI = "MorningDecisions";

/// A decision type in words.
ClassMethod TypeName(type As %Integer) As %String
{
    quit $case(+type, 1: "Order now", 2: "Shipments that hold orders", 3: "Lots that will not ship", 4: "Store orders past due", 5: "Damp air", : "")
}

/// Writes the rows of the cube from the decisions and their SCO issues when they changed (all rows when asOf changed or
/// <var>build</var> is 1) and brings both cubes up to date: synchronized, or built again with <var>build</var> 1 or a
/// new asOf. Returns "same" when nothing changed, else what was done.
ClassMethod Sync(build As %Boolean = 0) As %String
{
    set asOf = ##class(HolidayRush.AsOf).Date()
    set decisions = ..Signature("decisions"), issues = ..Signature("issues")
    set newDay = build || (asOf '= $get(^HolidayRush("sheet", "asOf")))
    if 'newDay && (decisions = $get(^HolidayRush("sheet", "decisions"))) && (issues = $get(^HolidayRush("sheet", "issues"))) quit "same"
    set done = ""
    if newDay set done = "count rows "_..FillCount()_", "
    set done = done_"decision rows "_..FillDecisions()
    if newDay || (decisions '= $get(^HolidayRush("sheet", "decisions"))) {
        for cube = "BasketsAtRiskCube", "DecisionIssueCube" {
            set sc = $select(newDay: ##class(%DeepSee.Utils).%BuildCube(cube, 0, 0), cube = "BasketsAtRiskCube": ##class(%DeepSee.Utils).%SynchronizeCube(cube, 0), 1: ##class(%DeepSee.Utils).%BuildCube(cube, 0, 0))
            if $$$ISERR(sc) $$$ThrowStatus(sc)
        }
    } else {
        for cube = "BasketsAtRiskCube", "DecisionIssueCube" {
            set sc = ##class(%DeepSee.Utils).%SynchronizeCube(cube, 0)
            if $$$ISERR(sc) $$$ThrowStatus(sc)
        }
    }
    set ^HolidayRush("sheet", "asOf") = asOf, ^HolidayRush("sheet", "decisions") = decisions, ^HolidayRush("sheet", "issues") = issues
    quit done_$select(newDay: ", cubes built", 1: ", cubes synchronized")
}

/// What the rows depend on: "decisions", the decisions of the count (SC_Data.MorningDecision); "issues", their SCO
/// issues (state and resolution user) and the deciding marks of the Decides that wait for SCO.
ClassMethod Signature(part As %String) As %String
{
    set out = ""
    if part = "decisions" {
        set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, state, baskets, usd, deadline FROM SC_Data.MorningDecision ORDER BY uid")
        while rs.%Next() { set out = out_$lb($lb(rs.uid, rs.state, rs.baskets, rs.usd, rs.deadline)) }
        quit out
    }
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT ID, uid, status, resolutionType, resolutionUser FROM SC_Data.Issue WHERE triggerObjectId = ? ORDER BY ID", ..#KPI)
    while rs.%Next() { set out = out_$lb($lb(rs.ID, rs.status, rs.resolutionType, rs.resolutionUser, ##class(HolidayRush.Morning.Decisions).Deciding(rs.uid) '= "")) }
    quit out
}

/// Writes the count rows: each open store order (past due, before this week, this week, later; from stock, waiting or
/// short), the plan of each product to 31 Jan with the component that limits it, each lot that will not ship before its
/// ship-by day, is past it or has expired; each with the decision of the page it is behind. Returns the number of rows.
ClassMethod FillCount() As %Integer [ Language = python ]
{
import datetime as D, json, iris

c = json.loads(iris.cls("HolidayRush.Morning.UsableStock").Count("", "cautious", 1, "consume", 2))
me = iris.cls("HolidayRush.BI.MondaySheet")
as_of, monday, sunday = c["asOf"], c["week"]["from"], c["week"]["to"]
try:
    iris.sql.exec("DELETE FROM HolidayRush_Data.BasketAtRisk WHERE rowKind = 'Count'")
except Exception as e:
    if getattr(e, "sqlcode", 0) != 100:  # 100: there were no rows
        raise
cols = ["rowKind", "tier", "grp", "supply", "inTransit", "purchases", "partly", "store", "product", "component", "decision", "decisionType",
        "baskets", "planBaskets", "orders", "lots", "units", "usd"]
insert = iris.sql.prepare("INSERT INTO HolidayRush_Data.BasketAtRisk (" + ", ".join(cols) + ", day, componentRunsOut) VALUES (" +
                          ", ".join("?" * (len(cols) + 2)) + ")")
n = [0]


def h(day):
    # a day YYYY-MM-DD as an IRIS date (days since 31 Dec 1840)
    return D.date.fromisoformat(day[:10]).toordinal() - D.date(1840, 12, 31).toordinal() if day else None


def add(row, day=None, runs_out=None):
    # "" is NULL in IRIS SQL; None would reach it as a Python object
    insert.execute(*["" if v is None else v for v in [row.get(k) for k in cols] + [h(day), h(runs_out)]])
    n[0] += 1


findings = {f["key"]: f for f in c["findings"]}
# store orders: the classification of the count, the order's store, value and committed ship day from the SCO table
so = {}
for r in iris.sql.exec("SELECT uid, customerId, orderValue, orderStatus, %ODBCOUT(committedShipDate) FROM SC_Data.SalesOrder"):
    so[r[0]] = r
supply = {"fromStock": "From stock", "waiting": "Waiting", "short": "Short"}
for u, o in sorted(c["orders"].items()):
    _, store, value, status, committed = so[u]
    committed = str(committed)[:10]
    period = "Past due" if committed < as_of else "Before this week" if committed < monday else "This week" if committed <= sunday else "Later"
    decision = "4-pastDue" if period == "Past due" and "4-pastDue" in findings else None
    add({"rowKind": "Count", "tier": "Store orders", "grp": period, "supply": supply[o["status"]], "inTransit": "Yes" if o["shipments"] else "No",
         "purchases": "Yes" if o["purchases"] else "No", "partly": "Partly shipped" if str(status).upper() == "PARTIALSHIP" else "Not started",
         "store": store, "decision": decision, "decisionType": me.TypeName(4) if decision else None,
         "baskets": c["orderBaskets"][u], "orders": 1, "usd": float(value or 0)}, committed)
# the plan of each product to 31 Jan: short baskets and all baskets, the component that limits it and the day it runs out
for p, x in c["planExact"].items():
    comps = [k for k in x["components"] if findings.get("1-" + k, {}).get("baskets", 0) > 0] or x["components"]
    comp = comps[0] if comps else None
    decision = "1-" + comp if comp and findings.get("1-" + comp, {}).get("baskets", 0) > 0 else None
    add({"rowKind": "Count", "tier": "Plan", "grp": "Plan to 31 Jan", "product": p, "component": comp, "decision": decision,
         "decisionType": me.TypeName(1) if decision else None, "baskets": x["short"], "planBaskets": x["baskets"]},
        x["firstShortDay"], c["plan"]["byComponent"].get(comp, {}).get("firstShortDay") if comp else None)
# stock lots: the rows of type 3 of the page (HolidayRush.Morning.Decisions.LotRows) give the decision of each lot
rows = json.loads(iris.cls("HolidayRush.Morning.Decisions").LotRows(json.dumps({"asOf": as_of, "lotsExact": c["lotsExact"], "price": c["price"]})))
lot_decision = {i: key for key, r in rows.items() for i in r["ids"]}
groups = {"wontMakeIt": "Will not ship", "pastBoundary": "Past ship-by day", "expired": "Expired"}
for i, x in sorted(c["lotsExact"].items()):
    if x["status"] not in groups:
        continue
    decision = lot_decision.get(i)
    add({"rowKind": "Count", "tier": "Stock", "grp": groups[x["status"]], "component": x["comp"], "decision": decision,
         "decisionType": me.TypeName(3) if decision else None, "lots": 1, "units": x["left"], "usd": x["left"] * c["price"].get(x["comp"], 0)},
        x["boundary"])
return n[0]
}

/// Writes the decision rows: each decision of Sam's page as the page lists it (HolidayRush.Morning.Decisions.List), with
/// its state (Open; Decided, also while SCO takes the choice; Closed), who decided, its baskets, the baskets the chosen
/// option closes and the plan baskets too late for any decision today. Returns the number of rows.
ClassMethod FillDecisions() As %Integer
{
    set list = ##class(HolidayRush.Morning.Decisions).List()
    set rs = ##class(%SQL.Statement).%ExecDirect(, "DELETE FROM HolidayRush_Data.BasketAtRisk WHERE rowKind = 'Decision'")
    if rs.%SQLCODE < 0 $$$ThrowStatus($$$ERROR($$$SQLError, rs.%SQLCODE, rs.%Message))
    set n = 0, iter = $select($isobject(list.decisions): list.decisions, 1: []).%GetIterator()
    while iter.%GetNext(, .row) {
        set state = $case(row.state, "decided": "Decided", "deciding": "Decided", "closed": "Closed", : "Open")
        set user = $select($isobject(row.decided): row.decided.user, $isobject(row.deciding): row.deciding.user, 1: "")
        set chosen = $select($isobject(row.decided): row.decided.option, $isobject(row.deciding): row.deciding.option, 1: "")
        set closes = 0, opts = row.options.%GetIterator()
        while (state = "Decided") && opts.%GetNext(, .o) {
            if (o.option = chosen) && $isobject(o.effect) set closes = +o.effect.closes
        }
        set tooLate = $select($isobject(row.analysis) && $isobject(row.analysis.data): +row.analysis.data.cantSave, 1: 0)
        set tier = $case(row.basis, "orders": "Store orders", "plan": "Plan", : "Stock")
        set rs = ##class(%SQL.Statement).%ExecDirect(, "INSERT INTO HolidayRush_Data.BasketAtRisk (rowKind, tier, decision, decisionType, decisionState, decidedBy,"
            _" day, baskets, usd, decisions, closes, tooLate) VALUES ('Decision', ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)",
            tier, row.decision, ..TypeName(row.type), state, user, $zdateh(row.deadline, 3, , , , , , , ""), row.baskets, row.usd, closes, tooLate)
        if rs.%SQLCODE < 0 $$$ThrowStatus($$$ERROR($$$SQLError, rs.%SQLCODE, rs.%Message))
        set n = n + 1
    }
    quit n
}

/// For an SCO issue (DecisionIssueCube): the type, label or baskets of the decision of Sam's page it was raised for,
/// "" for an issue of another KPI.
ClassMethod IssueDecision(trigger As %String, decision As %String, what As %String) As %String
{
    quit:(trigger '= ..#KPI) ""
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT decisionType, label, baskets FROM SC_Data.MorningDecision WHERE uid = ?", decision)
    quit:'rs.%Next() ""
    quit $case(what, "type": ..TypeName(rs.decisionType), "label": rs.label, : +rs.baskets)
}

/// Yes for the SCO issue of a decision on Sam's page today (the latest issue of a decision the count found), else No.
ClassMethod IssueOnPage(id As %Integer, trigger As %String, decision As %String) As %String
{
    quit:(trigger '= ..#KPI) "No"
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT MAX(i.ID) AS latest FROM SC_Data.Issue i JOIN SC_Data.MorningDecision d ON d.uid = i.impactedObjectId"
        _" WHERE i.triggerObjectId = ? AND i.impactedObjectId = ? AND d.state = 'decide'", trigger, decision)
    quit $select(rs.%Next() && (rs.latest = id): "Yes", 1: "No")
}

/// The state of a decision's SCO issue: Waiting for Sam (not closed), Decided (closed by the analysis process with a
/// resolution user), No longer valid (closed by SCO when the count no longer finds the decision) or Closed.
ClassMethod IssueState(status As %String, resolutionType As %String, user As %String) As %String
{
    quit:(status '= "closed") "Waiting for Sam"
    quit:((resolutionType = "bpl") && (user '= "")) "Decided"
    quit:(resolutionType = "noLongerValid") "No longer valid"
    quit "Closed"
}

}
