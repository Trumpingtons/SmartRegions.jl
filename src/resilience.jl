# Urban climate and environmental resilience: the hourly weather of Météo-France's stations, the flow and rainfall of
# the Environment Agency's gauges with storm events, their quickflow and curve numbers, baseflow and flashiness, the
# river levels and flood warnings of England now, the sanitary checks of drinking water in France from Hub'Eau, and the
# hourly air quality of the stations of a European city from the European Environment Agency

const METEOFRANCE = "https://www.data.gouv.fr/api/1/datasets/donnees-climatologiques-de-base-horaires/"
const HYDROLOGY = "https://environment.data.gov.uk/hydrology"
const FLOODMONITORING = "https://environment.data.gov.uk/flood-monitoring"
const HUBEAU = "https://hubeau.eaufrance.fr/api/v1/qualite_eau_potable/resultats_dis.csv"
const EEA_AIRQUALITY = "https://eeadmz1-downloads-api-appservice.azurewebsites.net"
const EEA_POLLUTANTS = Dict(1 => "SO2", 5 => "PM10", 7 => "O3", 8 => "NO2", 10 => "CO", 6001 => "PM2.5")

"""
    meteofrance_hourly(con, departments, year; folder)

The hourly observations of the weather stations of Météo-France in the French `departments` (a number or code such as
`75` or `"2A"`, or a vector of them) through `year`, from its basic hourly climatological data on meteo.data.gouv.fr:
the file of each department and decade is downloaded once into `folder`, and that of the current years once a day.
Writes the table `weather` (`station`, the number of the station, `name`, `lat`, `lon`, `altitude`, `time`, the end of
the hour in UTC, `temperature`, under shelter in °C, `wind`, the mean speed over 10 minutes at 10 m in m/s, `cloud`,
the total cloud cover in oktas, `rain`, in mm in the hour, `sunshine`, in minutes in the hour, and `humidity`, in
percent; missing when the station does not measure it) on the DuckDB connection `con`. Returns the number of rows.
"""
function meteofrance_hourly(con, departments, year::Integer; folder::AbstractString)
	mkpath(folder)
	codes = [lpad(string(d), 2, '0') for d in (departments isa AbstractString || departments isa Integer ? [departments] : collect(departments))]
	index = cached(METEOFRANCE, joinpath(folder, "meteofrance-hourly-$(today()).json"))  # the list of files, read once a day
	foreach(f -> startswith(f, "meteofrance-hourly-") && joinpath(folder, f) != index && rm(joinpath(folder, f)), readdir(folder))
	urls = Tables.columntable(DBInterface.execute(con, "SELECT r->>'url' AS url FROM (SELECT unnest(CAST(CAST(content AS JSON)->'resources' AS JSON[])) AS r FROM read_text('$(quoted(index))'))")).url
	files = String[]
	for d in codes
		k = findfirst(urls) do u
			m = match(Regex("/H_$(d)_(?<kind>latest-|previous-)?(?<from>\\d{4})-(?<to>\\d{4})\\.csv\\.gz\$"), u)
			m !== nothing && parse(Int, m["from"]) <= year <= parse(Int, m["to"])
		end
		k === nothing && error("Météo-France has no hourly file of department $(d) for $(year)")
		name = basename(urls[k])
		if startswith(name, "H_$(d)_latest-")  # the file of the current years, which grows each day
			foreach(f -> startswith(f, "H_$(d)_latest-") && rm(joinpath(folder, f)), filter(f -> !endswith(f, "-$(today()).csv.gz"), readdir(folder)))
			name = replace(name, ".csv.gz" => "-$(today()).csv.gz")
		end
		push!(files, cached(urls[k], joinpath(folder, name)))
	end
	number(x) = "TRY_CAST($(x) AS DOUBLE)"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE weather AS
		SELECT NUM_POSTE AS station, NOM_USUEL AS name, $(number("LAT")) AS lat, $(number("LON")) AS lon, $(number("ALTI")) AS altitude,
			strptime(AAAAMMJJHH, '%Y%m%d%H') AS time, $(number("T")) AS temperature, $(number("FF")) AS wind, TRY_CAST(N AS INTEGER) AS cloud,
			$(number("RR1")) AS rain, $(number("INS")) AS sunshine, $(number("U")) AS humidity
		FROM read_csv($(sqllist(files)), delim = ';', all_varchar = true)
		WHERE substr(AAAAMMJJHH, 1, 4) = '$(year)' ORDER BY station, time""")
	n = scalar(con, "SELECT count(*) FROM weather")
	n == 0 && error("No hourly observations of department $(join(codes, ", ")) in $(year)")
	return n
end

"""
    hydrology_stations(con, lon, lat; dist = 10, observed = "waterFlow")

The gauging stations of the Environment Agency's Hydrology API within `dist` km of the point `lon`, `lat` in England
that measure `observed` (`"waterFlow"`, `"waterLevel"` or `"rainfall"`): the table `gauges` (`station`, its id,
`label`, `river`, `area`, the catchment area in km², `lat`, `lon`, `opened`, `closed`) on the DuckDB connection `con`.
Returns the number of stations.
"""
function hydrology_stations(con, lon::Real, lat::Real; dist::Real = 10, observed::AbstractString = "waterFlow")
	file = fetched("$(HYDROLOGY)/id/stations.json?observedProperty=$(observed)&lat=$(lat)&long=$(lon)&dist=$(dist)&_limit=500")
	first_text(f) = "CASE json_type(x->'$(f)') WHEN 'ARRAY' THEN x->'$(f)'->>0 ELSE x->>'$(f)' END"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE gauges AS
		SELECT x->>'notation' AS station, $(first_text("label")) AS label, $(first_text("riverName")) AS river, TRY_CAST(x->>'catchmentArea' AS DOUBLE) AS area,
			TRY_CAST(x->>'lat' AS DOUBLE) AS lat, TRY_CAST(x->>'long' AS DOUBLE) AS lon, TRY_CAST(x->>'dateOpened' AS DATE) AS opened, TRY_CAST(x->>'dateClosed' AS DATE) AS closed
		FROM $(jsonrows([file], "\$.items")) ORDER BY label""")
	rm(file)
	return scalar(con, "SELECT count(*) FROM gauges")
end

# The measures of the Hydrology API: the flow every 15 minutes, the rainfall of each 15 minutes, the mean flow of a day
const HYDROLOGY_MEASURES = Dict("flow" => "-flow-i-900-m3s-qualified", "rainfall" => "-rainfall-t-900-mm-qualified", "daily_flow" => "-flow-m-86400-m3s-qualified")

"""
    hydrology_readings(con, stations, measure; from, to, folder)

The readings of `measure` at the gauging `stations` of the Environment Agency (an id or a vector of ids, as
[`hydrology_stations`](@ref) gives them) from the date `from` to the day before `to`: `"flow"`, the flow every 15
minutes in m³/s, `"rainfall"`, the rain of each 15 minutes in mm, or `"daily_flow"`, the mean flow of each day in m³/s.
The readings of each station and year are downloaded once into `folder` (those of the current year once a day).
Writes the table named `measure` (`station`, `time`, in UTC, the end of the 15 minutes or the day, `value`, and
`quality`, the Environment Agency's grade of the reading: Good, Estimated, Suspect, Unchecked or Missing) on the
DuckDB connection `con`. Returns the number of readings.
"""
function hydrology_readings(con, stations, measure::AbstractString; from::Date, to::Date, folder::AbstractString)
	haskey(HYDROLOGY_MEASURES, measure) || throw(ArgumentError("No measure $(measure): $(join(sort(collect(keys(HYDROLOGY_MEASURES))), ", "))"))
	ids = stations isa AbstractString ? [String(stations)] : String.(collect(stations))
	mkpath(folder)
	files = String[]
	for id in ids, y in year(from):year(to - Day(1))
		current = y == year(today())
		name = "hydrology-$(id)-$(measure)-$(y)$(current ? "-$(today())" : "").csv"
		current && foreach(f -> startswith(f, "hydrology-$(id)-$(measure)-$(y)-") && f != name && rm(joinpath(folder, f)), readdir(folder))
		push!(files, cached("$(HYDROLOGY)/id/measures/$(id)$(HYDROLOGY_MEASURES[measure])/readings.csv?mineq-date=$(y)-01-01&max-date=$(y + 1)-01-01&_limit=2000000", joinpath(folder, name)))
	end
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(measure) AS
		SELECT regexp_extract(measure, '/measures/([^/]+?)-(flow|rainfall)-', 1) AS station, CAST(dateTime AS TIMESTAMP) AS time, TRY_CAST(value AS DOUBLE) AS value, quality
		FROM read_csv($(sqllist(files)), all_varchar = true, union_by_name = true)
		WHERE CAST(dateTime AS TIMESTAMP) >= '$(from)' AND CAST(dateTime AS TIMESTAMP) < '$(to)' ORDER BY station, time""")
	return scalar(con, "SELECT count(*) FROM $(measure)")
end

"""
    storm_events(time, rain; dry = 6, least = 5)

The storms in a series of rainfall, `rain` in mm in each interval ending at `time`: the runs of rain separated by at
least `dry` hours without rain, with at least `least` mm. Returns `(; start, stop, depth, peak, peak_time, centroid)`:
the start of the first interval with rain and the end of the last, the depth in mm, the largest intensity in mm an
hour, the end of the first interval with that intensity, and the time of the centroid of the rain.
"""
function storm_events(time, rain; dry::Real = 6, least::Real = 5)
	t, r = collect(time), [ismissing(x) ? 0.0 : Float64(x) for x in rain]
	order = sortperm(t)
	t, r = t[order], r[order]
	step = length(t) > 1 ? minimum(diff(t)) : Minute(15)
	out = (start = DateTime[], stop = DateTime[], depth = Float64[], peak = Float64[], peak_time = DateTime[], centroid = DateTime[])
	wet = findall(>(0), r)
	isempty(wet) && return out
	runs = [[wet[1]]]
	for k in wet[2:end]
		t[k] - t[last(runs[end])] >= Millisecond(round(Int, dry * 3_600_000)) + step ? push!(runs, [k]) : push!(runs[end], k)  # at least dry hours of intervals without rain between
	end
	hours = Dates.value(step) / 3_600_000
	for run in runs
		k = first(run):last(run)
		depth = sum(r[k])
		depth < least && continue
		centre = sum(r[i] * Dates.value(t[i] - t[first(k)]) for i in k) / depth
		push!(out.start, t[first(k)] - step); push!(out.stop, t[last(k)]); push!(out.depth, depth)
		push!(out.peak, maximum(r[k]) / hours); push!(out.peak_time, t[k[argmax(r[k])]])
		push!(out.centroid, t[first(k)] + Millisecond(round(Int, centre)))
	end
	return out
end

"""
    event_quickflow(time, flow, start, stop; area, slope = 0.0005466, after = 48)

The quickflow of a storm from `start` to `stop` in a series of `flow` in m³/s at `time`, separated from the flow
beneath it by Hewlett and Hibbert's line: from the flow at the start of the storm, rising by `slope` m³/s a km² of the
catchment `area` an hour (0.05 cubic feet a second a square mile an hour), until the flow falls back to it, at most
`after` hours after the end of the storm. Returns `(; depth, volume, peak, time_of_peak, end_of_event)`: the quickflow
as a depth in mm over the catchment and as a volume in m³, and the largest flow and its time; `depth` is `NaN` when the
flow at the start is missing.
"""
function event_quickflow(time, flow, start::DateTime, stop::DateTime; area::Real, slope::Real = 0.0005466, after::Real = 48)
	t, q = collect(time), collect(flow)
	k0 = searchsortedfirst(t, start)
	(k0 > length(t) || ismissing(q[k0]) || t[k0] - start > Hour(1)) && return (; depth = NaN, volume = NaN, peak = NaN, time_of_peak = start, end_of_event = start)
	q0, t0 = Float64(q[k0]), t[k0]
	line(x) = q0 + slope * area * Dates.value(x - t0) / 3_600_000
	limit = stop + Millisecond(round(Int, after * 3_600_000))
	volume, peak, tpeak, k, finish = 0.0, q0, t0, k0, t0
	while k < length(t) && t[k+1] <= limit
		k += 1
		ismissing(q[k]) && continue
		x = Float64(q[k])
		x > peak && ((peak, tpeak) = (x, t[k]))
		above = x - line(t[k])
		finish = t[k]
		if above <= 0 && t[k] > stop
			break
		end
		volume += max(above, 0) * Dates.value(t[k] - t[k-1]) / 1000
	end
	return (; depth = volume / (area * 1000), volume, peak, time_of_peak = tpeak, end_of_event = finish)
end

"""
    curve_number(rain, runoff)

The curve number of the Soil Conservation Service's runoff equation that gives the `runoff` depth in mm of a storm of
`rain` mm, with the initial abstraction 0.2 of the potential retention, as Hawkins solved the equation for it:
the potential retention S = 5(P + 2Q − √(4Q² + 5PQ)), in mm, and the curve number 25400 / (254 + S). `NaN` unless
0 < runoff < rain.
"""
curve_number(rain::Real, runoff::Real) = 0 < runoff < rain ? 25400 / (254 + 5 * (rain + 2runoff - sqrt(4runoff^2 + 5rain * runoff))) : NaN

"""
    curve_runoff(rain, cn)

The runoff depth in mm of a storm of `rain` mm by the Soil Conservation Service's runoff equation with the curve
number `cn`: Q = (P − 0.2S)² / (P + 0.8S) when P exceeds 0.2S, and 0 otherwise, with S = 25400 / CN − 254 mm.
"""
function curve_runoff(rain::Real, cn::Real)
	s = 25400 / cn - 254
	return rain > 0.2s ? (rain - 0.2s)^2 / (rain + 0.8s) : 0.0
end

"""
    baseflow_index(flow; alpha = 0.925, passes = 3)

The baseflow of a series of daily mean `flow` by the digital filter of Lyne and Hollick as Nathan and McMahon applied
it: the quickflow f(k) = α f(k−1) + (1 + α)/2 (q(k) − q(k−1)), kept between 0 and the flow, and the baseflow the flow
less the quickflow, filtered forwards, backwards and forwards again for three passes. Returns `(; baseflow, index)`,
the baseflow of each day and the baseflow index, the baseflow as a share of the flow.
"""
function baseflow_index(flow; alpha::Real = 0.925, passes::Integer = 3)
	q = Float64.(collect(skipmissing(flow)))
	length(q) < 2 && error("Too few daily flows")
	b = copy(q)
	for p in 1:passes
		x = isodd(p) ? b : reverse(b)
		f, out = 0.0, similar(x)
		out[1] = x[1]
		for k in 2:length(x)
			f = clamp(alpha * f + (1 + alpha) / 2 * (x[k] - x[k-1]), 0, x[k])
			out[k] = x[k] - f
		end
		b = isodd(p) ? out : reverse(out)
	end
	return (; baseflow = b, index = sum(b) / sum(q))
end

"""
    flashiness(flow)

The Richards-Baker flashiness index of a series of daily mean `flow`: the sum of the absolute changes from day to day
divided by the sum of the flows.
"""
function flashiness(flow)
	q = Float64.(collect(skipmissing(flow)))
	return sum(abs, diff(q)) / sum(q[2:end])
end

"""
    river_levels(con, lon, lat; dist = 10)

The river levels now at the monitoring stations of the Environment Agency within `dist` km of the point `lon`, `lat`
in England, from its real-time flood-monitoring API: the table `levels` (`station`, its reference, `label`, `river`,
`town`, `lat`, `lon`, `qualifier`, Stage or Downstream Stage, `unit`, the datum of the level, `time`, in UTC, `level`,
the latest reading, in m, and, from the station's scale of that stage, `typical_low` and `typical_high`, the levels
exceeded 95% and 5% of the time on record, `highest_recent`, the highest in recent years (typically the last five), and `highest_recent_time`, and `max_on_record` and `max_time`) on the DuckDB
connection `con`, a row for each level with a reading now and a scale. Returns the number of rows.
"""
function river_levels(con, lon::Real, lat::Real; dist::Real = 10)
	stations = fetched("$(FLOODMONITORING)/id/stations?lat=$(lat)&long=$(lon)&dist=$(dist)&parameter=level&_view=full")
	latest = fetched("$(FLOODMONITORING)/data/readings.csv?latest&parameter=level")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE levels AS
		WITH s AS (SELECT x, m, CASE WHEN m->>'qualifier' = 'Downstream Stage' THEN x->'downstageScale' ELSE x->'stageScale' END AS sc
			FROM (SELECT x, unnest(CAST(coalesce(x->'measures', '[]') AS JSON[])) AS m FROM $(jsonrows([stations], "\$.items"))))
		SELECT x->>'stationReference' AS station, x->>'label' AS label, x->>'riverName' AS river, x->>'town' AS town,
			TRY_CAST(x->>'lat' AS DOUBLE) AS lat, TRY_CAST(x->>'long' AS DOUBLE) AS lon, m->>'qualifier' AS qualifier, m->>'unitName' AS unit,
			CAST(r.dateTime AS TIMESTAMP) AS time, TRY_CAST(r.value AS DOUBLE) AS level,
			TRY_CAST(sc->>'typicalRangeLow' AS DOUBLE) AS typical_low, TRY_CAST(sc->>'typicalRangeHigh' AS DOUBLE) AS typical_high,
			TRY_CAST(sc->'highestRecent'->>'value' AS DOUBLE) AS highest_recent, TRY_CAST(left(sc->'highestRecent'->>'dateTime', 19) AS TIMESTAMP) AS highest_recent_time,
			TRY_CAST(sc->'maxOnRecord'->>'value' AS DOUBLE) AS max_on_record, TRY_CAST(left(sc->'maxOnRecord'->>'dateTime', 19) AS TIMESTAMP) AS max_time
		FROM s JOIN read_csv('$(quoted(latest))', all_varchar = true) r ON r.measure = m->>'@id'
		WHERE m->>'parameter' = 'level' AND json_type(sc) = 'OBJECT' ORDER BY river, label, qualifier""")
	rm(stations); rm(latest)
	return scalar(con, "SELECT count(*) FROM levels")
end

"""
    level_history(con, station; days = 28)

The readings of the river level at the station `station` of the Environment Agency's flood-monitoring API (its
reference, as [`river_levels`](@ref) gives it) over the last `days` days, at most 28: the table `history` (`qualifier`,
`time`, in UTC, `level`, in m) on the DuckDB connection `con`. Returns the number of readings.
"""
function level_history(con, station::AbstractString; days::Integer = 28)
	since = Dates.format(now(UTC) - Day(min(days, 28)), "yyyy-mm-ddTHH:MM:SSZ")
	file = fetched("$(FLOODMONITORING)/id/stations/$(station)/readings.csv?parameter=level&since=$(since)&_sorted&_limit=10000")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE history AS
		SELECT CASE WHEN contains(measure, 'downstage') THEN 'Downstream Stage' WHEN contains(measure, '-stage-') THEN 'Stage' ELSE regexp_extract(measure, '-level-([a-z]+)-', 1) END AS qualifier,
			CAST(dateTime AS TIMESTAMP) AS time, TRY_CAST(value AS DOUBLE) AS level
		FROM read_csv('$(quoted(file))', all_varchar = true) ORDER BY qualifier, time""")
	rm(file)
	return scalar(con, "SELECT count(*) FROM history")
end

"""
    flood_warnings(con, lon, lat; dist = 30)

The flood alerts and warnings in force now within `dist` km of the point `lon`, `lat` in England, from the Environment
Agency's flood-monitoring API: the table `floods` (`area`, the flood area, `county`, `river`, the river or sea,
`severity`, `level`, 1 for a severe flood warning, 2 a flood warning, 3 a flood alert and 4 a warning no longer in
force, `raised`, in UTC, and `message`) on the DuckDB connection `con`. Returns the number of alerts and warnings.
"""
function flood_warnings(con, lon::Real, lat::Real; dist::Real = 30)
	file = fetched("$(FLOODMONITORING)/id/floods?lat=$(lat)&long=$(lon)&dist=$(dist)")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE floods AS
		SELECT x->>'description' AS area, x->'floodArea'->>'county' AS county, x->'floodArea'->>'riverOrSea' AS river, x->>'severity' AS severity,
			TRY_CAST(x->>'severityLevel' AS INTEGER) AS level, TRY_CAST(left(x->>'timeRaised', 19) AS TIMESTAMP) AS raised, x->>'message' AS message
		FROM $(jsonrows([file], "\$.items")) ORDER BY level, area""")
	rm(file)
	return scalar(con, "SELECT count(*) FROM floods")
end

"""
    drinking_water(con, commune, year; folder)

The results of the sanitary checks of the drinking water distributed in the French `commune` (its INSEE code, such as
`"33063"` for Bordeaux) in `year`, from Hub'Eau's API of drinking water quality, downloaded once into `folder` (those of
the current year once a day): the table `water` (`sample`, `time`, `parameter`, `code`, the code of the parameter,
`value`, `text`, the result as written, `unit`, `limit` and `reference`, the quality limit and reference of the
parameter, as written, `network`, `distributor`, `conclusion`, the conclusion on the sample, and `bacteria`,
`chemistry`, `bacteria_reference` and `chemistry_reference`, C when the sample complies with the quality limits or references
of the bacteriological or physico-chemical parameters, N when it does not, D when it complies under an exemption, and
S when no parameter of that kind was measured) on the DuckDB connection `con`. Returns the number of results.
"""
function drinking_water(con, commune::AbstractString, year::Integer; folder::AbstractString)
	mkpath(folder)
	files = String[]
	for m in 1:12
		Date(year, m) > today() && break
		current = year == Dates.year(today()) && m >= month(today()) - 1
		name = "hubeau-$(commune)-$(year)-$(lpad(m, 2, '0'))$(current ? "-$(today())" : "").csv"
		current && foreach(f -> startswith(f, "hubeau-$(commune)-$(year)-$(lpad(m, 2, '0'))-") && f != name && rm(joinpath(folder, f)), readdir(folder))
		last_day = Date(year, m) + Month(1) - Day(1)
		push!(files, cached("$(HUBEAU)?code_commune=$(commune)&date_min_prelevement=$(Date(year, m))&date_max_prelevement=$(last_day)T23:59:59Z&size=20000", joinpath(folder, name)))
	end
	readable = filter(f -> filesize(f) > 0 && countlines(f) > 1, files)
	isempty(readable) && error("Hub'Eau has no results of drinking water for the commune $(commune) in $(year)")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE water AS
		SELECT code_prelevement AS sample, CAST(left(date_prelevement, 19) AS TIMESTAMP) AS time, libelle_parametre AS parameter, code_parametre AS code,
			TRY_CAST(resultat_numerique AS DOUBLE) AS value, resultat_alphanumerique AS text, libelle_unite AS unit,
			limite_qualite_parametre AS "limit", reference_qualite_parametre AS reference, nom_reseau AS network, nom_distributeur AS distributor,
			conclusion_conformite_prelevement AS conclusion, conformite_limites_bact_prelevement AS bacteria, conformite_limites_pc_prelevement AS chemistry,
			conformite_references_bact_prelevement AS bacteria_reference, conformite_references_pc_prelevement AS chemistry_reference
		FROM read_csv($(sqllist(readable)), delim = ';', all_varchar = true, union_by_name = true) ORDER BY time, sample, parameter""")
	return scalar(con, "SELECT count(*) FROM water")
end

"""
    eea_cities(con, countries)

The cities of the `countries` (two-letter codes, such as `"FR"`, or a vector of them) for which the European
Environment Agency's Air Quality Download Service has measurements: the table `cities` (`country`, `city`) on the
DuckDB connection `con`. Returns the number of cities.
"""
function eea_cities(con, countries)
	codes = countries isa AbstractString ? [String(countries)] : String.(collect(countries))
	file = posted("$(EEA_AIRQUALITY)/City", "[" * join(["\"$(c)\"" for c in codes], ",") * "]", tempname())
	DBInterface.execute(con, "CREATE OR REPLACE TABLE cities AS SELECT x->>'countryCode' AS country, x->>'cityName' AS city FROM $(jsonrows([file], "\$")) ORDER BY country, city")
	rm(file)
	return scalar(con, "SELECT count(*) FROM cities")
end

"""
    eea_airquality(con, country, city, year; pollutants = ["NO2", "PM10", "PM2.5", "O3"], folder)

The hourly concentrations of `pollutants` measured at the sampling points of the monitoring stations of `city` in
`country` (as [`eea_cities`](@ref) names them) in `year`, from the European Environment Agency's Air Quality Download
Service: the verified data (E1a) for the years they cover, the up-to-date, unverified data (E2a) otherwise, downloaded
once into `folder` (the year in progress once a day). Writes the table `air` (`point`, the sampling point,
`pollutant`, `start` and `stop`, the hour as the files give it, `value`, `unit`, `validity`, the EEA's flag of
validity, negative for a value not valid, and `verification`, its flag of verification, 1 for verified data) on the
DuckDB connection `con`. Returns the number of hours.
"""
function eea_airquality(con, country::AbstractString, city::AbstractString, year::Integer; pollutants = ["NO2", "PM10", "PM2.5", "O3"], folder::AbstractString)
	mkpath(folder)
	place = replace(lowercase(city), r"[^a-z0-9]+" => "-")
	current = year >= Dates.year(today())
	tag = "eea-$(lowercase(country))-$(place)-$(year)-$(join(sort(lowercase.(replace.(pollutants, "." => ""))), "-"))"
	current && foreach(f -> startswith(f, tag * "-") && !startswith(f, "$(tag)-$(today())") && rm(joinpath(folder, f); recursive = true), readdir(folder))
	tag *= current ? "-$(today())" : ""
	unpacked = joinpath(folder, tag)
	if !isdir(unpacked)
		files = String[]
		for dataset in (2, 1)  # the verified data first, then the up-to-date
			body = "{\"countries\":[\"$(country)\"],\"cities\":[\"$(city)\"],\"pollutants\":[$(join(["\"$(p)\"" for p in pollutants], ","))],\"dataset\":$(dataset),\"source\":\"Api\"," *
				"\"dateTimeStart\":\"$(year)-01-01T00:00:00Z\",\"dateTimeEnd\":\"$(year + 1)-01-01T00:00:00Z\",\"aggregationType\":\"hour\"}"
			zip = posted("$(EEA_AIRQUALITY)/ParquetFile", body, tempname() * ".zip")
			archive = ZipArchives.ZipReader(read(zip))
			names = filter(n -> endswith(n, ".parquet"), ZipArchives.zip_names(archive))
			mkpath(unpacked * ".part")
			for n in names
				path = joinpath(unpacked * ".part", replace(n, "/" => "-"))
				write(path, ZipArchives.zip_readentry(archive, n))
				push!(files, path)
			end
			rm(zip)
			isempty(names) || break
		end
		isempty(files) && (rm(unpacked * ".part"; force = true, recursive = true); error("The EEA has no hourly $(join(pollutants, ", ")) for $(city), $(country) in $(year)"))
		mv(unpacked * ".part", unpacked)
	end
	files = joinpath.(unpacked, filter(f -> endswith(f, ".parquet"), readdir(unpacked)))
	names = join(["WHEN $(k) THEN '$(v)'" for (k, v) in EEA_POLLUTANTS], " ")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE air AS
		SELECT regexp_replace(Samplingpoint, '^[A-Z]{2}/', '') AS point, CASE Pollutant $(names) ELSE CAST(Pollutant AS VARCHAR) END AS pollutant,
			Start AS start, "End" AS stop, CAST(Value AS DOUBLE) AS value, Unit AS unit, Validity AS validity, Verification AS verification
		FROM read_parquet($(sqllist(files)), union_by_name = true) WHERE AggType = 'hour' AND year(Start) = $(year) ORDER BY point, start""")
	return scalar(con, "SELECT count(*) FROM air")
end

# A file the answer of a POST of the JSON `body` to `url` is written to, at `path`; tried five times, waiting longer each
# time, unless the server refuses the request (an HTTP status of 400 to 499 other than 429)
function posted(url, body, path)
	for k in 0:4
		try
			open(path, "w") do io
				r = Downloads.request(url; method = "POST", headers = [AGENT, "Content-Type" => "application/json"], input = IOBuffer(body), output = io)
				r isa Downloads.Response && r.status >= 400 && error("$(url) answered HTTP $(r.status)")
			end
			return path
		catch e
			status = e isa Downloads.RequestError ? e.response.status : 0
			(k == 4 || 400 <= status < 500 && status != 429) && (rm(path; force = true); rethrow())
			@info "The request to $(url) failed: trying again in $(5 * 2^k) s"
			sleep(5 * 2^k)
		end
	end
end

# A file downloaded to a temporary path, for data that change each time they are asked for; the caller removes it
function fetched(url)
	path = tempname()
	cached(url, path)
	return path
end
