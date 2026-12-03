# Rural access and connectivity: the distance from the cells of a GHSL grid to roads, stops and services, the urban
# clusters of the Degree of Urbanisation, travel times to the nearest service, the departures of the stops of a GTFS
# timetable, France's fixed broadband by commune and mobile sites from ARCEP, and Ookla's measured speeds

const ARCEP_FIXED = "https://data.arcep.fr/fixe/maconnexioninternet/statistiques"
const ARCEP_SITES = "https://data.arcep.fr/mobile/sites/last"
const OOKLA = "https://ookla-open-data.s3.amazonaws.com"
const EARTH_RADIUS = 6_371_008.8  # the mean radius of the Earth, in metres

"""
    inverse_mollweide(x, y)

The longitude and latitude, in degrees, of the point `x`, `y` of World Mollweide (ESRI:54009), the projection of the
grids of the Global Human Settlement Layer, on a sphere of radius 6,378,137 m: with θ = asin(y / (√2 R)), the
longitude is π x / (2√2 R cos θ) and the latitude asin((2θ + sin 2θ) / π), the inverse of [`mollweide`](@ref).
"""
function inverse_mollweide(x::Real, y::Real)
	θ = asin(clamp(y / (MOLLWEIDE_RADIUS * √2), -1, 1))
	return (rad2deg(π * x / (2√2 * MOLLWEIDE_RADIUS * cos(θ))), rad2deg(asin(clamp((2θ + sin(2θ)) / π, -1, 1))))
end

"""
    ghsl_square(product, year, lon, lat; radius = 15000, folder)

The cells of 100 m of a grid of the Global Human Settlement Layer (as `ghsl_grid`: `"BUILT_S"` or `"POP"`, an epoch
from 1975 to 2030) whose centre lies on the ground within the box of [`around`](@ref)`(lon, lat, radius)`, the others
reading zero. `ghsl_grid` cuts a square of World Mollweide, whose grid is sheared far from the meridian of Greenwich,
so that its square is not a square on the ground there; this reads a window of it wide enough to hold the box. Returns
`(; values, x, y)`, as `ghsl_grid`. Needs ArchGDAL.jl loaded.
"""
function ghsl_square(product::AbstractString, year::Integer, lon::Real, lat::Real; radius::Real = 15000, folder::AbstractString)
	west, south, east, north = around(lon, lat, radius)
	cx, cy = mollweide(lon, lat)
	steps = range(0, 1; length = 41)
	edge = [[(west + t * (east - west), b) for t in steps for b in (south, north)]; [(l, south + t * (north - south)) for t in steps for l in (west, east)]]
	reach = maximum(max(abs(x - cx), abs(y - cy)) for (x, y) in (mollweide(l, b) for (l, b) in edge))
	grid = ghsl_grid(product, year, lon, lat; radius = reach + 200, folder)
	values = copy(grid.values)
	for i in eachindex(grid.y), j in eachindex(grid.x)
		l, b = inverse_mollweide(grid.x[j], grid.y[i])
		(west <= l <= east && south <= b <= north) || (values[i, j] = 0.0)
	end
	return (; values, x = grid.x, y = grid.y)
end

"""
    nearest_point(grid, lon, lat; within = 5000)

For each cell of `grid` (from `ghsl_grid`), the nearest of the points `lon`, `lat` (vectors, in degrees) to its
centre, and its distance in metres, on a plane tangent to the Earth (a sphere of radius 6,371,008.8 m) at the centre
of the grid. Points farther than `within` metres are not looked for. Returns `(; index, metres)`: matrices the size
of the grid's values, with 0 and `Inf` for a cell with no point within `within`.
"""
function nearest_point(grid, lon::AbstractVector, lat::AbstractVector; within::Real = 5000)
	clon, clat = inverse_mollweide(sum(extrema(grid.x)) / 2, sum(extrema(grid.y)) / 2)
	scale = EARTH_RADIUS * π / 180
	plane(l, b) = ((l - clon) * scale * cosd(clat), (b - clat) * scale)
	bucket(e, n) = (floor(Int, e / within), floor(Int, n / within))
	buckets = Dict{Tuple{Int, Int}, Vector{Int}}()
	points = [plane(lon[k], lat[k]) for k in eachindex(lon, lat)]
	for (k, p) in enumerate(points)
		push!(get!(buckets, bucket(p...), Int[]), k)
	end
	index, metres = zeros(Int, length(grid.y), length(grid.x)), fill(Inf, length(grid.y), length(grid.x))
	for i in eachindex(grid.y), j in eachindex(grid.x)
		e, n = plane(inverse_mollweide(grid.x[j], grid.y[i])...)
		be, bn = bucket(e, n)
		for de in -1:1, dn in -1:1, k in get(buckets, (be + de, bn + dn), Int[])
			d = hypot(points[k][1] - e, points[k][2] - n)
			if d <= within && d < metres[i, j]
				index[i, j], metres[i, j] = k, d
			end
		end
	end
	return (; index, metres)
end

"""
    urban_clusters(grid; density = 300, residents = 5000)

Whether each cell of `grid` (a grid of 100 m of residents, from `ghsl_grid("POP", ...)`) lies in an urban cluster of
the Degree of Urbanisation: the cells of 1 km of the GHSL grid (each made of 10 by 10 of the cells of 100 m) with at
least `density` residents a km², grouped with their eight neighbours, the groups of at least `residents` residents.
A cell of 1 km that the window cuts counts its density over the part of it inside. Returns a matrix of `Bool` the
size of the grid's values; the cells outside urban clusters are rural grid cells.
"""
function urban_clusters(grid; density::Real = 300, residents::Real = 5000)
	block(v, origin, sign) = floor(Int, sign * (v - origin) / 1000)  # the cell of 1 km of the GHSL grid
	columns, rows = [block(x, -18_041_000.0, 1) for x in grid.x], [block(y, 9_000_000.0, -1) for y in grid.y]
	cs, rs = unique(columns), unique(rows)
	total, area = zeros(length(rs), length(cs)), zeros(length(rs), length(cs))
	ci, ri = Dict(c => k for (k, c) in enumerate(cs)), Dict(r => k for (k, r) in enumerate(rs))
	for i in eachindex(grid.y), j in eachindex(grid.x)
		total[ri[rows[i]], ci[columns[j]]] += grid.values[i, j]
		area[ri[rows[i]], ci[columns[j]]] += 0.01
	end
	dense = total ./ area .>= density
	cluster = zeros(Int, size(dense))
	sums = Float64[]
	for start in CartesianIndices(dense)
		(dense[start] && cluster[start] == 0) || continue
		push!(sums, 0.0)
		stack = [start]
		cluster[start] = length(sums)
		while !isempty(stack)
			c = pop!(stack)
			sums[end] += total[c]
			for d in CartesianIndices((-1:1, -1:1))
				n = c + d
				if checkbounds(Bool, dense, n) && dense[n] && cluster[n] == 0
					cluster[n] = length(sums)
					push!(stack, n)
				end
			end
		end
	end
	urban = [k > 0 && sums[k] >= residents for k in cluster]
	return [urban[ri[rows[i]], ci[columns[j]]] for i in eachindex(grid.y), j in eachindex(grid.x)]
end

"""
    share_within(grid, metres, within; keep = nothing)

The residents of `grid` (from `ghsl_grid("POP", ...)`) whose cell lies within `within` metres of what `metres` (from
[`nearest_point`](@ref)) measures the distance to, among the cells where `keep` (a matrix of `Bool`, all of them by
default) holds: `(; residents, near, share)`, the residents, those within the distance, and their share in percent.
"""
function share_within(grid, metres::AbstractMatrix, within::Real; keep = nothing)
	cells = keep === nothing ? trues(size(grid.values)) : keep
	residents = sum(grid.values[cells]; init = 0.0)
	near = sum(grid.values[cells .& (metres .<= within)]; init = 0.0)
	return (; residents, near, share = residents > 0 ? 100 * near / residents : NaN)
end

"""
    road_points(con; classes = ALL_SEASON, surfaces = SEASONAL_SURFACES, step = 50)

Points every `step` metres or less along the segments of the table `segments` (from [`osm_streets`](@ref)) on the
DuckDB connection `con` whose class of highway is one of `classes`, leaving out those whose tag `surface` is one of
`surfaces`, with the ends of each segment. Returns `(; lon, lat)`.
"""
function road_points(con; classes = ALL_SEASON, surfaces = SEASONAL_SURFACES, step::Real = 50)
	list(v) = join(("'$(quoted(s))'" for s in v), ", ")
	surface = isempty(surfaces) ? "" : " AND coalesce(tags['surface'], '') NOT IN ($(list(surfaces)))"
	p = Tables.columntable(DBInterface.execute(con, """SELECT ST_X(p) AS lon, ST_Y(p) AS lat FROM (
		SELECT unnest(list_prepend(ST_StartPoint(geom), list_transform(ST_Dump(ST_LineInterpolatePoints(geom, least(1.0, $(step) / greatest(metres, 0.001)), true)), lambda d: d.geom))) AS p
		FROM segments WHERE class IN ($(list(classes)))$(surface))"""))
	return (; lon = Vector{Float64}(p.lon), lat = Vector{Float64}(p.lat))
end

"""
    ALL_SEASON

The classes of highway of OpenStreetMap that [`road_points`](@ref) takes for roads by default: motorways, trunk,
primary, secondary, tertiary and unclassified roads with their links, residential streets and living streets.
"""
const ALL_SEASON = ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link", "secondary", "secondary_link",
	"tertiary", "tertiary_link", "unclassified", "residential", "living_street"]

"""
    SEASONAL_SURFACES

The values of the tag `surface` of OpenStreetMap that [`road_points`](@ref) leaves out by default: dirt, earth,
ground, mud, sand and grass.
"""
const SEASONAL_SURFACES = ["dirt", "earth", "ground", "mud", "sand", "grass"]

"""
    osm_services(con, box, tags; folder, server = "https://overpass-api.de/api/interpreter")

The nodes, ways and relations of OpenStreetMap with each of `tags` (as `"amenity=pharmacy"`) over
`box = (west, south, east, north)`, in degrees, from the Overpass API (its answer kept in `folder`, one file for each
box and set of tags, which a later call reads), written to the table `services` on the DuckDB connection `con`:
`tag`, the one of `tags` it has (the first of them when several), `osm_type`, `osm_id`, `name`, `lon` and `lat` (of
a way or relation, the centre of its bounding box). Returns the number of features of each tag, as a `Dict`.
"""
function osm_services(con, box, tags; folder::AbstractString, server::AbstractString = OVERPASS)
	west, south, east, north = box
	pairs = tagpair.(tags)
	file = joinpath(mkpath(folder), "overpass_services_$(west)_$(south)_$(east)_$(north)_$(hash(Tuple(tags))).json")
	if !isfile(file)
		selectors = join(("nwr[\"$(k)\"=\"$(v)\"]($(south),$(west),$(north),$(east));" for (k, v) in pairs), "\n")
		write(file, overpass("[out:json][timeout:180];\n($(selectors));\nout center tags;", server))
	end
	which = "CASE " * join(("WHEN (e->'tags'->>'$(quoted(k))') = '$(quoted(v))' THEN '$(quoted(t))'" for ((k, v), t) in zip(pairs, tags)), " ") * " END"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE services AS SELECT $(which) AS tag, e->>'type' AS osm_type, CAST(e->>'id' AS BIGINT) AS osm_id, e->'tags'->>'name' AS name,
		CAST(coalesce(e->>'lon', e->'center'->>'lon') AS DOUBLE) AS lon, CAST(coalesce(e->>'lat', e->'center'->>'lat') AS DOUBLE) AS lat
		FROM (SELECT unnest(CAST(json_extract(content, '/elements') AS JSON[])) AS e FROM read_text('$(quoted(file))'))""")
	counts = Tables.columntable(DBInterface.execute(con, "SELECT tag, count(*) AS n FROM services GROUP BY tag"))
	found = Dict(zip(counts.tag, counts.n))
	return Dict(t => get(found, t, 0) for t in tags)
end

"""
    time_to_nearest(net, nodes)

The seconds from every node of the network `net` (from [`street_network`](@ref)) to the nearest of `nodes` (indices
of its nodes, as [`nearest_node`](@ref) gives) by the fastest path, by Dijkstra's algorithm from all of `nodes` at
once over the network with its edges reversed. `Inf` for a node that reaches none of them.
"""
function time_to_nearest(net, nodes)
	isempty(nodes) && return fill(Inf, nv(net.g))
	return dijkstra_shortest_paths(reverse(net.g), collect(nodes), sparse(transpose(net.seconds))).dists
end

"""
    stop_departures(con; from = 0, to = 30)

The departures from each stop of a GTFS timetable on the day of [`gtfs_day`](@ref), between the hours `from` and
`to` of the service day: the table `stop_service` (`stop_id`, `name`, `lon`, `lat`, `departures`, `routes`, the
number of routes that call there) on the DuckDB connection `con`, every stop of the table `stops`, with 0 departures
where none leaves. A stop's departure is the departure of a trip from it that is not the trip's last stop. Returns
the number of stops with a departure.
"""
function stop_departures(con; from::Real = 0, to::Real = 30)
	columns = Tables.columntable(DBInterface.execute(con, "DESCRIBE stops")).column_name
	boarding = "location_type" in columns ? " WHERE coalesce(s.location_type, '0') IN ('0', '')" : ""  # stops and platforms, not stations or entrances
	DBInterface.execute(con, """CREATE OR REPLACE TABLE stop_service AS
		WITH last AS (SELECT trip_id, max(sequence) AS last FROM times GROUP BY trip_id),
		d AS (SELECT m.stop_id, m.trip_id, t.route_id FROM times m JOIN day_trips t USING (trip_id) JOIN last l USING (trip_id)
			WHERE m.departure >= $(3600 * from) AND m.departure < $(3600 * to) AND m.sequence < l.last)
		SELECT s.stop_id, s.stop_name AS name, TRY_CAST(s.stop_lon AS DOUBLE) AS lon, TRY_CAST(s.stop_lat AS DOUBLE) AS lat,
			count(d.trip_id) AS departures, count(DISTINCT d.route_id) AS routes
		FROM stops s LEFT JOIN d USING (stop_id)$(boarding) GROUP BY ALL ORDER BY departures DESC""")
	return scalar(con, "SELECT count(*) FROM stop_service WHERE departures > 0")
end

# A CSV file in UTF-8 for DuckDB's reader: the file itself, or, when it is not valid UTF-8 (ARCEP writes some of its files
# in Latin-1, and some lines of others), a copy of it beside it in which each line that is not valid UTF-8 is read as
# Latin-1, without the NUL characters some hold
function utf8(file)
	text = String(read(file))
	isvalid(text) && !occursin('\0', text) && return file
	copy = first(splitext(file)) * "_utf8.csv"
	isfile(copy) || write(copy, join((replace(isvalid(l) ? l : String(map(Char, codeunits(l))), '\0' => "") for l in eachsplit(text, '\n')), '\n'))
	return copy
end

# The quarters ARCEP published the statistics of Ma connexion internet for, from the index of its folder
function arcep_quarters()
	index = String(take!(Downloads.download("$(ARCEP_FIXED)/index.html", IOBuffer(); headers = [AGENT])))
	return sort(unique([m[:q] for m in eachmatch(r"href=\"(?<q>\d{4}_T\d)/", index)]))
end

"""
    arcep_broadband(con; folder, rates = "wired", from = "2020_T3", table = "broadband")

ARCEP's statistics of fixed broadband by commune (Ma connexion internet, under the Licence Ouverte 2.0), for each
quarter published since `from` (the first, 2019_T3, ARCEP marks as a beta whose data are not all reliable): the
premises of each commune (housing and business premises), those eligible to an offer with a download rate above
0.512, 3, 8, 30, 100 and 1,000 Mbit/s by the technologies of `rates` (`"wired"`: DSL, cable and fibre;
`"terrestrial"`: these, THD and HD radio and fixed 4G; `"all"`: these and satellite), and those eligible to each
technology. The files of each quarter (about 5 MB) are downloaded once into `folder`. Writes the table `table` on the
DuckDB connection `con`: `commune` (the INSEE code), `name`, `department`, `quarter` (the last day of the quarter),
`premises`, `hd05`, `hd3`, `bhd8`, `thd30`, `thd100`, `thd1g`, `unknown` (premises not eligible to 0.512 Mbit/s by
those technologies, or without information), `fibre`, `cable`, `dsl`, `thd_radio`, `fixed_4g`, `hd_radio` and
`satellite`. Returns the quarters read.
"""
function arcep_broadband(con; folder::AbstractString, rates::AbstractString = "wired", from::AbstractString = "2020_T3", table::AbstractString = "broadband")
	debit = get(Dict("all" => "debit", "terrestrial" => "debit_terrestre", "wired" => "debit_filaire"), rates, nothing)
	debit === nothing && throw(ArgumentError("rates is \"wired\", \"terrestrial\" or \"all\""))
	quarters = filter(q -> q >= from, arcep_quarters())
	(rates != "all" && any(<("2020_T3"), quarters)) && throw(ArgumentError("the quarter 2019_T3 has the rates of all technologies only"))
	parts = String[]
	for q in quarters
		files = map((debit, "techno")) do kind
			name = q == "2019_T3" ? "commune_$(kind)_beta.csv" : "commune_$(kind).csv"
			cached("$(ARCEP_FIXED)/$(q)/commune/$(name)", joinpath(mkpath(folder), "arcep_$(q)_commune_$(kind).csv"); headers = [AGENT])
		end
		head = "'code_insee', 'nom_com', 'code_dep', 'code_reg', 'nbr', 'type'"
		csv(f, names) = "read_csv('$(quoted(utf8(f)))', delim = ';', header = true, all_varchar = true, names = [$(head), $(names), 'date']$(q == "2019_T3" ? ", skip = 1" : ""))"
		rate_sql = csv(files[1], "'inel_hd', 'hd05', 'hd3', 'bhd8', 'thd30', 'thd100', 'thd1g'")  # by position: some quarters name a column otherwise, as elig_4fg
		techno_sql = csv(files[2], "'ftth', 'coax', 'cu', 'thdr', 'fixed_4g', 'hdr', 'sat'")
		number(c) = "CAST($(c) AS INTEGER)"
		push!(parts, """SELECT d.code_insee AS commune, d.nom_com AS name, d.code_dep AS department, CAST(d.date AS DATE) AS quarter, $(number("d.nbr")) AS premises,
			$(join(("$(number("d." * c)) AS $(c)" for c in ("hd05", "hd3", "bhd8", "thd30", "thd100", "thd1g")), ", ")), $(number("d.inel_hd")) AS unknown,
			$(number("t.ftth")) AS fibre, $(number("t.coax")) AS cable, $(number("t.cu")) AS dsl, $(number("t.thdr")) AS thd_radio, $(number("t.fixed_4g")) AS fixed_4g,
			$(number("t.hdr")) AS hd_radio, $(number("t.sat")) AS satellite
			FROM $(rate_sql) d JOIN $(techno_sql) t USING (code_insee) WHERE d.type = 'all' AND t.type = 'all'""")
	end
	DBInterface.execute(con, "CREATE OR REPLACE TABLE $(table) AS $(join(parts, " UNION ALL ")) ORDER BY commune, quarter")
	return quarters
end

"""
    arcep_sites(con; folder, sites = "sites", history = "sites_5g")

The mobile sites of metropolitan France open commercially at the end of the last quarter ARCEP published (sites
with an equivalent isotropic radiated power above 5 W, as the operators report them each quarter, under the Licence
Ouverte 2.0), downloaded into `folder` (about 20 MB, again when a newer quarter is out). Writes on the DuckDB
connection `con` the table `sites`: `operator`, `site`, `shared` (the identifier of a site shared between
operators), `lon`, `lat`, `commune` (INSEE code), `commune_name`, `department`, `g2`, `g3`, `g4`, `g5` (whether it
carries each technology), `white_zone` (from the programme of white zones in town centres), `targeted` (from the
targeted coverage scheme of the New Deal Mobile), `capacity_240` (a theoretical capacity of 240 Mbit/s or more),
`opened_5g` (the date 5G first opened there) and `band_700`, `band_3500` (5G on those bands); and the table
`history`, ARCEP's count of 5G sites by operator over time (`level`: FRNAT, ZONE, REG or DEP, `code`, `area`,
`operator`, `date`, `sites`). Returns the quarter.
"""
function arcep_sites(con; folder::AbstractString, sites::AbstractString = "sites", history::AbstractString = "sites_5g")
	index = String(take!(Downloads.download("$(ARCEP_SITES)/", IOBuffer(); headers = [AGENT])))
	m = match(r"href=\"(?<q>\d{4}_T\d)_sites_Metropole\.csv\"", index)
	m === nothing && error("ARCEP's folder of mobile sites lists no file of metropolitan France")
	quarter = String(m[:q])
	file = cached("$(ARCEP_SITES)/$(quarter)_sites_Metropole.csv", joinpath(mkpath(folder), "arcep_$(quarter)_sites_Metropole.csv"); headers = [AGENT])
	counts = cached("$(ARCEP_SITES)/$(quarter)_sites_5G_historique_comptage.csv", joinpath(folder, "arcep_$(quarter)_sites_5G_historique_comptage.csv"); headers = [AGENT])
	yes(c) = "$(c) = '1'"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(sites) AS SELECT nom_op AS operator, num_site AS site, nullif(id_site_partage, '') AS shared,
		CAST(replace(longitude, ',', '.') AS DOUBLE) AS lon, CAST(replace(latitude, ',', '.') AS DOUBLE) AS lat, lpad(insee_com, 5, '0') AS commune, nom_com AS commune_name,
		lpad(insee_dep, 2, '0') AS department, $(yes("site_2g")) AS g2, $(yes("site_3g")) AS g3, $(yes("site_4g")) AS g4, $(yes("site_5g")) AS g5,
		$(yes("site_ZB")) AS white_zone, $(yes("site_DCC")) AS targeted, $(yes("site_capa_240mbps")) AS capacity_240,
		TRY_CAST(left(date_ouverturecommerciale_5g, 10) AS DATE) AS opened_5g, $(yes("site_5g_700_m_hz")) AS band_700, $(yes("site_5g_3500_m_hz")) AS band_3500
		FROM read_csv('$(quoted(utf8(file)))', delim = ';', header = true, all_varchar = true)""")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(history) AS SELECT NIVGEO AS level, CODGEO AS code, LIBGEO AS area, nom_operateur AS operator, CAST(date AS DATE) AS date,
		CAST(nb_sites5G_total AS INTEGER) AS sites FROM read_csv('$(quoted(utf8(counts)))', delim = ',', header = true, all_varchar = true)""")
	return quarter
end

"""
    quadkey(lon, lat, zoom)

The quadkey of the tile of level `zoom` of the Web Mercator tile system of Bing Maps that holds the point `lon`, `lat`
(in degrees): a digit from 0 to 3 for each level, 2 times the bit of the tile's row plus the bit of its column, from
the first level down. The tiles of Ookla's open data are those of level 16.
"""
function quadkey(lon::Real, lat::Real, zoom::Integer)
	s, n = sind(clamp(lat, -85.05112878, 85.05112878)), 2^zoom
	x = clamp(floor(Int, (lon + 180) / 360 * n), 0, n - 1)
	y = clamp(floor(Int, (0.5 - log((1 + s) / (1 - s)) / (4π)) * n), 0, n - 1)
	return join(string(((x >> (k - 1)) & 1) + 2 * ((y >> (k - 1)) & 1)) for k in zoom:-1:1)
end

"""
    ookla_quarters(kind)

The quarters of Ookla's open data of measured speeds of `kind` (`"fixed"` or `"mobile"`), as `(year, quarter)`, from
the list of its files on Amazon S3.
"""
function ookla_quarters(kind::AbstractString)
	kind in ("fixed", "mobile") || throw(ArgumentError("kind is \"fixed\" or \"mobile\""))
	list = String(take!(Downloads.download("$(OOKLA)/?list-type=2&prefix=parquet/performance/type=$(kind)/", IOBuffer(); headers = [AGENT])))
	found = [(parse(Int, m[:y]), parse(Int, m[:q])) for m in eachmatch(r"year=(?<y>\d{4})/quarter=(?<q>\d)/\d{4}-\d{2}-01_performance_[a-z]+_tiles\.parquet", list)]
	return sort(unique(found))
end

"""
    ookla_tiles(con, kind, box; quarters = ookla_quarters(kind), folder, table = "tiles")

The tiles of about 610 m (level 16 of the Web Mercator tile system) of Ookla's open data of measured speeds (Speedtest
by Ookla Global Fixed and Mobile Network Performance Maps, under CC BY-NC-SA 4.0) of `kind` (`"fixed"` or
`"mobile"`) whose centre lies in `box = (west, south, east, north)`, for each of `quarters` (`(year, quarter)`), read
over HTTPS from Ookla's Parquet files on Amazon S3 and kept in `folder`, one file for each quarter and box. Writes the
table `table` on the DuckDB connection `con`: `year`, `quarter`, `quadkey`, `lon`, `lat` (the tile's centre),
`download` and `upload` (the mean speed of its tests, in Mbit/s), `latency` (ms), `tests` and `devices`. Needs
DuckDB's extensions spatial and httpfs loaded. Returns the number of tiles.
"""
function ookla_tiles(con, kind::AbstractString, box; quarters = ookla_quarters(kind), folder::AbstractString, table::AbstractString = "tiles")
	west, south, east, north = box
	prefixes = unique([quadkey(l, b, 10) for l in range(west, east; length = 60), b in range(south, north; length = 60)])
	inside = join(("(quadkey >= '$(k)' AND quadkey < '$(k)4')" for k in prefixes), " OR ")
	file(y, q) = joinpath(mkpath(folder), "ookla_$(kind)_$(y)q$(q)_$(west)_$(south)_$(east)_$(north).csv")
	missing_quarters = filter(((y, q),) -> !isfile(file(y, q)), collect(quarters))
	if !isempty(missing_quarters)  # read together, DuckDB reading the files in parallel
		urls = ["'$(OOKLA)/parquet/performance/type=$(kind)/year=$(y)/quarter=$(q)/$(y)-$(lpad(3q - 2, 2, '0'))-01_performance_$(kind)_tiles.parquet'" for (y, q) in missing_quarters]
		DBInterface.execute(con, """CREATE OR REPLACE TEMP TABLE ookla_read AS SELECT CAST(regexp_extract(filename, 'year=(\\d+)', 1) AS INTEGER) AS year,
			CAST(regexp_extract(filename, 'quarter=(\\d)', 1) AS INTEGER) AS quarter, quadkey, ST_X(c) AS lon, ST_Y(c) AS lat, avg_d_kbps / 1000 AS download,
			avg_u_kbps / 1000 AS upload, avg_lat_ms AS latency, tests, devices
			FROM (SELECT *, ST_Centroid(ST_GeomFromText(tile)) AS c FROM read_parquet([$(join(urls, ", "))], filename = true, union_by_name = true) WHERE $(inside))
			WHERE ST_X(c) BETWEEN $(west) AND $(east) AND ST_Y(c) BETWEEN $(south) AND $(north)""")
		for (y, q) in missing_quarters
			DBInterface.execute(con, "COPY (SELECT * FROM ookla_read WHERE year = $(y) AND quarter = $(q)) TO '$(quoted(file(y, q))).part' (FORMAT CSV, HEADER, DELIMITER ',')")
			mv(file(y, q) * ".part", file(y, q); force = true)
		end
		DBInterface.execute(con, "DROP TABLE ookla_read")
	end
	files = [file(y, q) for (y, q) in quarters]
	isempty(files) && error("No quarter of Ookla's $(kind) tiles to read")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT * FROM read_csv([$(join(("'$(quoted(f))'" for f in files), ", "))], header = true,
		columns = {'year': 'INTEGER', 'quarter': 'INTEGER', 'quadkey': 'VARCHAR', 'lon': 'DOUBLE', 'lat': 'DOUBLE', 'download': 'DOUBLE', 'upload': 'DOUBLE',
		'latency': 'DOUBLE', 'tests': 'INTEGER', 'devices': 'INTEGER'}) ORDER BY year, quarter, quadkey""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end
