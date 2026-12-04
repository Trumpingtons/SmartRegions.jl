# Renewable energy siting: the yield of fixed and tracking photovoltaic systems from PVGIS, ERA5's hourly weather, Weibull
# distributions of wind speed, the power curves of NREL's turbine models, sectors of wind direction, the distance from
# each cell of a grid to the nearest marked cell, OpenStreetMap's power lines, substations, plants and generators and its
# protected areas

const TURBINE_MODELS = "https://raw.githubusercontent.com/NatLabRockies/turbine-models/main/turbine_models"
const PVGIS_MOUNTINGS = Dict("fixed" => 0, "single-axis" => 1, "two-axis" => 2)

"""
    TURBINES

The names of the onshore turbines of NREL's turbine models that [`turbine_curve`](@ref) reads by default: the IEA
Wind 3.4 MW reference turbine, NREL's reference turbines of 4, 5.5 and 7 MW of the Annual Technology Baseline 2020,
GE's 1.5 MW turbine of the Department of Energy, and the Vestas V47 and V82.
"""
const TURBINES = ["IEA_Reference_3.4MW_130", "2020ATB_NREL_Reference_4MW_150", "2020ATB_NREL_Reference_5.5MW_175", "2020ATB_NREL_Reference_7MW_200",
	"DOE_GE_1.5MW_77", "VestasV47_660kW_47", "VestasV82_1.65MW_82"]

"""
    pvgis_series(con, lon, lat; mounting = "fixed", loss = 14, from = 2014, to = 2023, folder, table = "pv")

The hourly output of 1 kWp of crystalline silicon modules at `lon`, `lat` from `from` to `to` (2005 to 2023), from the
hourly radiation data of PVGIS, the Photovoltaic Geographical Information System of the European Commission's Joint
Research Centre, with `loss` percent of system losses and a `mounting` of `"fixed"`, at the slope and azimuth PVGIS
finds best for the place, `"single-axis"`, turning about a horizontal axis from north to south, or `"two-axis"`,
following the sun; downloaded once into `folder`. Writes the table `table` (`time`, the start of the hour in UTC,
`power`, the output in kW, and `irradiance`, on the modules in W/m²) on the DuckDB connection `con`. Returns
`(; yearly, slope, azimuth, database)`: the mean output of a year in kWh, the slope and azimuth of a fixed mounting
(NaN otherwise), and the radiation database PVGIS used.
"""
function pvgis_series(con, lon::Real, lat::Real; mounting::AbstractString = "fixed", loss::Real = 14, from::Integer = 2014, to::Integer = 2023,
		folder::AbstractString, table::AbstractString = "pv")
	haskey(PVGIS_MOUNTINGS, mounting) || throw(ArgumentError("mounting is \"fixed\", \"single-axis\" or \"two-axis\""))
	from <= to || throw(ArgumentError("from comes before to"))
	query = "lat=$(lat)&lon=$(lon)&pvcalculation=1&peakpower=1&loss=$(loss)&trackingtype=$(PVGIS_MOUNTINGS[mounting])&optimalangles=$(mounting == "fixed" ? 1 : 0)" *
		"&startyear=$(from)&endyear=$(to)&outputformat=json"
	file = cached("$(PVGIS)?$(query)", joinpath(mkpath(folder), "pvgis-$(round(lon; digits = 4))_$(round(lat; digits = 4))-$(mounting)-$(loss)-$(from)-$(to).json"))
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS
		SELECT strptime(left(h->>'time', 11), '%Y%m%d:%H') AS time, CAST(h->>'P' AS DOUBLE) / 1000 AS power, CAST(h->>'G(i)' AS DOUBLE) AS irradiance
		FROM (SELECT unnest(CAST(CAST(content AS JSON)->'outputs'->'hourly' AS JSON[])) AS h FROM read_text('$(quoted(file))')) ORDER BY time""")
	inputs = Tables.columntable(DBInterface.execute(con, """SELECT j->'inputs'->'mounting_system'->'fixed'->'slope'->>'value' AS slope,
		j->'inputs'->'mounting_system'->'fixed'->'azimuth'->>'value' AS azimuth, j->'inputs'->'meteo_data'->>'radiation_db' AS db
		FROM (SELECT CAST(content AS JSON) AS j FROM read_text('$(quoted(file))'))"""))
	angle(v) = something(tryparse(Float64, string(coalesce(only(v), ""))), NaN)
	return (; yearly = scalar(con, "SELECT sum(power) FROM $(table)") / (to - from + 1), slope = angle(inputs.slope), azimuth = angle(inputs.azimuth),
		database = string(coalesce(only(inputs.db), "")))
end

"""
    era5_hourly(con, lon, lat, from, to; variables = ("wind_speed_10m", "wind_speed_100m", "wind_direction_100m"), folder, table = "hourly")

The hourly weather of ERA5 at the point `lon`, `lat` from the date `from` to `to`, from Open-Meteo's Historical Weather
API, which needs no account, kept in `folder`: the `variables` of Open-Meteo's hourly weather, the wind speeds in m/s.
Writes the table `table` (`time`, in UTC, and a column for each variable) on the DuckDB connection `con`. Returns the
number of hours with every variable.
"""
function era5_hourly(con, lon::Real, lat::Real, from::Date, to::Date; variables = ("wind_speed_10m", "wind_speed_100m", "wind_direction_100m"),
		folder::AbstractString, table::AbstractString = "hourly")
	names = join(variables, ",")
	file = joinpath(mkpath(folder), "era5h_$(round(lon; digits = 4))_$(round(lat; digits = 4))_$(Dates.format(from, "yyyymmdd"))_$(Dates.format(to, "yyyymmdd"))_$(replace(names, "," => "-")).csv")
	open_meteo(file, "$(OPEN_METEO_ARCHIVE)?latitude=$(lat)&longitude=$(lon)&start_date=$(from)&end_date=$(to)&hourly=$(names)&models=era5&wind_speed_unit=ms&timezone=GMT&format=csv")
	columns = join(["'time'"; ["'$(v)'" for v in variables]], ", ")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT * FROM read_csv('$(quoted(file))', skip = 3, header = true, names = [$(columns)],
		nullstr = 'NaN', types = {'time': 'TIMESTAMP'}) ORDER BY time""")
	return scalar(con, "SELECT count(*) FROM $(table) WHERE $(join(("$(v) IS NOT NULL" for v in variables), " AND "))")
end

"""
    weibull_fit(speeds; method = :likelihood)

The shape `k` and scale `c` (in the units of `speeds`) of the Weibull distribution of the wind speeds `speeds`, leaving
out calms (speeds of 0): by maximum likelihood, iterated as Seguro and Lambert (2000) give it, or with `method =
:moments` by the empirical formula of Justus et al. (1978) from the mean and standard deviation. Returns `(; k, c)`.
"""
function weibull_fit(speeds::AbstractVector{<:Real}; method::Symbol = :likelihood)
	v = Float64.(filter(s -> !ismissing(s) && s > 0, speeds))
	length(v) >= 2 || throw(ArgumentError("at least two speeds above 0 are needed"))
	mean_speed = Statistics.mean(v)
	if method == :moments
		k = (Statistics.std(v) / mean_speed)^(-1.086)
		return (; k, c = mean_speed / gamma(1 + 1 / k))
	end
	method == :likelihood || throw(ArgumentError("method is :likelihood or :moments"))
	logs = log.(v)
	mean_log = Statistics.mean(logs)
	k = 2.0
	for _ in 1:200
		powers = v .^ k
		next = 1 / (sum(powers .* logs) / sum(powers) - mean_log)
		done = abs(next - k) < 1e-10
		k = next
		done && break
	end
	return (; k, c = Statistics.mean(v .^ k)^(1 / k))
end

"""
    wind_power_density(speeds; density = 1.225)
    wind_power_density(k, c; density = 1.225)

The mean power of the wind through 1 m² across it, in W/m², at the air `density` in kg/m³: half the density times the
mean of the cubes of the `speeds` (in m/s), or, for a Weibull distribution of shape `k` and scale `c`, half the density
times c³ Γ(1 + 3/k).
"""
wind_power_density(speeds::AbstractVector{<:Real}; density::Real = 1.225) = density / 2 * Statistics.mean(Float64.(speeds) .^ 3)
wind_power_density(k::Real, c::Real; density::Real = 1.225) = density / 2 * c^3 * gamma(1 + 3 / k)

"""
    turbine_curve(name = "IEA_Reference_3.4MW_130"; folder)

The power curve of the onshore turbine `name` of NREL's turbine models (as [`TURBINES`](@ref)), downloaded once into
`folder`. Returns `(; name, speed, power, rated, cut_in, cut_out, rotor, hub)`: the wind speeds in m/s and the power
at each in kW, the rated power in kW, the cut-in and cut-out speeds in m/s, the diameter of the rotor and the height
of the hub in m (the median of the heights listed, for a turbine sold with several).
"""
function turbine_curve(name::AbstractString = "IEA_Reference_3.4MW_130"; folder::AbstractString)
	mkpath(folder)
	data = cached("$(TURBINE_MODELS)/data/Onshore/$(name).csv", joinpath(folder, "turbine-$(name).csv"))
	spec = cached("$(TURBINE_MODELS)/specs/Onshore/$(name).yaml", joinpath(folder, "turbine-$(name).yaml"))
	rows = [split(l, ',') for l in readlines(data)[2:end] if !isempty(strip(l))]
	speed, power = [parse(Float64, r[1]) for r in rows], [parse(Float64, r[2]) for r in rows]
	text = read(spec, String)
	value(key) = (m = match(Regex("^$(key):\\s*(?<v>[0-9.]+)", "m"), text); m === nothing ? NaN : parse(Float64, m[:v]))
	heights = match(r"^hub_height:\s*\[(?<v>[0-9., ]+)\]"m, text)  # a turbine sold with several towers
	hub = heights === nothing ? value("hub_height") : Statistics.median(parse.(Float64, split(heights[:v], ',')))
	return (; name, speed, power, rated = value("rated_power"), cut_in = value("cut_in_wind_speed"), cut_out = value("cut_out_wind_speed"),
		rotor = value("rotor_diameter"), hub)
end

"""
    turbine_output(speeds, curve)

The power of the turbine of the power curve `curve` (from [`turbine_curve`](@ref)) at each of the wind speeds `speeds`
at its hub, in kW: interpolated linearly between the speeds of the curve, 0 below its first speed and its cut-in
speed and above its cut-out speed.
"""
function turbine_output(speeds::AbstractVector{<:Real}, curve)
	s, p = curve.speed, curve.power
	low = max(first(s), coalesce(curve.cut_in, 0.0))
	high = isnan(curve.cut_out) ? last(s) : curve.cut_out
	return map(speeds) do v
		(ismissing(v) || v < low || v > high || v > last(s)) && return 0.0
		i = searchsortedlast(s, v)
		i >= length(s) && return p[end]
		p[i] + (p[i + 1] - p[i]) * (v - s[i]) / (s[i + 1] - s[i])
	end
end

"""
    wind_sectors(speeds, directions; sectors = 12)

The wind by direction: the share of the hours (in per cent) whose `directions` (in degrees, where the wind comes from)
fall in each of `sectors` equal sectors centred on north, and the mean of their `speeds`. Returns
`(; centre, share, mean_speed)`, with the centre of each sector in degrees.
"""
function wind_sectors(speeds::AbstractVector{<:Real}, directions::AbstractVector{<:Real}; sectors::Integer = 12)
	width = 360 / sectors
	which = [mod(floor(Int, mod(d + width / 2, 360) / width), sectors) + 1 for d in directions]
	n = [count(==(s), which) for s in 1:sectors]
	speed = [n[s] == 0 ? NaN : Statistics.mean(speeds[which .== s]) for s in 1:sectors]
	return (; centre = collect((0:sectors - 1) .* width), share = 100 .* n ./ length(directions), mean_speed = speed)
end

"""
    distance_to(mask; cell = 1)

For each cell of the matrix of `Bool` `mask`, the distance between its centre and the centre of the nearest cell where
`mask` holds, in units of `cell` (the side of a cell): the exact Euclidean distance transform of Felzenszwalb and
Huttenlocher (2012), a pass along the columns and one along the rows. `Inf` everywhere when no cell holds.
"""
function distance_to(mask::AbstractMatrix{Bool}; cell::Real = 1)
	any(mask) || return fill(Inf, size(mask))
	big = 1e20
	f = [m ? 0.0 : big for m in mask]
	for j in axes(f, 2)
		f[:, j] = squared_transform(f[:, j])
	end
	for i in axes(f, 1)
		f[i, :] = squared_transform(f[i, :])
	end
	return sqrt.(f) .* cell
end

# The squared distance transform of a sampled function in one dimension (Felzenszwalb and Huttenlocher 2012): the lower
# envelope of the parabolas rooted at each sample
function squared_transform(f::AbstractVector{Float64})
	n = length(f)
	d, v, z = zeros(n), zeros(Int, n), zeros(n + 1)
	k = 1
	v[1], z[1], z[2] = 1, -Inf, Inf
	for q in 2:n
		s = ((f[q] + q^2) - (f[v[k]] + v[k]^2)) / (2q - 2v[k])
		while s <= z[k]
			k -= 1
			s = ((f[q] + q^2) - (f[v[k]] + v[k]^2)) / (2q - 2v[k])
		end
		k += 1
		v[k], z[k], z[k + 1] = q, s, Inf
	end
	k = 1
	for q in 1:n
		while z[k + 1] < q
			k += 1
		end
		d[q] = (q - v[k])^2 + f[v[k]]
	end
	return d
end

"""
    osm_power(con, box; folder)

The power network of OpenStreetMap over the box `(west, south, east, north)`, in degrees, from the Overpass API, the
answer kept in `folder`. Writes four tables on the DuckDB connection `con` (with the extension `spatial` loaded):
`power_lines`, the lines, minor lines and cables with their `voltage` in kV (the highest of several, NULL when not
tagged), `circuits`, `km` (on the ellipsoid, within the box) and `geom`; `substations`, with `voltage`, `name` and
`geom`; `power_plants`, with `source`, `mw` (the tag `plant:output:electricity` in MW, NULL when not a number with a
unit), `name`, `hectares` (of its polygons or closed outline, NULL for a plant mapped only as points, such as the
turbines of a wind farm) and `geom`; and `generators`, with `source`, `method`, `mw` (from
`generator:output:electricity`) and `geom`. Returns the number of features of each table.
"""
function osm_power(con, box; folder::AbstractString)
	west, south, east, north = box
	file = joinpath(mkpath(folder), "power_$(join(round.(box; digits = 4), "_")).osm")
	if !isfile(file)
		osm_overpass(box, "power"; file = file * ".part")
		mv(file * ".part", file; force = true)
	end
	DBInterface.execute(con, "SET geometry_always_xy = true")
	osm_read(con, file, "power"; folder, table = "power_features")
	envelope = "ST_MakeEnvelope($(west), $(south), $(east), $(north))"
	kv(tag) = "list_max(list_transform(string_split(coalesce(tags->>'$(tag)', ''), ';'), lambda x: TRY_CAST(trim(x) AS DOUBLE) / 1000))"
	DBInterface.execute(con, """CREATE OR REPLACE TABLE power_lines AS SELECT osm_id, value AS kind, $(kv("voltage")) AS voltage, TRY_CAST(tags->>'circuits' AS INTEGER) AS circuits,
		ST_Length_Spheroid(ST_Intersection(geom, $(envelope))) / 1000 AS km, geom
		FROM power_features WHERE value IN ('line', 'minor_line', 'cable') AND ST_GeometryType(geom) IN ('LINESTRING', 'MULTILINESTRING')""")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE substations AS SELECT osm_id, $(kv("voltage")) AS voltage, name, tags->>'substation' AS kind, geom
		FROM power_features WHERE value = 'substation'""")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE power_plants AS SELECT osm_id, tags->>'plant:source' AS source, $(mw_sql("plant:output:electricity")) AS mw, name,
		CASE WHEN ST_GeometryType(geom) IN ('POLYGON', 'MULTIPOLYGON') THEN ST_Area_Spheroid(geom)
			WHEN ST_GeometryType(geom) = 'LINESTRING' AND ST_IsClosed(geom) AND ST_NPoints(geom) >= 4 THEN ST_Area_Spheroid(ST_MakePolygon(geom))
			WHEN ST_GeometryType(geom) = 'GEOMETRYCOLLECTION' THEN nullif(ST_Area_Spheroid(ST_CollectionExtract(geom, 3)), 0) END / 10000 AS hectares,
		tags->>'start_date' AS start_date, geom
		FROM power_features WHERE value = 'plant'""")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE generators AS SELECT osm_id, tags->>'generator:source' AS source, tags->>'generator:method' AS method,
		$(mw_sql("generator:output:electricity")) AS mw, tags->>'start_date' AS start_date, geom FROM power_features WHERE value = 'generator'""")
	return (; lines = scalar(con, "SELECT count(*) FROM power_lines"), substations = scalar(con, "SELECT count(*) FROM substations"),
		plants = scalar(con, "SELECT count(*) FROM power_plants"), generators = scalar(con, "SELECT count(*) FROM generators"))
end

"""
    osm_protected(con, box; folder, table = "protected")

The protected areas of OpenStreetMap over the box `(west, south, east, north)`, in degrees: the areas tagged
`boundary=protected_area` or `leisure=nature_reserve`, from the Overpass API, the answers kept in `folder`. Writes the
table `table` on the DuckDB connection `con` (with the extension `spatial` loaded), with `osm_id`, `name`, `tag` (the
tag or tags that mark it), `protect_class` (the tag `protect_class`, such as 2 for a national park), `hectares` and
`geom`, an area tagged both ways once. Returns the number of areas.
"""
function osm_protected(con, box; folder::AbstractString, table::AbstractString = "protected")
	DBInterface.execute(con, "SET geometry_always_xy = true")
	parts = String[]
	for (k, tag) in enumerate(("boundary=protected_area", "leisure=nature_reserve"))
		file = joinpath(mkpath(folder), "$(replace(tag, "=" => "_"))_$(join(round.(box; digits = 4), "_")).osm")
		if !isfile(file)
			osm_overpass(box, tag; file = file * ".part")
			mv(file * ".part", file; force = true)
		end
		osm_read(con, file, tag; folder, table = "protected_$(k)")
		push!(parts, "SELECT osm_type, osm_id, name, '$(tag)' AS tag, tags->>'protect_class' AS protect_class, geom FROM protected_$(k) WHERE ST_GeometryType(geom) IN ('POLYGON', 'MULTIPOLYGON')")
	end
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT osm_id, any_value(name) AS name, string_agg(tag, ', ' ORDER BY tag) AS tag,
		any_value(protect_class) AS protect_class, any_value(ST_Area_Spheroid(geom)) / 10000 AS hectares, any_value(geom) AS geom
		FROM ($(join(parts, " UNION ALL "))) GROUP BY osm_type, osm_id ORDER BY hectares DESC""")
	foreach(k -> DBInterface.execute(con, "DROP TABLE protected_$(k)"), 1:2)
	return scalar(con, "SELECT count(*) FROM $(table)")
end

# SQL for the megawatts of a tag of output such as "12 MW", "800 kW", "1.5 GWp" or "3,6 MW"; NULL for "yes" or a number
# without a unit
function mw_sql(tag)
	text = "replace(trim(coalesce(tags->>'$(tag)', '')), ',', '.')"
	unit = "regexp_extract($(text), '^[0-9]+(\\.[0-9]+)?\\s*([kMG]?W)p?\$', 2)"
	number = "TRY_CAST(regexp_extract($(text), '^([0-9]+(\\.[0-9]+)?)', 1) AS DOUBLE)"
	return "CASE $(unit) WHEN 'GW' THEN $(number) * 1000 WHEN 'MW' THEN $(number) WHEN 'kW' THEN $(number) / 1000 WHEN 'W' THEN $(number) / 1e6 END"
end

"""
    utm_grid(lon, lat; radius = 10000, cell = 30)

The grid of `cell` metres of the UTM zone of the point `lon`, `lat` over the square of `radius` metres each side of
it, the grid of [`land_cover`](@ref) and [`copernicus_dem`](@ref). Returns `(; epsg, west, south, east, north, cell,
x, y)`, `x` and `y` the coordinates of the centres of its columns and rows, `y` from north to south. Needs ArchGDAL.jl
loaded.
"""
function utm_grid end

"""
    copernicus_dem(lon, lat; radius = 10000, cell = 30, folder)

The elevation of the Copernicus DEM GLO-30 over the square of `radius` metres each side of the point `lon`, `lat`, on
a grid of `cell` metres of the point's UTM zone, read from its Cloud-Optimised GeoTIFFs on Amazon's open data and
kept in `folder`. Returns `(; values, x, y, epsg)`, as [`land_cover`](@ref), the elevation in metres (NaN where the DEM
has none, as over the sea). Needs ArchGDAL.jl loaded.
"""
function copernicus_dem end

"""
    burned_cells(con, query, x, y, epsg; touched = false)

The cells of a grid of the UTM zone `epsg` (`x` and `y` the coordinates of the centres of its columns and rows, as
[`land_cover`](@ref) returns them) that the geometries of the SQL `query` (a column `geom`, in longitude and latitude,
on the DuckDB connection `con` with the extension `spatial` loaded) cover: a polygon the cells whose centre lies in it,
or with `touched` every cell it touches; a line or a point every cell it crosses. Returns a matrix of `Bool` of a row
for each row of cells from north to south. Needs ArchGDAL.jl loaded.
"""
function burned_cells end
