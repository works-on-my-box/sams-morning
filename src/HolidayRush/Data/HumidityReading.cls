/// Hourly relative humidity at a SCO location, observed or forecast, from a weather source.
Class HolidayRush.Data.HumidityReading Extends %Persistent
{

/// SCO location uid, e.g. LOC-WARE-001
Property locationId As %String(MAXLEN = 64) [ Required ];

/// Hour of the reading, local time of the location
Property readingTime As %TimeStamp [ Required ];

/// Relative humidity at 2 m, percent
Property relativeHumidity As %Integer;

/// "observed" (hour already passed when fetched) or "forecast"
Property kind As %String(VALUELIST = ",observed,forecast");

/// Where the value came from, e.g. "open-meteo" or "sample"
Property source As %String(MAXLEN = 32);

Index LocationTime On (locationId, readingTime) [ Unique ];

}
