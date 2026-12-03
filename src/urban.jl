# Urban mobility: the hourly flow and occupancy of the road sections of permanent counters, the fundamental diagram of
# traffic fitted to them, the approaches of a junction with their lanes and the signal timings of Webster's method, the
# service of a GTFS timetable route by route, and the stations of a bike-sharing system from its GBFS feed

const PARIS_COUNTERS = "https://opendata.paris.fr/api/explore/v2.1/catalog/datasets/"

"""
    road_sections(con; folder)

The road sections of the permanent counters of the Ville de Paris, each in its latest version, downloaded once into
`folder`: the table `sections` (`site`, `name`, `from_node`, `from_name`, `to_node`, `to_name`, `geom`: the line
drawn in the direction of travel, from `from_node` to `to_node`, the junctions at its ends) on the DuckDB connection
`con`. Returns the number of sections.
"""
function road_sections(con; folder::AbstractString)
	execute, _, fetch, _ = readers(con, folder)
	file = fetch(PARIS_COUNTERS * "referentiel-comptages-routiers/exports/geojson", "paris-counted-sections.geojson")  # the road sections with a permanent counter, Ville de Paris
	execute("""CREATE OR REPLACE TABLE sections AS SELECT CAST(iu_ac AS VARCHAR) AS site, replace(libelle, '_', ' ') AS name,
		CAST(iu_nd_amont AS VARCHAR) AS from_node, replace(libelle_nd_amont, '_', ' ') AS from_name, CAST(iu_nd_aval AS VARCHAR) AS to_node, replace(libelle_nd_aval, '_', ' ') AS to_name, geom
		FROM ST_Read('$(quoted(file))') QUALIFY row_number() OVER (PARTITION BY iu_ac ORDER BY coalesce(date_fin, TIMESTAMP '9999-12-31') DESC) = 1""")
	return scalar(con, "SELECT count(*) FROM sections")
end

"""
    road_hours(con, sites; days = 90, folder)

The hourly counts of the road sections `sites` (their ids, the `site` of [`road_sections`](@ref)) of the Ville de
Paris over the last `days` days (the city keeps thirteen months), downloaded once a day into `folder`: the table
`hours` (`site`, `time`, the hour's start in the local time of Paris, `flow`, the vehicles counted in the hour, and
`occupancy`, the percentage of the hour the detector was occupied) on the DuckDB connection `con`. Hours without a
count are left out. Returns the number of hours.
"""
function road_hours(con, sites; days::Integer = 90, folder::AbstractString)
	execute, _, fetch, enc = readers(con, folder)
	ids = sort(unique(string.(collect(sites))))
	isempty(ids) && throw(ArgumentError("No road sections given"))
	since = today() - Day(days)
	condition = "(" * join(["iu_ac = '$(quoted(id))'" for id in ids], " OR ") * ") AND t_1h >= date'$(since)' AND q IS NOT NULL"
	name = "paris-hours-$(string(hash(ids); base = 16))-$(days)-$(today()).csv"  # one file a day for each set of sections and period
	file = fetch(PARIS_COUNTERS * "comptages-routiers-permanents/exports/csv?select=" * enc("iu_ac, t_1h, q, k") * "&where=" * enc(condition) * "&timezone=Europe%2FParis&delimiter=%3B", name)
	execute("""CREATE OR REPLACE TABLE hours AS SELECT iu_ac AS site, CAST(left(t_1h, 19) AS TIMESTAMP) AS time, CAST(q AS DOUBLE) AS flow, CAST(k AS DOUBLE) AS occupancy
		FROM read_csv('$(quoted(file))', delim = ';', header = true, types = {'iu_ac': 'VARCHAR', 't_1h': 'VARCHAR', 'q': 'VARCHAR', 'k': 'VARCHAR'})
		WHERE TRY_CAST(q AS DOUBLE) IS NOT NULL AND TRY_CAST(k AS DOUBLE) IS NOT NULL ORDER BY site, time""")
	return scalar(con, "SELECT count(*) FROM hours")
end

"""
    counter_summary(con; days = 90, folder)

The hours counted, mean and largest flow and largest occupancy of every road section of the Ville de Paris over the
last `days` days, downloaded once a day into `folder`: the table `counted` (`site`, `hours`, `flow`, `top`,
`occupancy`) on the DuckDB connection `con`. Returns the number of sections.
"""
function counter_summary(con; days::Integer = 90, folder::AbstractString)
	execute, _, fetch, enc = readers(con, folder)
	file = fetch(PARIS_COUNTERS * "comptages-routiers-permanents/exports/csv?select=" * enc("iu_ac, count(q) AS hours, avg(q) AS flow, max(q) AS top, max(k) AS occupancy") * "&group_by=iu_ac&where=" * enc("t_1h >= date'$(today() - Day(days))' AND q IS NOT NULL") * "&delimiter=%3B", "paris-sections-$(days)-$(today()).csv")
	execute("CREATE OR REPLACE TABLE counted AS SELECT CAST(iu_ac AS VARCHAR) AS site, hours, flow, top, occupancy FROM read_csv('$(quoted(file))', delim = ';', header = true, types = {'iu_ac': 'VARCHAR'})")
	return scalar(con, "SELECT count(*) FROM counted")
end

"""
    fundamental_diagram(occupancy, flow; grid = 200)

The fundamental diagram of a road section, fitted to its counts by least squares: the flow (vehicles an hour) as a
triangle in the occupancy (percent), rising as `free` × occupancy up to the critical occupancy, where it reaches the
capacity, and falling beyond it with the slope `congested`; the critical occupancy is searched on `grid` points
between the 5th and the 99th percentiles of the occupancy. Returns `(; critical, capacity, free, congested, jam,
rmse, n, congested_share)`: `jam` the occupancy at which the falling line reaches no flow (`Inf` when it does not
fall), `rmse` the root mean square error of the fit in vehicles an hour, `n` the hours fitted and `congested_share`
the share of them beyond the critical occupancy.
"""
function fundamental_diagram(occupancy, flow; grid::Integer = 200)
	k, q = Float64.(collect(occupancy)), Float64.(collect(flow))
	keep = isfinite.(k) .& isfinite.(q) .& (k .>= 0) .& (q .>= 0)
	k, q = k[keep], q[keep]
	length(k) < 20 && error("Too few hours to fit the fundamental diagram: $(length(k))")
	best = (sse = Inf, critical = NaN, free = NaN, congested = NaN)
	for kc in range(quantile(k, 0.05), quantile(k, 0.99); length = grid)
		X = [min.(k, kc) max.(k .- kc, 0)]  # continuous at kc, through the origin
		β = X \ q
		sse = sum(abs2, q .- X * β)
		sse < best.sse && (best = (; sse, critical = kc, free = β[1], congested = β[2]))
	end
	capacity = best.free * best.critical
	jam = best.congested < 0 ? best.critical - capacity / best.congested : Inf
	return (; best.critical, capacity, best.free, best.congested, jam, rmse = sqrt(best.sse / length(k)), n = length(k), congested_share = count(>(best.critical), k) / length(k))
end

# The compass bearing, in degrees, from the point (x0, y0) to (x1, y1), longitude and latitude, in SQL
bearing_sql(x0, y0, x1, y1) = "(degrees(atan2(sin(radians($(x1) - $(x0))) * cos(radians($(y1))), cos(radians($(y0))) * sin(radians($(y1))) - sin(radians($(y0))) * cos(radians($(y1))) * cos(radians($(x1) - $(x0))))) + 360) % 360"

"""
    junction_approaches(con, node)

The road sections of the table `sections` (from [`road_sections`](@ref)) that end at the junction `node`, its
approaches: the table `approaches` (`site`, `name`, `from_name`, `bearing`, the compass direction of travel in degrees
as the section reaches the junction, `lon` and `lat` of its end there, and `geom`) on the DuckDB connection `con`.
Returns the name of the junction.
"""
function junction_approaches(con, node)
	n = quoted(string(node))
	scalar(con, "SELECT count(*) FROM sections WHERE to_node = '$(n)'") == 0 && error("No counted road section ends at the junction $(node)")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE approaches AS
		SELECT site, name, from_name, round($(bearing_sql("ST_X(p0)", "ST_Y(p0)", "ST_X(p1)", "ST_Y(p1)")), 1) AS bearing, ST_X(p1) AS lon, ST_Y(p1) AS lat, geom
		FROM (SELECT *, ST_PointN(line, CAST(ST_NPoints(line) AS INTEGER) - 1) AS p0, ST_EndPoint(line) AS p1 FROM (SELECT *, ST_LineMerge(geom) AS line FROM sections WHERE to_node = '$(n)'))
		ORDER BY bearing""")
	return scalar(con, "SELECT any_value(to_name) FROM sections WHERE to_node = '$(n)'")
end

# The lanes of one direction of a way of OpenStreetMap from its tags, `forward` along the way's drawing, less those
# kept for buses; one at least
function direction_lanes(tags, forward::Bool)
	get_int(key) = (v = tryparse(Int, strip(get(tags, key, ""))); v === nothing ? nothing : v)
	oneway = get(tags, "oneway", "no")
	side = forward ? "forward" : "backward"
	if oneway in ("yes", "1", "true", "-1")
		n = something(get_int("lanes"), 1)
		bus = something(get_int("lanes:bus"), get_int("lanes:psv"), 0)
	else
		total = get_int("lanes")
		n = something(get_int("lanes:$(side)"), total === nothing ? nothing : max(1, total ÷ 2), 1)
		bus = something(get_int("lanes:bus:$(side)"), get_int("lanes:psv:$(side)"), 0)
	end
	return max(1, n - bus)
end

"""
    approach_lanes(con; radius = 300, folder, server = "https://overpass-api.de/api/interpreter")

The lanes open to general traffic of each approach of the table `approaches` (from [`junction_approaches`](@ref)),
in its direction of travel: from the tags of the way of OpenStreetMap with a highway tag nearest the middle of the
approach (`lanes`, `lanes:forward` and `lanes:backward`, less `lanes:bus` and `lanes:psv`; half the lanes of a two-way
way that does not split them; one when none is tagged), the ways within `radius` metres of the junction read once
from the Overpass API and kept in `folder`. Adds the columns `lanes`, `osm_way` and `osm_name` to `approaches`.
Returns the number of approaches.
"""
function approach_lanes(con; radius::Real = 300, folder::AbstractString, server::AbstractString = OVERPASS)
	lon, lat = only.(values(Tables.columntable(DBInterface.execute(con, "SELECT avg(lon) AS lon, avg(lat) AS lat FROM approaches"))))
	file = joinpath(mkpath(folder), "overpass_ways_$(round(lon; digits = 5))_$(round(lat; digits = 5))_$(radius).json")
	isfile(file) || write(file, overpass("[out:json][timeout:120];\nway[\"highway\"](around:$(radius),$(lat),$(lon));\nout tags geom;", server))
	DBInterface.execute(con, """CREATE OR REPLACE TEMP TABLE osm_ways AS
		SELECT CAST(e->>'id' AS BIGINT) AS id, CAST(e->'tags' AS MAP(VARCHAR, VARCHAR)) AS tags,
			ST_MakeLine(list_transform(CAST(e->'geometry' AS STRUCT(lat DOUBLE, lon DOUBLE)[]), lambda p: ST_Point(p.lon, p.lat))) AS geom
		FROM (SELECT unnest(CAST(json_extract(content, '/elements') AS JSON[])) AS e FROM read_text('$(quoted(file))'))
		WHERE e->>'type' = 'way' AND (e->'tags'->>'highway') IN ('motorway', 'trunk', 'primary', 'secondary', 'tertiary', 'unclassified', 'residential', 'living_street', 'service', 'motorway_link', 'trunk_link', 'primary_link', 'secondary_link', 'tertiary_link')""")
	nearest = Tables.columntable(DBInterface.execute(con, """
		SELECT a.site, a.bearing, w.id, w.tags,
			$(bearing_sql("ST_X(ST_LineInterpolatePoint(w.geom, greatest(f - 0.02, 0)))", "ST_Y(ST_LineInterpolatePoint(w.geom, greatest(f - 0.02, 0)))", "ST_X(ST_LineInterpolatePoint(w.geom, least(f + 0.02, 1)))", "ST_Y(ST_LineInterpolatePoint(w.geom, least(f + 0.02, 1)))")) AS way_bearing
		FROM (SELECT a.site, a.bearing, w.id, ST_LineLocatePoint(w.geom, ST_LineInterpolatePoint(ST_LineMerge(a.geom), 0.5)) AS f
			FROM approaches a JOIN osm_ways w ON true
			QUALIFY row_number() OVER (PARTITION BY a.site ORDER BY ST_Distance(w.geom, ST_LineInterpolatePoint(ST_LineMerge(a.geom), 0.5))) = 1) a
		JOIN osm_ways w USING (id)"""))
	lanes = [direction_lanes(Dict(nearest.tags[i]), abs(mod(nearest.way_bearing[i] - nearest.bearing[i] + 180, 360) - 180) < 90) for i in eachindex(nearest.site)]
	rows = join(["('$(quoted(nearest.site[i]))', $(lanes[i]), $(nearest.id[i]), '$(quoted(get(Dict(nearest.tags[i]), "name", "")))')" for i in eachindex(nearest.site)], ", ")
	DBInterface.execute(con, "CREATE OR REPLACE TABLE approaches AS SELECT a.* EXCLUDE (lanes, osm_way, osm_name), l.lanes, l.osm_way, l.osm_name FROM (SELECT *, NULL AS lanes, NULL AS osm_way, NULL AS osm_name FROM approaches) a JOIN (VALUES $(rows)) l(site, lanes, osm_way, osm_name) USING (site) ORDER BY bearing")
	return length(lanes)
end

"""
    signal_phases(bearings; tolerance = 45)

The phases of a junction whose approaches travel in the compass directions `bearings` (degrees): approaches on the
same axis, in the same or the opposite direction within `tolerance` degrees, share a phase, as on a crossroads run in
two stages. Returns the phase of each approach, numbered from 1 in the order of the approaches.
"""
function signal_phases(bearings; tolerance::Real = 45)
	phase, p = zeros(Int, length(bearings)), 0
	axis(a, b) = min(abs(mod(b - a + 180, 360) - 180), abs(mod(b - a, 360) - 180))  # 0 on the same axis
	for i in eachindex(bearings)
		phase[i] == 0 || continue
		phase[i] = (p += 1)
		for j in i+1:lastindex(bearings)
			phase[j] == 0 && axis(bearings[i], bearings[j]) <= tolerance && (phase[j] = p)
		end
	end
	return phase
end

"""
    webster(flow, saturation, phase; lost = 4, shortest = 30, longest = 120)

The timings of a fixed-time signal by Webster's method, for approaches with `flow` and `saturation` flow (vehicles an
hour) and their `phase` (from [`signal_phases`](@ref)): the flow ratio y = flow / saturation of each approach; the
critical ratio Y, the sum over the phases of their largest y; the optimum cycle C₀ = (1.5 L + 5) / (1 − Y) seconds,
L the lost time, `lost` seconds a phase, kept between `shortest` and `longest`; the effective green of each phase,
(C − L) in proportion to its largest y; and for each approach its degree of saturation x = flow / (saturation × g / C)
and its mean delay by Webster's formula, in seconds a vehicle (`Inf` when x is 1 or more). Returns `(; cycle,
optimum, lost, critical, green, ratio, saturation_degree, delay)`, `optimum` the cycle before the limits (`Inf` when Y
is 1 or more) and `green`, `ratio`, `saturation_degree` and `delay` by approach.
"""
function webster(flow, saturation, phase; lost::Real = 4, shortest::Real = 30, longest::Real = 120)
	q, s = Float64.(collect(flow)), Float64.(collect(saturation))
	y = q ./ s
	phases = sort(unique(phase))
	largest = Dict(p => maximum(y[phase .== p]) for p in phases)
	Y = sum(values(largest))
	L = lost * length(phases)
	optimum = Y < 1 ? (1.5 * L + 5) / (1 - Y) : Inf
	C = clamp(optimum, shortest, longest)
	green = [(C - L) * largest[p] / Y for p in phase]
	x = q ./ (s .* green ./ C)
	delay = [webster_delay(C, green[i] / C, x[i], q[i] / 3600) for i in eachindex(q)]
	return (; cycle = C, optimum, lost = L, critical = Y, green, ratio = y, saturation_degree = x, delay)
end

# Webster's mean delay a vehicle, in seconds, at cycle C, green share λ, degree of saturation x and flow qs a second
webster_delay(C, λ, x, qs) = x >= 1 ? Inf : C * (1 - λ)^2 / (2 * (1 - λ * x)) + x^2 / (2 * qs * (1 - x)) - 0.65 * (C / qs^2)^(1 / 3) * x^(2 + 5λ)

"""
    gtfs_feed(con, path)

The GTFS timetable `path`, a .zip file (unpacked once into a folder beside it) or a folder of .txt files, read into
the DuckDB connection `con`: a table for each file, every column as text, as GTFS writes it; `stop_points` (the stops
with a point `geom`); `times` (`trip_id`, `stop_id`, `sequence`, `arrival` and `departure` in seconds from the start
of the service day, past 86,400 after midnight); and `service_dates` (`date`, `service_id`: the days each service
runs, from calendar.txt and calendar_dates.txt). Returns the names of the tables of the files.
"""
function gtfs_feed(con, path::AbstractString)
	feed = path
	if !isdir(path)
		feed = first(splitext(path)) * "-files"
		if !isdir(feed) || mtime(feed) < mtime(path)
			archive = ZipReader(read(path))
			mkpath(feed)
			for name in zip_names(archive)
				endswith(name, ".txt") && write(joinpath(feed, basename(name)), zip_readentry(archive, name))
			end
		end
	end
	execute(sql) = DBInterface.execute(con, sql)
	tables = String[]
	for file in sort(readdir(feed))
		endswith(file, ".txt") || continue
		push!(tables, first(splitext(file)))
		execute("CREATE OR REPLACE TABLE \"$(tables[end])\" AS SELECT * FROM read_csv('$(quoted(joinpath(feed, file)))', header = true, all_varchar = true, delim = ',', quote = '\"', escape = '\"', null_padding = true)")
	end
	all(t -> t in tables, ("stops", "routes", "trips", "stop_times")) || error("$(path) is not a GTFS feed: it needs stops.txt, routes.txt, trips.txt and stop_times.txt")
	execute("CREATE OR REPLACE MACRO gtfs_seconds(t) AS TRY_CAST(split_part(t, ':', 1) AS INTEGER) * 3600 + TRY_CAST(split_part(t, ':', 2) AS INTEGER) * 60 + TRY_CAST(split_part(t, ':', 3) AS INTEGER)")
	execute("CREATE OR REPLACE TABLE stop_points AS SELECT *, ST_Point(TRY_CAST(stop_lon AS DOUBLE), TRY_CAST(stop_lat AS DOUBLE)) AS geom FROM stops")
	execute("CREATE OR REPLACE TABLE times AS SELECT trip_id, stop_id, CAST(stop_sequence AS INTEGER) AS sequence, gtfs_seconds(arrival_time) AS arrival, gtfs_seconds(departure_time) AS departure FROM stop_times")
	calendars = String[]
	"calendar" in tables && push!(calendars, "SELECT CAST(d AS DATE) AS date, service_id FROM calendar, generate_series(strptime(start_date, '%Y%m%d'), strptime(end_date, '%Y%m%d'), INTERVAL 1 DAY) g(d) WHERE [monday, tuesday, wednesday, thursday, friday, saturday, sunday][isodow(d)] = '1'")
	"calendar_dates" in tables && push!(calendars, "SELECT CAST(strptime(date, '%Y%m%d') AS DATE) AS date, service_id FROM calendar_dates WHERE exception_type = '1'")
	isempty(calendars) && error("$(path) has neither calendar.txt nor calendar_dates.txt")
	removed = "calendar_dates" in tables ? " EXCEPT SELECT CAST(strptime(date, '%Y%m%d') AS DATE), service_id FROM calendar_dates WHERE exception_type = '2'" : ""
	execute("CREATE OR REPLACE TABLE service_dates AS SELECT * FROM ($(join(calendars, " UNION "))$(removed))")
	return tables
end

"""
    gtfs_day(con, date = "weekday")

The trips of a GTFS timetable read by [`gtfs_feed`](@ref) that run on `date`: a `Date`, `"weekday"` (the first
Tuesday, Wednesday or Thursday from today on which the timetable runs, or its first such day) or `"busiest"` (the day
with the most trips). Writes the table `day_trips` (`trip_id`, `route_id`, `direction`, `service_id`, `start` and
`finish`, the first departure and the last arrival in seconds from the start of the service day) on the DuckDB
connection `con`. Returns the date.
"""
function gtfs_day(con, date = "weekday")
	dates = Tables.columntable(DBInterface.execute(con, "SELECT s.date, count(*) AS trips FROM service_dates s JOIN trips USING (service_id) GROUP BY s.date ORDER BY s.date")).date
	isempty(dates) && error("No trip of the timetable has a service date")
	day = if date == "busiest"
		scalar(con, "SELECT s.date FROM service_dates s JOIN trips USING (service_id) GROUP BY s.date ORDER BY count(*) DESC, s.date LIMIT 1")
	elseif date == "weekday"
		midweek = filter(d -> dayofweek(d) in (2, 3, 4), dates)
		isempty(midweek) && error("The timetable runs on no Tuesday, Wednesday or Thursday: give a date")
		i = findfirst(>=(today()), midweek)
		i === nothing ? first(midweek) : midweek[i]
	else
		Date(date)
	end
	day in dates || error("The timetable runs no trip on $(day): it covers $(first(dates)) to $(last(dates))")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE day_trips AS
		SELECT t.trip_id, t.route_id, coalesce(t.direction_id, '0') AS direction, t.service_id, min(m.departure) AS start, max(m.arrival) AS finish
		FROM trips t JOIN service_dates s ON s.service_id = t.service_id AND s.date = DATE '$(day)' JOIN times m ON m.trip_id = t.trip_id
		GROUP BY ALL""")
	return day
end

"""
    route_service(con; peak = (7, 9))

The service of each route on the day of [`gtfs_day`](@ref), from the table `day_trips`: the table `service`
(`route_id`, `route`, its short or long name, `mode`, `trips`, `first` and `last`, the first departure and the last
arrival in hours from the start of the service day, `peak_trips`, the trips starting between the hours `peak`,
`headway`, the mean minutes between departures in the busier direction then, `cycle`, the minutes of a trip in each
direction at the peak, added, `vehicles`, the most trips under way at once, `vehicle_hours`) on the DuckDB connection
`con`. Returns the number of routes.
"""
function route_service(con; peak = (7, 9))
	from, to = 3600 * peak[1], 3600 * peak[2]
	modes = "CASE TRY_CAST(r.route_type AS INTEGER) WHEN 0 THEN 'Tram' WHEN 1 THEN 'Metro' WHEN 2 THEN 'Rail' WHEN 3 THEN 'Bus' WHEN 4 THEN 'Ferry' WHEN 5 THEN 'Cable tram' WHEN 6 THEN 'Aerial lift' WHEN 7 THEN 'Funicular' WHEN 11 THEN 'Trolleybus' WHEN 12 THEN 'Monorail' ELSE 'Other' END"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE service AS
		WITH peak AS (SELECT route_id, direction, count(*) AS n, avg(finish - start) AS duration FROM day_trips WHERE start >= $(from) AND start < $(to) GROUP BY ALL),
		events AS (SELECT route_id, start AS t, 1 AS change FROM day_trips UNION ALL SELECT route_id, finish AS t, -1 AS change FROM day_trips),
		running AS (SELECT route_id, sum(change) OVER (PARTITION BY route_id ORDER BY t, change ROWS UNBOUNDED PRECEDING) AS under_way FROM events)
		SELECT d.route_id, coalesce(nullif(r.route_short_name, ''), r.route_long_name) AS route, $(modes) AS mode, count(*) AS trips,
			round(min(d.start) / 3600, 2) AS first, round(max(d.finish) / 3600, 2) AS last,
			coalesce((SELECT sum(n) FROM peak p WHERE p.route_id = d.route_id), 0) AS peak_trips,
			round($(to - from) / 60 / (SELECT max(n) FROM peak p WHERE p.route_id = d.route_id), 1) AS headway,
			round((SELECT sum(duration) FROM peak p WHERE p.route_id = d.route_id) / 60 * CASE WHEN (SELECT count(*) FROM peak p WHERE p.route_id = d.route_id) = 1 THEN 2 ELSE 1 END, 1) AS cycle,
			(SELECT max(under_way) FROM running u WHERE u.route_id = d.route_id) AS vehicles,
			round(sum(d.finish - d.start) / 3600, 1) AS vehicle_hours
		FROM day_trips d JOIN routes r USING (route_id) GROUP BY d.route_id, r.route_short_name, r.route_long_name, r.route_type ORDER BY trips DESC""")
	return scalar(con, "SELECT count(*) FROM service")
end

"""
    gbfs_stations(con, url; folder)

The stations of a bike-sharing system now, from its GBFS feed `url` (the address of its gbfs.json, of version 1, 2
or 3): the table `stations` (`station`, `name`, `lon`, `lat`, `capacity`, `bikes`, `ebikes` where the feed counts
them, `docks`, `is_renting`, `is_returning`, `reported`, in UTC) on the DuckDB connection `con`, from its
station_information and station_status, downloaded into `folder` at each call. Returns `(; feed, updated, n)`: the
address of the status, its latest report, in UTC, and the number of stations.
"""
function gbfs_stations(con, url::AbstractString; folder::AbstractString)
	mkpath(folder)
	stamp = Dates.format(now(), "yyyymmdd-HHMMSS")
	get_file(u, name) = (path = joinpath(folder, "gbfs-$(name)-$(stamp).json"); Downloads.download(u, path; headers = [AGENT]); path)
	execute(sql) = DBInterface.execute(con, sql)
	index = get_file(url, "index")
	feeds = Tables.columntable(execute("""SELECT f->>'name' AS name, f->>'url' AS url FROM (SELECT unnest(CAST(coalesce(j->'data'->'feeds', j->'data'->(json_keys(j->'data')[1])->'feeds') AS JSON[])) AS f FROM (SELECT CAST(content AS JSON) AS j FROM read_text('$(quoted(index))')))"""))
	address(name) = (i = findfirst(==(name), feeds.name); i === nothing ? error("The GBFS feed $(url) has no $(name)") : feeds.url[i])
	info, status = get_file(address("station_information"), "information"), get_file(address("station_status"), "status")
	stations(file) = "(SELECT unnest(CAST(CAST(content AS JSON)->'data'->'stations' AS JSON[])) AS s FROM read_text('$(quoted(file))'))"
	yes(v) = "coalesce(CAST(s->>'$(v)' AS VARCHAR) IN ('1', 'true'), true)"
	execute("""CREATE OR REPLACE TABLE stations AS
		SELECT i.station, i.name, i.lon, i.lat, i.capacity, s.bikes, s.ebikes, s.docks, s.is_renting, s.is_returning, s.reported
		FROM (SELECT s->>'station_id' AS station, CASE WHEN json_type(s->'name') = 'ARRAY' THEN s->'name'->0->>'text' ELSE s->>'name' END AS name,
				CAST(s->>'lon' AS DOUBLE) AS lon, CAST(s->>'lat' AS DOUBLE) AS lat, TRY_CAST(s->>'capacity' AS INTEGER) AS capacity FROM $(stations(info))) i
		JOIN (SELECT s->>'station_id' AS station, TRY_CAST(coalesce(s->>'num_bikes_available', s->>'num_vehicles_available') AS INTEGER) AS bikes,
				TRY_CAST(regexp_extract(CAST(s->'num_bikes_available_types' AS VARCHAR), '"ebike"\\s*:\\s*(\\d+)', 1) AS INTEGER) AS ebikes,
				TRY_CAST(s->>'num_docks_available' AS INTEGER) AS docks, $(yes("is_renting")) AS is_renting, $(yes("is_returning")) AS is_returning,
				coalesce(to_timestamp(TRY_CAST(s->>'last_reported' AS BIGINT)), TRY_CAST(s->>'last_reported' AS TIMESTAMPTZ)) AS reported
			FROM $(stations(status))) s USING (station)""")
	updated = scalar(con, "SELECT max(reported) FROM stations")
	return (; feed = address("station_status"), updated, n = scalar(con, "SELECT count(*) FROM stations"))
end
