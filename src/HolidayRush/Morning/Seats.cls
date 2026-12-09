Include Ensemble

/// Demo seats of Sam's page: with DEMO_SLOTS (an environment variable of the container: 0 locally, 12 on the open demo)
/// above 0, each visitor of the demo decides on a seat of his own - a copy of Sam's open decisions as SCO issues with
/// their analyses and a rule of its own - and does not see what the others decided. A seat issue is an ordinary SCO
/// issue: trigger BPL, trigger object "MorningDecisions seat N", the decision as its impacted object, analysed by the
/// same business process as Sam's issues; the options of a decision are counted once per decision, day of the data and
/// forecast and kept for every seat. The page takes a seat (POST /morning/seat): a free one at once; with none free, the
/// seat whose visitor has not been seen for more than 10 minutes (started over first when it has decisions), or one
/// whose visitor has sent no request with its cookie for 20 s since he got it; with none of those, the page is read only.
/// One address of the visitors (CF-Connecting-IP, which the demo's proxy sets) holds up to 4 seats. The seat is a random
/// mark in a cookie, no personal data (the address is kept as a hash, with the seat); the decisions, the rule and
/// the issue answers of a seat take only the seat's own issues (another seat's issue: 403). Start over moves the visitor
/// to a free seat that is ready at once and leaves his seat to be started over (a seat without a decision or a rule of
/// its own stays as it is); a seat without an action for 30 minutes
/// is started over and freed. The keeper of the state (HolidayRush.Morning.Keeper) builds and starts over the seats, one
/// at a time, selectively: a decided issue is deleted and copied again, an issue waiting for the visitor stays. A
/// request without the cookie reads Sam's own page, as with DEMO_SLOTS 0, where nothing here runs; with seats it does
/// not change it (Required): Decide, the rule and Start over of Sam's own page are for a user who may run the app.
Class HolidayRush.Morning.Seats
{

Parameter TAG = "MorningDecisions seat ";

Parameter COOKIE = "HolidayRushSeat";

/// Minutes without a request from its visitor after which a seat may go to a new visitor when no seat is free.
Parameter IDLEMINUTES = 10;

/// Minutes without an action (Decide, a rule, Start over) after which a seat is started over and freed.
Parameter FREEMINUTES = 30;

/// Seconds after which a seat whose visitor has sent no request with its cookie since he got it may go to a new visitor
/// when no seat is free (a client that keeps no cookie, a link preview).
Parameter UNUSEDSECONDS = 20;

/// Seats one address of the visitors holds at most (CF-Connecting-IP; the people of one office behind one address each
/// get a morning of their own).
Parameter PERADDRESS = 4;

Parameter MAXSEATS = 50;

/// The number of seats: DEMO_SLOTS, 0 when not set.
ClassMethod Count() As %Integer
{
    set n = $system.Util.GetEnviron("DEMO_SLOTS")
    quit $select(n '? 1.3N: 0, n > ..#MAXSEATS: ..#MAXSEATS, 1: +n)
}

/// The trigger object of the issues of seat <var>n</var>.
ClassMethod TriggerObject(n As %Integer) As %String
{
    quit ..#TAG_n
}

/// True for an issue of a seat (its trigger type and trigger object).
ClassMethod IsSeatIssue(trigger As %String, object As %String) As %Boolean
{
    quit (trigger = "BPL") && ($extract(object, 1, $length(..#TAG)) = ..#TAG)
}

/// The seat of the visitor of this request: "" without seats or without the cookie (Sam's own page), the seat's number,
/// or -1 when the cookie names a seat that is no longer his (given to another visitor or started over and freed).
ClassMethod Visitor() As %String
{
    quit:'..Count() ""
    set token = %request.GetCookie(..#COOKIE)
    quit:(token = "") ""
    set n = $select(..IsToken(token): $get(^HolidayRush("seatToken", token)), 1: "")
    quit:((n = "") || ($get(^HolidayRush("seats", n, "token")) '= token)) -1
    // seen now; and used: its visitor keeps the cookie
    set ^HolidayRush("seats", n, "seen") = ##class(HolidayRush.Morning.Decisions).Now(), ^HolidayRush("seats", n, "used") = 1
    quit n
}

/// Decide, the rule or Start over without a seat (<var>seat</var> "", no cookie): with seats it would change Sam's own
/// page, which every visitor without a seat reads and the Monday sheet prints, so it is refused (403 seatRequired)
/// unless the user has the resource HolidayRush_Run (the install and the checks). Returns "" when the request goes on
/// (no seats, the visitor's seat, or a lost seat, which answers 409 seatLost), else [HTTP code, answer].
ClassMethod Required(seat As %String) As %DynamicArray
{
    quit:((seat '= "") || '..Count() || $system.Security.Check("HolidayRush_Run", "USE")) ""
    quit [403, {"reason": "seatRequired", "error": "On the open demo Decide, the rules and Start over are for a seat of your own: reload the page to take one"}]
}

/// The answer for a cookie that no longer holds a seat: the page takes a seat again.
ClassMethod Lost() As %DynamicArray
{
    quit [409, {"reason": "seatLost", "error": "This demo seat is no longer yours: the page takes another one"}]
}

/// POST /morning/seat: the seat of the visitor. Without seats {"mode": "shared"}; his seat when the cookie holds one;
/// else a free seat (ready first), else of the seats whose visitor has not been seen for more than 10 minutes, or has
/// sent no request with its cookie for 20 s since he got it, the one seen longest ago; {"mode": "seat", "seat", "seats",
/// "state"} with the cookie. None, or 4 seats held from the visitor's address already: {"mode": "readOnly"} and the
/// cookie cleared. Needs the resource HolidayRush_Decide. Returns [HTTP code, answer].
ClassMethod Take() As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Decide", "USE") quit [403, {"error": "A demo seat needs the resource HolidayRush_Decide"}]
    set count = ..Count()
    quit:'count [200, {"mode": "shared"}]
    set now = ##class(HolidayRush.Morning.Decisions).Now(), seat = ..Visitor()
    lock +^HolidayRush("seats"):5
    if '$test quit [409, {"reason": "busy", "error": "The demo seats are busy, try again"}]
    if seat < 1 {
        set seat = "", building = "", from = ..From()
        if (from = "") || (..Held(from) < ..#PERADDRESS) {
            for n = 1:1:count {
                continue:($get(^HolidayRush("seats", n, "token")) '= "")
                if $get(^HolidayRush("seats", n, "state")) = "ready" set seat = n quit
                if building = "" set building = n
            }
            if seat = "" set seat = building
            if seat = "" {
                // of the seats whose visitor is gone (not seen for more than 10 minutes, or no request with the cookie for
                // 20 s since he got it), the one seen longest ago
                for n = 1:1:count {
                    set seen = $get(^HolidayRush("seats", n, "seen"), 0)
                    set unused = '$get(^HolidayRush("seats", n, "used")) && (now - $get(^HolidayRush("seats", n, "taken"), 0) > ..#UNUSEDSECONDS)
                    continue:((now - seen <= (..#IDLEMINUTES * 60)) && 'unused)
                    if (seat = "") || (seen < $get(^HolidayRush("seats", seat, "seen"), 0)) set seat = n
                }
                // its decisions are not the new visitor's: started over before he uses it
                if (seat '= "") && $get(^HolidayRush("seats", seat, "dirty")) do ..Queue(seat)
            }
            if seat '= "" do ..Assign(seat, now, from)
        }
    }
    lock -^HolidayRush("seats")
    if seat = "" {
        if %request.GetCookie(..#COOKIE) '= "" do %response.SetCookie(..#COOKIE, "", "Thu, 01 Jan 1970 00:00:00 GMT", ..CookiePath(), "", 0, 1, "Strict")
        quit [200, {"mode": "readOnly", "seats": (count)}]
    }
    quit [200, {"mode": "seat", "seat": (+seat), "seats": (count), "state": (..State(seat))}]
}

/// Gives seat <var>n</var> to the visitor of this request: a new random mark, in his cookie, and his address <var>from</var>
/// (From) with the seat; not used until a request comes with the cookie.
ClassMethod Assign(n As %Integer, now As %Numeric, from As %String) [ Private ]
{
    set old = $get(^HolidayRush("seats", n, "token"))
    if old '= "" kill ^HolidayRush("seatToken", old)
    set token = $zconvert(##class(%xsd.hexBinary).LogicalToXSD($system.Encryption.GenCryptRand(16)), "L")
    set ^HolidayRush("seatToken", token) = n, ^HolidayRush("seats", n, "token") = token
    set ^HolidayRush("seats", n, "seen") = now, ^HolidayRush("seats", n, "taken") = now, ^HolidayRush("seats", n, "from") = from
    kill ^HolidayRush("seats", n, "used")
    do %response.SetCookie(..#COOKIE, token, "", ..CookiePath(), "", 0, 1, "Strict")
}

/// The address of the visitor of this request as the demo's proxy gives it (the header CF-Connecting-IP), kept as a hash
/// (SHA-256, 16 hexadecimal digits); "" without the header (a local install, the demo's own watch: no limit).
ClassMethod From() As %String [ Private ]
{
    set ip = %request.GetCgiEnv("HTTP_CF_CONNECTING_IP")
    quit:(ip = "") ""
    quit $extract($zconvert(##class(%xsd.hexBinary).LogicalToXSD($system.Encryption.SHAHash(256, ip)), "L"), 1, 16)
}

/// The seats held now from the address <var>from</var> (From).
ClassMethod Held(from As %String) As %Integer [ Private ]
{
    set k = 0
    for n = 1:1:..Count() {
        if ($get(^HolidayRush("seats", n, "token")) '= "") && ($get(^HolidayRush("seats", n, "from")) = from) set k = k + 1
    }
    quit k
}

ClassMethod CookiePath() As %String [ Private ]
{
    quit "/api/holidayrush/"
}

/// A mark as Assign makes it: 32 hexadecimal digits.
ClassMethod IsToken(token As %String) As %Boolean [ Private ]
{
    quit ($length(token) = 32) && ($translate(token, "0123456789abcdef") = "")
}

/// The state of a seat for the page: ready, or resetting while it is built or started over.
ClassMethod State(n As %Integer) As %String
{
    quit $select($get(^HolidayRush("seats", n, "state")) = "ready": "ready", 1: "resetting")
}

/// How long the last start over of a seat took, in seconds, or "".
ClassMethod LastResetSeconds(n As %Integer) As %Numeric
{
    set last = $get(^HolidayRush("seats", n, "last"))
    quit:(last = "") ""
    quit {}.%FromJSON(last).seconds
}

/// A visitor's action on his seat (Decide, a rule, Start over): the clock of the 30 minutes and the seat's decisions
/// to start over.
ClassMethod Touch(n As %Integer)
{
    set ^HolidayRush("seats", n, "lastAction") = ##class(HolidayRush.Morning.Decisions).Now()
    set ^HolidayRush("seats", n, "dirty") = 1
}

/// Puts seat <var>n</var> in the keeper's queue of start overs.
ClassMethod Queue(n As %Integer) [ Private ]
{
    if $get(^HolidayRush("seats", n, "state")) = "ready" set ^HolidayRush("seats", n, "state") = "resetting"
    if '$data(^HolidayRush("seats", n, "request")) set ^HolidayRush("seats", n, "request") = ##class(HolidayRush.Morning.Decisions).Now()
}

/// "" when issue <var>issueUid</var> is an issue of seat <var>seat</var> (its row id in <var>id</var>); else the
/// refusal: 404 not a decision issue, 403 an issue of another seat or of Sam's own page.
ClassMethod Owns(seat As %Integer, issueUid As %String, Output id As %Integer) As %DynamicArray
{
    set id = "", trigger = "", object = "", kpi = ##class(HolidayRush.Morning.Decisions).#KPI
    &sql(SELECT ID, triggerType, triggerObjectId INTO :id, :trigger, :object FROM SC_Data.Issue WHERE uid = :issueUid)
    if (id = "") || '(((trigger = "KPI") && (object = kpi)) || ..IsSeatIssue(trigger, object)) {
        set id = ""
        quit [404, {"error": ("No decision issue "_issueUid)}]
    }
    if '..IsSeatIssue(trigger, object) || (object '= ..TriggerObject(seat)) {
        set id = ""
        quit [403, {"reason": "otherSeat", "error": ("Issue "_issueUid_" is not on your demo seat")}]
    }
    quit ""
}

/// Start over on a seat: a free seat that is ready is the visitor's at once (200, ready) and his seat is started over
/// behind him; with none, his seat is started over and he waits for it (202, resetting). A seat without a decision or a
/// rule of the visitor's own has nothing to start over: he stays on it and it is not queued (200 ready, or 202 while it
/// is built). Needs the resource HolidayRush_Decide. Returns [HTTP code, answer].
ClassMethod StartOver(seat As %Integer) As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Decide", "USE") quit [403, {"error": "Start over needs the resource HolidayRush_Decide"}]
    lock +^HolidayRush("seats"):5
    if '$test quit [409, {"reason": "busy", "error": "The demo seats are busy, try again"}]
    if '$get(^HolidayRush("seats", seat, "dirty")) {
        set state = ..State(seat)
        lock -^HolidayRush("seats")
        quit [($select(state = "ready": 200, 1: 202)), {"state": (state), "seat": (+seat)}]
    }
    set now = ##class(HolidayRush.Morning.Decisions).Now(), next = ""
    if ..State(seat) = "ready" {
        for n = 1:1:..Count() {
            if (n '= seat) && ($get(^HolidayRush("seats", n, "token")) = "") && ($get(^HolidayRush("seats", n, "state")) = "ready") set next = n quit
        }
    }
    do ..Touch(seat), ..Queue(seat)
    if next '= "" {
        set old = $get(^HolidayRush("seats", seat, "token"))
        if old '= "" kill ^HolidayRush("seatToken", old)
        kill ^HolidayRush("seats", seat, "token")
        do ..Assign(next, now, ..From())
    }
    lock -^HolidayRush("seats")
    quit:(next = "") [202, {"state": "resetting"}]
    quit [200, {"state": "ready", "seat": (next)}]
}

/// The keeper's turn (every second, when Sam's page has no start over to run): seats are set up, a seat without an
/// action for 30 minutes is freed (and queued when it has decisions), and the seat that has waited longest is built or
/// started over.
ClassMethod Tick()
{
    set count = ..Count()
    quit:'count
    lock +^HolidayRush("seats"):1
    quit:'$test
    set now = ##class(HolidayRush.Morning.Decisions).Now(), next = "", first = ""
    for n = 1:1:count {
        if '$data(^HolidayRush("seats", n, "state")) set ^HolidayRush("seats", n, "state") = "building", ^HolidayRush("seats", n, "request") = now
        set token = $get(^HolidayRush("seats", n, "token"))
        if token '= "" {
            set last = $get(^HolidayRush("seats", n, "lastAction"), 0), taken = $get(^HolidayRush("seats", n, "taken"), 0)
            if now - $select(last > taken: last, 1: taken) > (..#FREEMINUTES * 60) {
                kill ^HolidayRush("seatToken", token), ^HolidayRush("seats", n, "token")
                if $get(^HolidayRush("seats", n, "dirty")) do ..Queue(n)
            }
        }
        set r = $get(^HolidayRush("seats", n, "request"))
        if (r '= "") && ((first = "") || (r < first)) set next = n, first = r
    }
    lock -^HolidayRush("seats")
    quit:(next = "")
    try {
        do ..Rebuild(next)
    } catch ex {
        // the seat goes to the back of the queue; the error stays in the event log
        set ^HolidayRush("seats", next, "request") = ##class(HolidayRush.Morning.Decisions).Now()
        set ^HolidayRush("seats", next, "lastError") = ex.DisplayString()
        $$$LOGERROR("Keeper, seat "_next_": "_ex.DisplayString())
    }
}

/// Builds or starts over seat <var>n</var>, selectively: waits for its Decides that wait for SCO, finishing those SCO
/// closes late (up to CLOSESECONDS of HolidayRush.Morning.Decisions, the longest a mark counts); a decided
/// (closed) issue is deleted; an issue of a decision that is gone, an older second issue of a decision, or one whose
/// analysis failed or has not reached workflow in 60 s, or whose workflow action failed, is closed and deleted; an issue
/// waiting for the visitor stays, one
/// without an analysis gets one.
/// Each decision of the page without an issue on the seat gets a copy of Sam's issue and its analysis; the rule goes back
/// to its default; the seat is ready when every analysis waits for the visitor and no closed issue or Decide waiting for
/// SCO is left on it (else it is queued again).
ClassMethod Rebuild(n As %Integer)
{
    set start = $zh, tag = ..TriggerObject(n), out = {"seat": (+n), "deleted": 0, "closed": 0, "kept": 0, "opened": 0}
    while ..Deciding(tag) && ($zh - start < ##class(HolidayRush.Morning.Decisions).#CLOSESECONDS) { do ##class(HolidayRush.Morning.Keeper).FinishMarks() hang 0.2 }
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid FROM SC_Data.MorningDecision WHERE state = 'decide'")
    while rs.%Next() { set want(rs.uid) = "" }
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid, status, impactedObjectId AS decision FROM SC_Data.Issue WHERE triggerType = 'BPL' AND triggerObjectId = ? ORDER BY ID DESC", tag)
    while rs.%Next() {
        set decision = rs.decision
        if rs.status = "closed" {
            do ##class(HolidayRush.Morning.ScoCalls).Delete(rs.uid)
            set out.deleted = out.deleted + 1
            continue
        }
        set drop = '$data(want(decision)) || $data(have(decision))
        if 'drop {
            set sco = ##class(HolidayRush.Morning.ScoCalls).Issue(rs.uid)
            set status = ##class(HolidayRush.Morning.Decisions).AnalysisStatus(sco)
            if status '= "workflow" {
                set since = $select($isobject(sco.latestAnalysis): sco.latestAnalysis.recordCreatedTime, 1: sco.recordCreatedTime)
                set drop = (status = "failed") || (sco.status = "workflow action error") || (##class(HolidayRush.Morning.Decisions).Now() - ##class(HolidayRush.Morning.Keeper).Seconds(since) > ##class(HolidayRush.Morning.Keeper).#STUCKSECONDS)
            }
        }
        if drop {
            do ##class(HolidayRush.Morning.ScoCalls).Close(rs.uid)
            do ##class(HolidayRush.Morning.ScoCalls).Delete(rs.uid)
            set out.closed = out.closed + 1
        } else {
            set have(decision) = rs.uid, out.kept = out.kept + 1
            // an issue left without an analysis (a build that stopped half way) gets one now
            if status = "" do ##class(HolidayRush.Morning.ScoCalls).RunAnalysis(rs.uid)
        }
    }
    set decision = ""
    for {
        set decision = $order(want(decision))
        quit:(decision = "")
        continue:$data(have(decision))
        set uid = ##class(HolidayRush.Morning.ScoCalls).CreateSeatIssue(n, decision)
        do ##class(HolidayRush.Morning.ScoCalls).RunAnalysis(uid)
        set out.opened = out.opened + 1
    }
    set out.waited = ..WaitForAnalyses(tag, 30)
    // ready only with nothing of the visitor before left: no closed issue on the seat and no Decide that waits for SCO
    // (one that came while the seat was built is queued again)
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT COUNT(*) AS k FROM SC_Data.Issue WHERE triggerType = 'BPL' AND triggerObjectId = ? AND status = 'closed'", tag)
    set out.left = $select(rs.%Next(): +rs.k, 1: 0) + ..Deciding(tag)
    lock +^HolidayRush("seats"):5
    kill ^HolidayRush("seats", n, "priority"), ^HolidayRush("seats", n, "request")
    if (out.waited < 0) || out.left {
        set ^HolidayRush("seats", n, "request") = ##class(HolidayRush.Morning.Decisions).Now()
    } else {
        set ^HolidayRush("seats", n, "state") = "ready", ^HolidayRush("seats", n, "dirty") = 0
    }
    set out.seconds = +$fnumber($zh - start, "", 2)
    set ^HolidayRush("seats", n, "last") = out.%ToJSON()
    lock -^HolidayRush("seats")
    $$$LOGINFO("Seat "_n_": "_out.%ToJSON())
}

/// True while a Decide on an issue of the seat waits for SCO.
ClassMethod Deciding(tag As %String) As %Boolean [ Private ]
{
    set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid FROM SC_Data.Issue WHERE triggerType = 'BPL' AND triggerObjectId = ? AND status <> 'closed'", tag), any = 0
    while rs.%Next() {
        if ##class(HolidayRush.Morning.Decisions).Deciding(rs.uid) '= "" set any = 1 quit
    }
    quit any
}

/// Waits until every open issue of the seat has its analysis waiting for the visitor; the seconds waited, or -1 after
/// <var>timeout</var> seconds.
ClassMethod WaitForAnalyses(tag As %String, timeout As %Numeric) As %Numeric [ Private ]
{
    set start = $zh
    for {
        set waiting = 0
        set rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT uid FROM SC_Data.Issue WHERE triggerType = 'BPL' AND triggerObjectId = ? AND status <> 'closed'", tag)
        while rs.%Next() {
            if ##class(HolidayRush.Morning.Decisions).AnalysisStatus(##class(HolidayRush.Morning.ScoCalls).Issue(rs.uid)) '= "workflow" set waiting = waiting + 1
        }
        quit:'waiting
        if $zh - start > timeout quit
        hang 0.2
    }
    quit $select(waiting: -1, 1: +$fnumber($zh - start, "", 2))
}

/// The options of the decision of an issue for its analysis (HolidayRush.Morning.DecisionAnalysis): for Sam's own issue
/// the count's what-ifs, Decisions.Options; for a seat issue the same answer, counted once per decision, day of the data
/// and forecast and kept for every seat (the rules of the count are fixed; the priority is not an input: the analysis
/// holds the choice under both).
ClassMethod AnalysisOptions(issue As SC.Data.Issue) As %String
{
    set key = issue.impactedObjectId
    quit:'..IsSeatIssue(issue.triggerType, issue.triggerObjectId) ##class(HolidayRush.Morning.Decisions).Options(key)
    set day = $lb(##class(HolidayRush.AsOf).Date(), $get(^HolidayRush("weatherFile")))
    set kept = $get(^HolidayRush("seatOptions", key))
    quit:((kept '= "") && ($list(kept, 1, 2) = day)) $list(kept, 3)
    set json = ##class(HolidayRush.Morning.Decisions).Options(key)
    if {}.%FromJSON(json).error = "" set ^HolidayRush("seatOptions", key) = day_$lb(json)
    quit json
}

/// GET /morning/seats: the seats for the checks and the demo's watch - each with its state, whether a visitor holds it,
/// seconds since his last request and action, its open issues and its last build. Needs the resource HolidayRush_Run.
ClassMethod Status() As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit [403, {"error": "The seats need the resource HolidayRush_Run (superuser has it; Sam takes a seat with POST /morning/seat)"}]
    set now = ##class(HolidayRush.Morning.Decisions).Now(), out = {"seats": (..Count()), "list": []}
    for n = 1:1:..Count() {
        set issues = 0, rs = ##class(%SQL.Statement).%ExecDirect(, "SELECT COUNT(*) AS k FROM SC_Data.Issue WHERE triggerType = 'BPL' AND triggerObjectId = ? AND status <> 'closed'", ..TriggerObject(n))
        if rs.%Next() set issues = +rs.k
        set last = $get(^HolidayRush("seats", n, "last")), seen = $get(^HolidayRush("seats", n, "seen")), action = $get(^HolidayRush("seats", n, "lastAction"))
        set s = {"seat": (n), "state": ($get(^HolidayRush("seats", n, "state"))), "taken": ($get(^HolidayRush("seats", n, "token")) '= ""),
            "used": (+$get(^HolidayRush("seats", n, "used"))), "dirty": (+$get(^HolidayRush("seats", n, "dirty"))),
            "queued": ($data(^HolidayRush("seats", n, "request")) > 0), "openIssues": (issues)}
        do s.%Set("taken", s.taken, "boolean"), s.%Set("used", s.used, "boolean"), s.%Set("queued", s.queued, "boolean")
        do s.%Set("seenSecondsAgo", $select(seen = "": "", 1: now - seen), $select(seen = "": "null", 1: "number"))
        do s.%Set("actionSecondsAgo", $select(action = "": "", 1: now - action), $select(action = "": "null", 1: "number"))
        if last '= "" set s.last = {}.%FromJSON(last)
        do out.list.%Push(s)
    }
    quit [200, (out)]
}

/// POST /morning/seats, for the install and the checks: {"action": "free"} - every seat freed (a seat with decisions is
/// started over); {"action": "idle", "seat": n, "minutes": m} - the last request and action of seat n moved m minutes
/// back, as if its visitor had left. Needs the resource HolidayRush_Run. Returns [HTTP code, answer].
ClassMethod Manage(body As %DynamicObject) As %DynamicArray
{
    if '$system.Security.Check("HolidayRush_Run", "USE") quit [403, {"error": "Managing the seats needs the resource HolidayRush_Run"}]
    set action = $select($isobject(body): body.action, 1: "")
    lock +^HolidayRush("seats"):5
    if '$test quit [409, {"reason": "busy", "error": "The demo seats are busy, try again"}]
    set count = ..Count(), answer = ""
    if action = "free" {
        for n = 1:1:count {
            set token = $get(^HolidayRush("seats", n, "token"))
            if token '= "" kill ^HolidayRush("seatToken", token), ^HolidayRush("seats", n, "token")
            if $get(^HolidayRush("seats", n, "dirty")) do ..Queue(n)
        }
        set answer = [200, {"freed": (count)}]
    } elseif (action = "idle") && (body.seat ? 1.3N) && (body.seat >= 1) && (body.seat <= count) && (body.minutes ? 1.4N) {
        for node = "seen", "lastAction", "taken" {
            if $data(^HolidayRush("seats", body.seat, node)) set ^HolidayRush("seats", body.seat, node) = ^HolidayRush("seats", body.seat, node) - (body.minutes * 60)
        }
        set answer = [200, {"seat": (+body.seat), "minutes": (+body.minutes)}]
    }
    lock -^HolidayRush("seats")
    quit:$isobject(answer) answer
    quit [400, {"reason": "badRequest", "error": ("the body is {""action"": ""free""} or {""action"": ""idle"", ""seat"": 1 to "_count_", ""minutes"": m}")}]
}

}
