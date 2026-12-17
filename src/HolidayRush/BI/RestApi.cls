/// The IRIS BI REST API of InterSystems for Sam: the web application /api/holidayrush-bi (HolidayRush.Setup, CreateBIRestApp).
/// /api/deepsee, where IRIS mounts the same API, sets the roles of a request back to the user's login roles
/// (%Api.DeepSee, OnPreDispatch), and Sam has no database at login: his roles in the SC database are application roles,
/// as in /csp/holidayrush and /MDX2JSON. This class is a map of paths and nothing else: the class of InterSystems behind
/// /api/deepsee, %DeepSee.REST.v3, answers every call, at the same paths after the root
/// (/api/holidayrush-bi/v3/SC/Info/..., /api/holidayrush-bi/v3/SC/Data/...). The map passes only Info and Data (the
/// lookahead of the prefix): Command (BuildCube and the other calls that change cubes) and any namespace but SC get 404.
Class HolidayRush.BI.RestApi Extends %CSP.REST
{

XData UrlMap [ XMLNamespace = "http://www.intersystems.com/urlmap" ]
{
<Routes>
<Map Prefix="/v3/(SC)(?=/(?:Info|Data)/)" Forward="%DeepSee.REST.v3"/>
</Routes>
}

}
