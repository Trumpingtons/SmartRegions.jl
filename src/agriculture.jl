# Precision agriculture: the parcels that farmers declare in France each year and the crops on the same land from year
# to year, Sentinel-2's images of a field and its zones, the weather of a season against the years before, and the soil
# of SoilGrids

const GEOPF_WFS = "https://data.geopf.fr/wfs/ows"
const EARTH_SEARCH = "https://earth-search.aws.element84.com/v1/search"
const NASA_POWER = "https://power.larc.nasa.gov/api/temporal/daily/point"
const OPEN_METEO_ARCHIVE = "https://archive-api.open-meteo.com/v1/archive"
const SOILGRIDS_WCS = "https://maps.isric.org/mapserv"

"""The groups of crops of France's Registre parcellaire graphique, by their code (`code_group`), in English, as IGN's
description of its content lists them from 2015."""
const RPG_GROUPS = Dict(1 => "soft wheat", 2 => "maize, grain and silage", 3 => "barley", 4 => "other cereals", 5 => "rapeseed",
	6 => "sunflower", 7 => "other oilseeds", 8 => "protein crops", 9 => "fibre plants", 11 => "set-aside", 14 => "rice",
	15 => "grain legumes", 16 => "fodder", 17 => "summer pastures and moors", 18 => "permanent grassland", 19 => "temporary grassland",
	20 => "orchards", 21 => "vineyards", 22 => "nuts", 23 => "olives", 24 => "other industrial crops", 25 => "vegetables or flowers",
	26 => "sugar cane", 28 => "miscellaneous")

"""
    rpg_parcels(con, years, box; folder, table = "parcels")

The parcels of France's Registre parcellaire graphique (RPG), which farmers declare each year for the payments of the
Common Agricultural Policy, published anonymised by IGN and the Agence de services et de paiement under the Licence
Ouverte 2.0, in the box `(west, south, east, north)`, in degrees, for each year of `years` (2015 and later), from the
Géoplateforme's WFS, without an account. A parcel crossing the edge of the box is read whole. The pages of each year are
downloaded once into `folder`; the table `table` on the DuckDB connection `con` has a row for each parcel and year:
`year`, `id`, `hectares`, `crop` (its code), `crop_name` (its name in French, from the RPG's latest list of codes),
`group_code`, `crop_group` (the group in English, from [`RPG_GROUPS`](@ref)) and `geom`, in degrees. Returns the number
of rows.
"""
function rpg_parcels(con, years, box; folder::AbstractString, table::AbstractString = "parcels")
	length(box) == 4 && box[1] < box[3] && box[2] < box[4] || throw(ArgumentError("box is (west, south, east, north), in degrees"))
	all(>=(2015), years) || throw(ArgumentError("the RPG's parcels are published by the WFS from 2015"))
	mkpath(folder)
	tag = join(round.(box; digits = 4), "_")
	files = String[]
	for year in years
		for page in 0:1000
			file = joinpath(folder, "rpg_$(year)_$(tag)_$(page).geojson")
			if !isfile(file)
				query = "SERVICE=WFS&REQUEST=GetFeature&VERSION=2.0.0&TYPENAMES=RPG.$(year):parcelles_graphiques&OUTPUTFORMAT=application/json&COUNT=5000&STARTINDEX=$(5000 * page)" *
					"&SORTBY=id_parcel&BBOX=$(box[2]),$(box[1]),$(box[4]),$(box[3]),urn:ogc:def:crs:EPSG::4326"
				fetched("$(GEOPF_WFS)?$(query)", file; source = "The Géoplateforme's WFS", headers = [AGENT])
			end
			push!(files, file)
			scalar(con, "SELECT count(*) FROM $(jsonrows([file], "/features"))") < 5000 && break
		end
	end
	codes =joinpath(folder, "rpg_codes.json")
	isfile(codes) || fetched("$(GEOPF_WFS)?SERVICE=WFS&REQUEST=GetFeature&VERSION=2.0.0&TYPENAMES=RPG.LATEST:codes_cultures&OUTPUTFORMAT=application/json&COUNT=5000", codes;
		source = "The Géoplateforme's WFS", headers = [AGENT])
	groups = join(("($(k), '$(quoted(v))')" for (k, v) in sort(collect(RPG_GROUPS))), ", ")
	DBInterface.execute(con, """
	CREATE OR REPLACE TABLE $(table) AS
	WITH features AS (
		SELECT CAST(regexp_extract(filename, 'rpg_(\\d{4})_', 1) AS INTEGER) AS year, x
		FROM (SELECT filename, unnest(CAST(coalesce(json_extract(content, '/features'), '[]') AS JSON[])) AS x FROM read_text($(sqllist(files))))
	), names AS (
		SELECT x->>'/properties/code_culture' AS code, x->>'/properties/libelle_culture' AS name FROM $(jsonrows([codes], "/features"))
	), groups(code, name) AS (VALUES $(groups))
	SELECT f.year, f.x->>'/properties/id_parcel' AS id, CAST(f.x->>'/properties/surf_parc' AS DOUBLE) AS hectares,
		f.x->>'/properties/code_cultu' AS crop, n.name AS crop_name, TRY_CAST(f.x->>'/properties/code_group' AS INTEGER) AS group_code,
		coalesce(g.name, 'group ' || (f.x->>'/properties/code_group')) AS crop_group, ST_GeomFromGeoJSON(f.x->'geometry') AS geom
	FROM features f LEFT JOIN names n ON n.code = f.x->>'/properties/code_cultu' LEFT JOIN groups g ON g.code = TRY_CAST(f.x->>'/properties/code_group' AS INTEGER)
	QUALIFY row_number() OVER (PARTITION BY f.year, id) = 1
	""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    crop_sequences(con, box; spacing = 50, table = "parcels")

The crops grown at points of a grid over the box `(west, south, east, north)`, in degrees, from the parcels of the
table `table` written by [`rpg_parcels`](@ref): a point every `spacing` metres each way (rounded to whole metres), in Lambert-93 (EPSG:2154), and
for each year of the table the group of crops (`group_code`) of the parcel that holds the point, 0 where no parcel was
declared there that year. Points outside every parcel of every year are left out. Returns `(; years, lon, lat,
groups)`, with `groups` a matrix of a row for each point and a column for each year.
"""
function crop_sequences(con, box; spacing::Real = 50, table::AbstractString = "parcels")
	years = sort(Tables.columntable(DBInterface.execute(con, "SELECT DISTINCT year FROM $(table)")).year)
	corners = Tables.columntable(DBInterface.execute(con, """SELECT ST_X(p) AS x, ST_Y(p) AS y FROM (SELECT unnest([
		ST_Transform(ST_Point($(box[1]), $(box[2])), 'EPSG:4326', 'EPSG:2154', always_xy := true), ST_Transform(ST_Point($(box[3]), $(box[2])), 'EPSG:4326', 'EPSG:2154', always_xy := true),
		ST_Transform(ST_Point($(box[1]), $(box[4])), 'EPSG:4326', 'EPSG:2154', always_xy := true), ST_Transform(ST_Point($(box[3]), $(box[4])), 'EPSG:4326', 'EPSG:2154', always_xy := true)]) AS p)"""))
	step = round(Int, spacing)
	x0, x1 = floor(Int, minimum(corners.x) / step) * step, ceil(Int, maximum(corners.x))
	y0, y1 = floor(Int, minimum(corners.y) / step) * step, ceil(Int, maximum(corners.y))
	rows = Tables.columntable(DBInterface.execute(con, """
	WITH grid AS (
		SELECT row_number() OVER () AS point, ST_Point(x, y) AS p FROM range($(x0), $(x1), $(step)) t(x), range($(y0), $(y1), $(step)) u(y)
	), shapes AS (
		SELECT year, group_code, ST_Transform(geom, 'EPSG:4326', 'EPSG:2154', always_xy := true) AS shape FROM $(table)
	), hits AS (
		SELECT g.point, s.year, max(s.group_code) AS group_code FROM grid g JOIN shapes s ON ST_Contains(s.shape, g.p) GROUP BY ALL
	)
	SELECT h.point, ST_X(ST_Transform(g.p, 'EPSG:2154', 'EPSG:4326', always_xy := true)) AS lon, ST_Y(ST_Transform(g.p, 'EPSG:2154', 'EPSG:4326', always_xy := true)) AS lat,
		h.year, coalesce(h.group_code, 0) AS group_code
	FROM hits h JOIN grid g USING (point)
	WHERE ST_X(ST_Transform(g.p, 'EPSG:2154', 'EPSG:4326', always_xy := true)) BETWEEN $(box[1]) AND $(box[3])
		AND ST_Y(ST_Transform(g.p, 'EPSG:2154', 'EPSG:4326', always_xy := true)) BETWEEN $(box[2]) AND $(box[4])
	ORDER BY h.point
	"""))
	points = unique(rows.point)
	index, column = Dict(p => k for (k, p) in enumerate(points)), Dict(y => k for (k, y) in enumerate(years))
	groups = zeros(Int, length(points), length(years))
	lon, lat = zeros(length(points)), zeros(length(points))
	for k in eachindex(rows.point)
		i = index[rows.point[k]]
		groups[i, column[rows.year[k]]] = rows.group_code[k]
		lon[i], lat[i] = rows.lon[k], rows.lat[k]
	end
	return (; years, lon, lat, groups)
end

"""
    crop_transitions(groups)

The changes of crop from one year to the next in `groups`, a matrix of a row for each point and a column for each year
in order, as [`crop_sequences`](@ref) gives it: for each pair of crops, how many times a point had the first in a
year and the second the year after. Pairs of years with no crop declared in either (0) are not counted. Returns `(;
codes, counts)`, the crops in increasing order and a matrix of the counts, a row for each crop of the year before
and a column for each crop of the year after.
"""
function crop_transitions(groups::AbstractMatrix{<:Integer})
	codes = sort(unique(filter(>(0), vec(groups))))
	at = Dict(c => k for (k, c) in enumerate(codes))
	counts = zeros(Int, length(codes), length(codes))
	for i in axes(groups, 1), j in 1:size(groups, 2)-1
		a, b = groups[i, j], groups[i, j+1]
		a > 0 && b > 0 && (counts[at[a], at[b]] += 1)
	end
	return (; codes, counts)
end

"""
    rotation_measures(sequence)

Measures of the crops grown on the same land, in `sequence`, its crop in each year in order, 0 for a year with none
declared: `declared`, the years with a crop; `crops`, the different crops; `changes`, the pairs of consecutive years
with two crops declared and different; `repeats`, those with the same crop twice; and `longest`, the most consecutive
years with the same crop.
"""
function rotation_measures(sequence::AbstractVector{<:Integer})
	declared = count(>(0), sequence)
	changes = repeats = 0
	longest = run = 0
	for (k, c) in enumerate(sequence)
		run = c > 0 && k > 1 && sequence[k-1] == c ? run + 1 : (c > 0 ? 1 : 0)
		longest = max(longest, run)
		if k > 1 && c > 0 && sequence[k-1] > 0
			sequence[k-1] == c ? (repeats += 1) : (changes += 1)
		end
	end
	return (; declared, crops = length(unique(filter(>(0), sequence))), changes, repeats, longest)
end

"""
    sentinel2_scenes(con, box; from, to, cloud = 60, folder, table = "scenes")

The scenes of Sentinel-2 Level-2A over the box `(west, south, east, north)`, in degrees, acquired from the date `from`
to the date `to`, with no more than `cloud` per cent of cloud over the whole scene, from Earth Search, Element 84's STAC
catalogue of the Sentinel-2 archive on Amazon Web Services, without an account. The pages of the search are kept in
`folder`. The table `table` has a row for each scene: `id`, `acquired`, `cloud`, `epsg` (the UTM zone of its grid) and,
for the bands `red` (B04), `nir` (B08), `rededge` (B05), `nir08` (B8A), `swir22` (B12) and the scene classification `scl`, the address of the
Cloud-Optimised GeoTIFF, and the `scale_factor` and `add_offset` by which the stored integers of the bands become reflectance,
as the catalogue gives them (the offset of −0.1 of ESA's processing baseline 04.00 and later, unless the catalogue says it
was taken off already). A place on the edge of two tiles of the grid has two scenes a day. Returns the number of scenes.
"""
function sentinel2_scenes(con, box; from::Date, to::Date, cloud::Real = 60, folder::AbstractString, table::AbstractString = "scenes")
	mkpath(folder)
	tag = join(round.(box; digits = 4), "_")
	url = EARTH_SEARCH * "?collections=sentinel-2-l2a&limit=100&bbox=" * join(box, ",") * "&datetime=" * encoded("$(from)T00:00:00Z/$(to)T23:59:59Z")
	files = String[]
	while url !== nothing
		file = joinpath(folder, "s2_$(tag)_$(from)_$(to)_$(length(files) + 1).json")
		isfile(file) || fetched(url, file; source = "Earth Search", headers = [AGENT])
		push!(files, file)
		next = Tables.columntable(DBInterface.execute(con, "SELECT x->>'href' AS href FROM $(jsonrows([file], "/links")) WHERE x->>'rel' = 'next'")).href
		url = isempty(next) ? nothing : first(next)
	end
	DBInterface.execute(con, """
	CREATE OR REPLACE TABLE $(table) AS
	SELECT x->>'id' AS id, CAST(x->>'/properties/datetime' AS TIMESTAMP) AS acquired, CAST(x->>'/properties/eo:cloud_cover' AS DOUBLE) AS cloud,
		CAST(x->>'/properties/proj:epsg' AS INTEGER) AS epsg,
		x->>'/assets/red/href' AS red, x->>'/assets/nir/href' AS nir, x->>'/assets/rededge1/href' AS rededge, x->>'/assets/scl/href' AS scl,
		x->>'/assets/nir08/href' AS nir08, x->>'/assets/swir22/href' AS swir22,
		coalesce(TRY_CAST(x->>'/assets/red/raster:bands/0/scale' AS DOUBLE), 0.0001) AS scale_factor,
		CASE WHEN coalesce(TRY_CAST(x->>'/properties/earthsearch:boa_offset_applied' AS BOOLEAN), false) THEN 0.0
			ELSE coalesce(TRY_CAST(x->>'/assets/red/raster:bands/0/offset' AS DOUBLE), 0.0) END AS add_offset
	FROM $(jsonrows(files, "/features"))
	WHERE CAST(x->>'/properties/eo:cloud_cover' AS DOUBLE) <= $(cloud) AND starts_with(x->>'/assets/red/href', 'https://')
	QUALIFY row_number() OVER (PARTITION BY id) = 1
	ORDER BY acquired
	""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""The classes of Sentinel-2's scene classification of a cell seen clearly: vegetation (4) and not vegetated (5)."""
const CLEAR_CLASSES = (4, 5)

"""
    field_pixels(con, scene, field; bands = ("red", "nir"), least_clear = 0, folder = nothing, table = "scenes")

The cells of 10 m of a Sentinel-2 scene, the row `scene` (its `id`) of the table `table` written by
[`sentinel2_scenes`](@ref), whose centres fall within `field`, a polygon in WKT, in degrees: only the window of the
field is read from the Cloud-Optimised GeoTIFFs, in the scene's own UTM grid; a band of 20 m (`rededge`) and the scene
classification take the value of the cell of 20 m that holds the centre. Returns `(; x, y, values, scl, clear)`: the
UTM coordinates of the centres, a named tuple of the reflectance of each band, the class of the scene classification,
and whether the cell is clear (see [`CLEAR_CLASSES`](@ref)). When fewer than the share `least_clear` of the cells
are clear, the bands are not read and their values are NaN. The reflectance is the stored integer times `scale_factor`
plus `add_offset`, the offset only when no valid integer of the bands in the window is below it (−0.1 is 1000 stored):
some scenes of Earth Search declare an offset that their integers do not carry, and with it, reflectance would be
negative. With a `folder`, the classes and reflectances of the
field's cells are kept there, a CSV file for each scene, field and set of bands, and read from there later. Needs
ArchGDAL.jl loaded.
"""
function field_pixels end

"""
    fuzzy_zones(X, zones; m = 2, tolerance = 1e-6, iterations = 500)

The zones of the rows of `X` (a row for each cell of a field, a column for each variable, such as the vegetation index
of each date, best standardised first) by fuzzy c-means (Bezdek, Ehrlich and Full 1984), with the weighting exponent
`m`: each row belongs to each zone with a membership from 0 to 1, the centres the means of the rows weighted by their
memberships to the power `m`, until no membership moves by more than `tolerance`. The centres start from rows taken
farthest first. The zones are numbered by the mean of their centre, the lowest first. Returns `(; zone, membership,
centres, fuzziness, entropy, iterations)`: the zone of largest membership of each row, the memberships (a row for each
row of `X`, a column for each zone), the centres, the sharing of membership between zones, 1 − (c F − 1) / (c − 1)
with F Bezdek's partition coefficient Σ u² / n, and the partition entropy −Σ u log u / n divided by log c, both 0 when
each row is wholly in one zone and 1 when it is shared equally among the c zones.
"""
function fuzzy_zones(X::AbstractMatrix{<:Real}, zones::Integer; m::Real = 2, tolerance::Real = 1e-6, iterations::Integer = 500)
	n, c = size(X, 1), zones
	2 <= c <= n || throw(ArgumentError("zones is from 2 to the number of rows"))
	m > 1 || throw(ArgumentError("m is above 1"))
	X = Float64.(X)
	starts = [argmin(vec(sum(abs2, X .- mean(X; dims = 1); dims = 2)))]  # the row nearest the mean, then the farthest from those taken
	while length(starts) < c
		d = [minimum(sum(abs2, X[i, :] .- X[s, :]) for s in starts) for i in 1:n]
		push!(starts, argmax(d))
	end
	V = X[starts, :]
	U = zeros(n, c)
	step = 0
	for k in 1:iterations
		step = k
		D = sqrt.(max.(sum(abs2, X; dims = 2) .+ sum(abs2, V; dims = 2)' .- 2 .* (X * V'), 0.0))  # the distance of each row to each centre
		new = similar(U)
		for i in 1:n
			if any(<(1e-12), D[i, :])  # a row on a centre belongs to it wholly
				new[i, :] .= (D[i, :] .< 1e-12) ./ count(<(1e-12), D[i, :])
			else
				w = D[i, :] .^ (-2 / (m - 1))
				new[i, :] .= w ./ sum(w)
			end
		end
		moved = maximum(abs.(new .- U))
		U = new
		W = U .^ m
		V = (W' * X) ./ vec(sum(W; dims = 1))
		moved < tolerance && break
	end
	order = sortperm(vec(mean(V; dims = 2)))
	U, V = U[:, order], V[order, :]
	F = sum(abs2, U) / n
	H = -sum(u > 0 ? u * log(u) : 0.0 for u in U) / n
	return (; zone = [argmax(U[i, :]) for i in 1:n], membership = U, centres = V, fuzziness = 1 - (c * F - 1) / (c - 1), entropy = H / log(c), iterations = step)
end

"""
    nasa_power(con, lon, lat, from, to; parameters = ("T2M_MAX", "T2M_MIN", "PRECTOTCORR"), folder, table = "weather")

The daily weather at the point `lon`, `lat` from the date `from` to the date `to`, from NASA's POWER project
(Prediction Of Worldwide Energy Resources), without an account: `parameters` are POWER's names, such as `"T2M_MAX"`
and `"T2M_MIN"` (the highest and lowest air temperature at 2 m in the day, °C), `"PRECTOTCORR"` (the precipitation
corrected for bias, mm a day), `"ALLSKY_SFC_SW_DWN"` (the solar radiation on the ground, MJ/m² a day for the
agricultural community), `"RH2M"` or `"WS2M"`, for the cell of about 0.5 by 0.625 degrees of the reanalysis that holds
the point, in local solar time. The CSV file is downloaded once into `folder`; the table `table` has a column `day` and
a column for each parameter, in lower case, with no value where POWER has none (-999). Returns the number of days.
"""
function nasa_power(con, lon::Real, lat::Real, from::Date, to::Date; parameters = ("T2M_MAX", "T2M_MIN", "PRECTOTCORR"), folder::AbstractString, table::AbstractString = "weather")
	names = join(parameters, ",")
	file = joinpath(mkpath(folder), "power_$(round(lon; digits = 4))_$(round(lat; digits = 4))_$(Dates.format(from, "yyyymmdd"))_$(Dates.format(to, "yyyymmdd"))_$(lowercase(replace(names, "," => "-"))).csv")
	isfile(file) || fetched("$(NASA_POWER)?parameters=$(names)&community=AG&longitude=$(lon)&latitude=$(lat)&start=$(Dates.format(from, "yyyymmdd"))&end=$(Dates.format(to, "yyyymmdd"))&format=CSV&time-standard=LST",
		file; source = "NASA POWER", headers = [AGENT])
	header = findfirst(==("-END HEADER-"), readlines(file))
	header === nothing && error("NASA POWER sent no data: $(first(read(file, String), 300))")
	columns = join(("CASE WHEN \"$(p)\" = -999 THEN NULL ELSE \"$(p)\" END AS $(lowercase(p))" for p in parameters), ", ")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT CAST(make_date(YEAR, 1, 1) + INTERVAL (DOY - 1) DAY AS DATE) AS day, $(columns)
		FROM read_csv('$(quoted(file))', skip = $(header), header = true) ORDER BY day""")
	return scalar(con, "SELECT count(*) FROM $(table)")
end

"""
    era5_daily(con, lon, lat, from, to; variables = ("temperature_2m_max", "temperature_2m_min", "precipitation_sum"), folder, table = "weather")

The daily weather at the point `lon`, `lat` from the date `from` to the date `to`, from the ERA5 reanalysis of the
European Centre for Medium-Range Weather Forecasts, through Open-Meteo's Historical Weather API, without an account:
`variables` are Open-Meteo's names of daily variables, such as `"temperature_2m_max"` and `"temperature_2m_min"` (°C),
`"precipitation_sum"` (mm), `"dew_point_2m_mean"` (°C), `"wind_speed_10m_mean"` (m/s, at 10 m),
`"shortwave_radiation_sum"` (MJ/m²) or `"surface_pressure_mean"` (hPa), in days of the point's local time. The CSV
file is downloaded once into `folder`; the table `table` has a column `day` and a column for each variable, with no
value on the last days, which ERA5 has not reached yet. When Open-Meteo's limit of requests a minute is reached, it
tries again a minute later. Returns the number of days with a value of every variable.
"""
function era5_daily(con, lon::Real, lat::Real, from::Date, to::Date; variables = ("temperature_2m_max", "temperature_2m_min", "precipitation_sum"),
		folder::AbstractString, table::AbstractString = "weather")
	names = join(variables, ",")
	file = joinpath(mkpath(folder), "era5_$(round(lon; digits = 4))_$(round(lat; digits = 4))_$(Dates.format(from, "yyyymmdd"))_$(Dates.format(to, "yyyymmdd"))_$(replace(names, "," => "-")).csv")
	open_meteo(file, "$(OPEN_METEO_ARCHIVE)?latitude=$(lat)&longitude=$(lon)&start_date=$(from)&end_date=$(to)&daily=$(names)&models=era5&wind_speed_unit=ms&timezone=auto&format=csv")
	columns = join(["'day'"; ["'$(v)'" for v in variables]], ", ")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS SELECT * FROM read_csv('$(quoted(file))', skip = 3, header = true, names = [$(columns)],
		nullstr = 'NaN', types = {'day': 'DATE'}) ORDER BY day""")
	return scalar(con, "SELECT count(*) FROM $(table) WHERE $(join(("$(v) IS NOT NULL" for v in variables), " AND "))")
end

# The answer of Open-Meteo to `url`, downloaded once to `file`; past the limit of requests a minute, tried again a minute later
function open_meteo(file, url; source = "Open-Meteo's Historical Weather API")
	isfile(file) && return file
	try
		fetched(url, file; source, headers = [AGENT])
	catch e
		occursin("HTTP 429", sprint(showerror, e)) || rethrow()
		@info "Open-Meteo's limit of requests a minute was reached: trying again in a minute"
		sleep(61)
		fetched(url, file; source, headers = [AGENT])
	end
	return file
end

"""
    degree_days(tmax, tmin; base, upper = Inf, method = 1)

The growing degree-days of each day with the highest temperature `tmax` and the lowest `tmin` (vectors, or numbers
for one day), above the base temperature `base`, by one of the two methods McMaster and Wilhelm (1997) set side by
side: method 1, the mean of the two less the base, 0 when below it; method 2, each of the two first set to the base
when below it, and to `upper` when above it, before their mean less the base. With no `upper` (method 1 ignores it),
the temperatures are not capped.
"""
function degree_days(tmax::Real, tmin::Real; base::Real, upper::Real = Inf, method::Integer = 1)
	method in (1, 2) || throw(ArgumentError("method is 1 or 2"))
	method == 1 && return max((tmax + tmin) / 2 - base, 0.0)
	clamped(t) = clamp(t, base, upper)
	return (clamped(tmax) + clamped(tmin)) / 2 - base
end

degree_days(tmax::AbstractVector, tmin::AbstractVector; kwargs...) = [degree_days(a, b; kwargs...) for (a, b) in zip(tmax, tmin)]

"""The properties of SoilGrids, with the factor its stored integers are divided by and the unit they then have."""
const SOILGRIDS_PROPERTIES = Dict("clay" => (10, "%"), "sand" => (10, "%"), "silt" => (10, "%"), "soc" => (10, "g/kg"), "phh2o" => (10, "pH"),
	"bdod" => (100, "kg/dm³"), "cec" => (10, "cmol(c)/kg"), "nitrogen" => (100, "g/kg"), "cfvo" => (10, "%"))

"""The depths of SoilGrids, in centimetres."""
const SOILGRIDS_DEPTHS = ("0-5cm", "5-15cm", "15-30cm", "30-60cm", "60-100cm", "100-200cm")

"""
    soilgrids(con, box; properties = ("clay", "sand", "silt", "soc", "phh2o"), depths = SOILGRIDS_DEPTHS, folder, table = "soil")

The soil properties of SoilGrids 2.0, ISRIC's maps of the world's soils at 250 m under CC BY 4.0, over the cells that
cross the box `(west, south, east, north)`, in degrees: for each property of `properties` (see
[`SOILGRIDS_PROPERTIES`](@ref)) and each depth of `depths`, the mean, lowest and highest of the predicted means of
the cells with a value (SoilGrids leaves out water and built-up land), in the property's unit, and the means over
the cells of the quantiles Q0.05 and Q0.95 that SoilGrids predicts for each cell. The cells of the box are asked of
ISRIC's WCS, without an account, a GeoTIFF for each property, depth and statistic in SoilGrids' own grid, downloaded
once into `folder`. Returns the number of rows of `table`: `property`, `depth`, `unit`, `mean`, `lowest`, `highest`,
`q05`, `q95`, `cells`. Needs ArchGDAL.jl loaded.
"""
function soilgrids end

"""
    texture_class(sand, silt, clay)

The class of soil texture of the United States Department of Agriculture's texture triangle for the percentages of
`sand`, `silt` and `clay` (of the fine earth, adding up to about 100): sand, loamy sand, sandy loam, loam, silt loam,
silt, sandy clay loam, clay loam, silty clay loam, sandy clay, silty clay or clay.
"""
function texture_class(sand::Real, silt::Real, clay::Real)
	total = sand + silt + clay
	total > 0 || throw(ArgumentError("sand, silt and clay add up to more than 0"))
	sand, silt, clay = 100 .* (sand, silt, clay) ./ total
	silt + 1.5clay < 15 && return "sand"
	silt + 2clay < 30 && return "loamy sand"
	if clay >= 40
		silt >= 40 && return "silty clay"
		sand <= 45 && return "clay"
	end
	clay >= 35 && sand > 45 && return "sandy clay"
	if clay >= 27
		sand <= 20 && return "silty clay loam"
		sand <= 45 && return "clay loam"
	end
	clay >= 20 && silt < 28 && sand > 45 && return "sandy clay loam"
	(clay < 7 && silt < 50 || clay < 20 && sand > 52) && return "sandy loam"
	silt >= 80 && clay < 12 && return "silt"
	silt >= 50 && return "silt loam"
	return "loam"
end
