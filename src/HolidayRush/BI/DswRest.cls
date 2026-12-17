/// The REST API of DeepSeeWeb (MDX2JSON, web application /MDX2JSON) as the setup leaves it (HolidayRush.BI.Dsw):
/// every call of MDX2JSON.REST, but the two that save a dashboard, /saveWidget and /deleteWidget, only for a user
/// who may edit dashboards in IRIS BI (the resource %DeepSee_PortalEdit). MDX2JSON saves a dashboard without asking
/// for that right, so any user who may read the dashboards in DSW could change or delete their widgets; Sam views
/// them, as in IRIS BI, and his own DSW settings (the arrangement of the PDF report among them) stay his to change.
Class HolidayRush.BI.DswRest Extends MDX2JSON.REST
{

/// The routes of MDX2JSON that change a dashboard.
Parameter EDITS = "/savewidget,/deletewidget";

ClassMethod OnPreDispatch(pUrl As %String, pMethod As %String, ByRef pContinue As %Boolean) As %Status
{
    set sc = ##super(pUrl, pMethod, .pContinue)
    set route = $zconvert($zstrip(pUrl, ">", "/"), "L")
    if pContinue && $listfind($listfromstring(..#EDITS), route) && '$system.Security.Check("%DeepSee_PortalEdit", "USE") {
        set pContinue = 0
        set %response.Status = "403 Forbidden"
        write {"Error": "Changing a dashboard needs the right to edit dashboards in IRIS BI (%DeepSee_PortalEdit)"}.%ToJSON()
    }
    quit sc
}

}
