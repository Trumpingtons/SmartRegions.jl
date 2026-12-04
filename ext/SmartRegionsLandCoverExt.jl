# Maps of land cover, Hansen's forest change, the NDVI of a season of Sentinel-2, the Copernicus DEM, MODIS's burned area and
# the burn severity of Sentinel-2, read with ArchGDAL.jl from
# Cloud-Optimised GeoTIFFs over HTTPS onto one grid of the UTM zone of the place: only the window of the square is read

module SmartRegionsLandCoverExt

using SmartRegions, ArchGDAL, DBInterface, Tables, Statistics, Downloads, Dates
import SmartRegions: land_cover, forest_change, season_ndvi, cell_polygons, copernicus_dem, burned_cells, utm_grid, burned_area, burn_severity
using SmartRegions: PLANETARY, WORLDCOVER, HANSEN, AGENT, CLEAR_CLASSES, fetched, quoted, utmzone, around

const HTTP_OPTIONS = ["GDAL_DISABLE_READDIR_ON_OPEN" => "EMPTY_DIR", "CPL_VSIL_CURL_ALLOWED_EXTENSIONS" => ".tif,.vrt", "GDAL_HTTP_MAX_RETRY" => "4",
	"GDAL_HTTP_RETRY_DELAY" => "2", "GDAL_HTTP_TIMEOUT" => "120", "GDAL_HTTP_MULTIRANGE" => "YES", "GDAL_HTTP_MERGE_CONSECUTIVE_RANGES" => "YES"]

with_http(f) = ArchGDAL.environment(f; globalconfig = HTTP_OPTIONS)

# The square of `radius` metres each side of the point, on a grid of `cell` metres of the point's UTM zone
function local_grid(lon, lat, radius, cell)
	epsg = parse(Int, last(split(utmzone(lon, lat), ":")))
	point = ArchGDAL.createpoint(lon, lat)
	ArchGDAL.createcoordtrans(ArchGDAL.importEPSG(4326; order = :trad), ArchGDAL.importEPSG(epsg; order = :trad)) do ct
		ArchGDAL.transform!(point, ct)
	end
	x, y = round(ArchGDAL.getx(point, 0) / cell) * cell, round(ArchGDAL.gety(point, 0) / cell) * cell
	half = ceil(radius / cell) * cell
	west, south, east, north = x - half, y - half, x + half, y + half
	n = round(Int, 2half / cell)
	return (; epsg, west, south, east, north, cell, x = west .+ cell .* ((1:n) .- 0.5), y = north .- cell .* ((1:n) .- 0.5))
end

# The band 1 of the files `hrefs` warped onto the grid, kept as a GeoTIFF at `path`; a matrix of a row for each row of
# cells from north to south
function warped(hrefs, grid, path; resampling = "near")
	if !isfile(path)
		with_http() do
			sources = [ArchGDAL.read("/vsicurl/" * h) for h in hrefs]
			try
				options = ["-t_srs", "EPSG:$(grid.epsg)", "-te", string.((grid.west, grid.south, grid.east, grid.north))..., "-tr", string(grid.cell), string(grid.cell),
					"-r", resampling, "-of", "GTiff", "-co", "COMPRESS=DEFLATE"]
				partial = path * ".part"
				ArchGDAL.gdalwarp(sources, options; dest = partial) do w end
				mv(partial, path; force = true)
			finally
				foreach(ArchGDAL.destroy, sources)
			end
		end
	end
	return ArchGDAL.read(path) do dataset
		permutedims(ArchGDAL.read(dataset, 1))
	end
end

tag(lon, lat, radius, cell) = "$(round(lon; digits = 5))_$(round(lat; digits = 5))_$(round(Int, radius))_$(cell)"

function planetary_token(collection)
	text = String(take!(Downloads.download("$(PLANETARY)/sas/v1/token/$(collection)", IOBuffer(); headers = [AGENT])))
	return match(r"\"token\"\s*:\s*\"(?<t>[^\"]+)\"", text)[:t]
end

function io_hrefs(lon, lat, radius, year, folder)
	box = around(lon, lat, radius)
	file = joinpath(folder, "io_items_$(year)_$(join(round.(box; digits = 4), "_")).json")
	isfile(file) || fetched("$(PLANETARY)/stac/v1/search?collections=io-lulc-annual-v02&bbox=$(join(box, ","))&datetime=$(year)-01-01T00:00:00Z/$(year)-12-31T23:59:59Z&limit=50",
		file; source = "the Planetary Computer", headers = [AGENT])
	hrefs = unique([m[:h] for m in eachmatch(r"\"href\"\s*:\s*\"(?<h>https://[^\"]+io-annual-lulc-v02/[^\"]+\.tif)\"", read(file, String))])
	filter!(h -> occursin("_$(year)0101-", h), hrefs)  # an item of the year before ends on 1 January and is found too
	isempty(hrefs) && error("The Planetary Computer has no map of Impact Observatory of $(year) at $(lon), $(lat)")
	token = planetary_token("io-lulc-annual-v02")
	return ["$(h)?$(token)" for h in hrefs]
end

function worldcover_hrefs(lon, lat, radius, year)
	version = Dict(2020 => "v100", 2021 => "v200")[year]
	west, south, east, north = around(lon, lat, radius)
	name(b, l) = (b < 0 ? "S" : "N") * lpad(abs(b), 2, '0') * (l < 0 ? "W" : "E") * lpad(abs(l), 3, '0')
	tiles = unique([name(3floor(Int, b / 3), 3floor(Int, l / 3)) for b in (south, north), l in (west, east)])
	return ["$(WORLDCOVER)/$(version)/$(year)/map/ESA_WorldCover_10m_$(year)_$(version)_$(t)_Map.tif" for t in tiles]
end

function land_cover(product::AbstractString, lon::Real, lat::Real; year::Integer, radius::Real = 5000, cell::Real = 10, folder::AbstractString)
	product in ("io", "worldcover") || throw(ArgumentError("product is \"io\" or \"worldcover\""))
	product == "io" && !(2017 <= year <= 2023) && throw(ArgumentError("Impact Observatory's maps are of 2017 to 2023"))
	product == "worldcover" && !(year in (2020, 2021)) && throw(ArgumentError("ESA WorldCover's maps are of 2020 and 2021"))
	mkpath(folder)
	grid = local_grid(lon, lat, radius, cell)
	path = joinpath(folder, "$(product)_$(year)_$(tag(lon, lat, radius, cell)).tif")
	values = isfile(path) ? warped(String[], grid, path) :
		warped(product == "io" ? io_hrefs(lon, lat, radius, year, folder) : worldcover_hrefs(lon, lat, radius, year), grid, path)
	return (; values, x = grid.x, y = grid.y, epsg = grid.epsg)
end

function hansen_hrefs(layer, lon, lat, radius)
	west, south, east, north = around(lon, lat, radius)
	name(b, l) = lpad(abs(b), 2, '0') * (b < 0 ? "S" : "N") * "_" * lpad(abs(l), 3, '0') * (l < 0 ? "W" : "E")
	tiles = unique([name(10ceil(Int, b / 10), 10floor(Int, l / 10)) for b in (south, north), l in (west, east)])
	return ["$(HANSEN)/Hansen_GFC-2024-v1.12_$(layer)_$(t).tif" for t in tiles]
end

function forest_change(lon::Real, lat::Real; radius::Real = 10000, cell::Real = 30, folder::AbstractString)
	mkpath(folder)
	grid = local_grid(lon, lat, radius, cell)
	layer(name) = warped(hansen_hrefs(name, lon, lat, radius), grid, joinpath(folder, "hansen_$(name)_$(tag(lon, lat, radius, cell)).tif"))
	return (; treecover = Int.(layer("treecover2000")), lossyear = Int.(layer("lossyear")), gain = layer("gain") .== 1, x = grid.x, y = grid.y, epsg = grid.epsg)
end

# The median of the normalised difference (a - b) / (a + b) of the bands `a` and `b` (columns of `rows`, the scenes of
# sentinel2_scenes in order) in each cell of `grid`, each cell counted once a day where the scene classification sees it
# clearly; kept at `path` with the number of days each cell was seen. Returns the median (NaN where never seen) and the days
function season_median(rows, a::Symbol, b::Symbol, grid, path)
	if isfile(path)
		return ArchGDAL.read(path) do dataset
			Float64.(permutedims(ArchGDAL.read(dataset, 1))), round.(Int, permutedims(ArchGDAL.read(dataset, 2)))
		end
	end
	n = length(grid.x)
	seen = [Float32[] for _ in 1:n, _ in 1:n]
	day_of = indexin(rows.day, unique(rows.day))
	seen_on = zeros(Int, n, n)  # a cell seen on a day in the scene of one tile is not counted again in that of another
	scratch = mktempdir()
	for k in eachindex(rows.id)
		scl = warped([rows.scl[k]], grid, joinpath(scratch, "scl_$(k).tif"))
		ok = in.(scl, Ref(CLEAR_CLASSES))
		any(ok) || continue
		first_band, second_band = warped([getproperty(rows, a)[k]], grid, joinpath(scratch, "a_$(k).tif")), warped([getproperty(rows, b)[k]], grid, joinpath(scratch, "b_$(k).tif"))
		lowest = min(minimum(filter(!iszero, first_band); init = typemax(eltype(first_band))), minimum(filter(!iszero, second_band); init = typemax(eltype(second_band))))
		scale, offset = rows.scale_factor[k], rows.add_offset[k]
		added = offset < 0 && lowest < round(-offset / scale) ? 0.0 : offset
		for i in eachindex(ok)
			(ok[i] && first_band[i] > 0 && second_band[i] > 0 && seen_on[i] != day_of[k]) || continue
			u, v = first_band[i] * scale + added, second_band[i] * scale + added
			u + v > 0 || continue
			push!(seen[i], Float32((u - v) / (u + v)))
			seen_on[i] = day_of[k]
		end
	end
	rm(scratch; recursive = true)
	values = [isempty(s) ? NaN : Float64(median(s)) for s in seen]
	clear = length.(seen)
	ArchGDAL.create(path; driver = ArchGDAL.getdriver("GTiff"), width = n, height = n, nbands = 2, dtype = Float32) do dataset
		ArchGDAL.write!(dataset, permutedims(Float32.(values)), 1)
		ArchGDAL.write!(dataset, permutedims(Float32.(clear)), 2)
		ArchGDAL.setgeotransform!(dataset, [grid.west, Float64(grid.cell), 0.0, grid.north, 0.0, -Float64(grid.cell)])
		ArchGDAL.setproj!(dataset, ArchGDAL.toWKT(ArchGDAL.importEPSG(grid.epsg)))
	end
	return values, clear
end

function season_ndvi(con, lon::Real, lat::Real; from, to, radius::Real = 5000, cloud::Real = 30, folder::AbstractString, table::AbstractString = "scenes")
	mkpath(folder)
	grid = local_grid(lon, lat, radius, 10)
	path = joinpath(folder, "ndvi_$(from)_$(to)_$(cloud)_$(tag(lon, lat, radius, 10)).tif")
	SmartRegions.sentinel2_scenes(con, around(lon, lat, radius); from, to, cloud, folder, table)
	rows = Tables.columntable(DBInterface.execute(con, "SELECT id, CAST(acquired AS DATE) AS day, red, nir, scl, scale_factor, add_offset FROM $(table) ORDER BY acquired"))
	ndvi, clear = season_median(rows, :nir, :red, grid, path)
	return (; ndvi, clear, scenes = length(rows.id), x = grid.x, y = grid.y, epsg = grid.epsg)
end

function burn_severity(con, lon::Real, lat::Real; before, after, radius::Real = 10000, cell::Real = 20, cloud::Real = 30, folder::AbstractString,
		table::AbstractString = "scenes")
	mkpath(folder)
	grid = local_grid(lon, lat, radius, cell)
	period(dates) = begin
		from, to = Date(first(dates)), Date(last(dates))
		SmartRegions.sentinel2_scenes(con, around(lon, lat, radius); from, to, cloud, folder, table)
		rows = Tables.columntable(DBInterface.execute(con, "SELECT id, CAST(acquired AS DATE) AS day, nir08, swir22, scl, scale_factor, add_offset FROM $(table) WHERE nir08 IS NOT NULL AND swir22 IS NOT NULL ORDER BY acquired"))
		nbr, _ = season_median(rows, :nir08, :swir22, grid, joinpath(folder, "nbr_$(from)_$(to)_$(cloud)_$(tag(lon, lat, radius, cell)).tif"))
		nbr, length(rows.id)
	end
	nbr_before, scenes_before = period(before)
	nbr_after, scenes_after = period(after)
	return (; dnbr = nbr_before .- nbr_after, before = nbr_before, after = nbr_after, scenes = (before = scenes_before, after = scenes_after), x = grid.x, y = grid.y, epsg = grid.epsg)
end

# A token of the Planetary Computer for the container `container` of the storage account `account`, which needs no account
function container_token(account, container)
	text = String(take!(Downloads.download("$(PLANETARY)/sas/v1/token/$(account)/$(container)", IOBuffer(); headers = [AGENT])))
	return replace(match(r"\"token\"\s*:\s*\"(?<t>[^\"]+)\"", text)[:t], "\\u0026" => "&")
end

function burned_area(lon::Real, lat::Real; from, to, radius::Real = 25000, cell::Real = 500, folder::AbstractString)
	mkpath(folder)
	grid = local_grid(lon, lat, radius, cell)
	box = around(lon, lat, radius)
	first_month, last_month = Date(year(from), month(from), 1), Date(year(to), month(to), 1)
	last_month < first_month && throw(ArgumentError("from is before to"))
	stamp = last_month > today() - Year(1) ? "_$(today())" : ""  # a recent range is asked again on another day, for the months added since
	stem = "modis_items_$(join(round.(box; digits = 4), "_"))_$(first_month)_$(last_month)$(stamp)"
	url = "$(PLANETARY)/stac/v1/search?collections=modis-64A1-061&bbox=$(join(box, ","))&datetime=$(first_month)T00:00:00Z/$(lastdayofmonth(last_month))T23:59:59Z&limit=100"
	hrefs = Dict{Date, Vector{String}}()
	page = 0
	while url !== nothing
		page += 1
		file = joinpath(folder, "$(stem)_$(page).json")
		isfile(file) || fetched(url, file; source = "the Planetary Computer", headers = [AGENT])
		text = read(file, String)
		for m in eachmatch(r"\"href\"\s*:\s*\"(?<h>https://[^\"]+\.A(?<y>[0-9]{4})(?<d>[0-9]{3})\.[^\"]+_Burn_Date\.tif)\"", text)
			month_start = Date(parse(Int, m[:y])) + Day(parse(Int, m[:d]) - 1)
			first_month <= month_start <= last_month && union!(get!(hrefs, month_start, String[]), [m[:h]])
		end
		next = match(r"\{[^{}]*\"rel\"\s*:\s*\"next\"[^{}]*\}", text)
		url = next === nothing ? nothing : replace(match(r"\"href\"\s*:\s*\"(?<h>[^\"]+)\"", next.match)[:h], "\\u0026" => "&")
	end
	token = nothing
	days, cells, months, absent, unmapped = Date[], Int[], Date[], Date[], Int[]
	for month_start in first_month:Month(1):last_month
		if !haskey(hrefs, month_start)
			push!(absent, month_start)
			continue
		end
		path = joinpath(folder, "mcd64a1_$(Dates.format(month_start, "yyyymm"))_$(tag(lon, lat, radius, cell)).tif")
		if !isfile(path)
			token === nothing && (token = container_token("modiseuwest", "modis-061-cogs"))
			warped(["$(h)?$(token)" for h in sort(hrefs[month_start])], grid, path)
		end
		burn_date = warped(String[], grid, path)
		push!(months, month_start)
		push!(unmapped, count(==(-1), burn_date))
		for i in eachindex(burn_date)
			burn_date[i] > 0 || continue
			push!(days, Date(year(month_start)) + Day(burn_date[i] - 1))
			push!(cells, i)
		end
	end
	return (; day = days, cell = cells, months, absent, unmapped, x = grid.x, y = grid.y, epsg = grid.epsg)
end

function cell_polygons(path::AbstractString, values::AbstractMatrix, x::AbstractVector, y::AbstractVector, epsg::Integer; block::Integer = 1, keep = nothing,
		labels = nothing)
	cells = keep === nothing ? trues(size(values)) : keep
	names = labels === nothing ? nothing : Dict(labels)
	half = step(range(first(x), last(x); length = length(x))) / 2
	count_written = 0
	ArchGDAL.createcoordtrans(ArchGDAL.importEPSG(epsg; order = :trad), ArchGDAL.importEPSG(4326; order = :trad)) do ct
		corner(e, n) = (p = ArchGDAL.createpoint(e, n); ArchGDAL.transform!(p, ct); (round(ArchGDAL.getx(p, 0); digits = 6), round(ArchGDAL.gety(p, 0); digits = 6)))
		open(path, "w") do io
			print(io, "{\"type\":\"FeatureCollection\",\"features\":[")
			for i0 in 1:block:size(values, 1), j0 in 1:block:size(values, 2)
				is, js = i0:min(i0 + block - 1, size(values, 1)), j0:min(j0 + block - 1, size(values, 2))
				kept = [values[i, j] for i in is, j in js if cells[i, j]]
				isempty(kept) && continue
				value = eltype(values) <: Integer || eltype(values) <: Bool ? argmax(v -> count(==(v), kept), unique(kept)) : sum(kept) / length(kept)
				west, east, north, south = x[first(js)] - half, x[last(js)] + half, y[first(is)] + half, y[last(is)] - half
				ring = [corner(west, south), corner(east, south), corner(east, north), corner(west, north), corner(west, south)]
				count_written > 0 && print(io, ",")
				print(io, "{\"type\":\"Feature\",\"properties\":{\"value\":", value isa Bool ? value : (value isa Integer ? value : round(value; digits = 4)), ",\"cells\":", length(kept),
					names === nothing ? "" : ",\"class\":\"$(get(names, value, string(value)))\"", "},\"geometry\":{\"type\":\"Polygon\",\"coordinates\":[[",
					join(("[$(a),$(b)]" for (a, b) in ring), ","), "]]}}")
				count_written += 1
			end
			print(io, "]}")
		end
	end
	return count_written
end

# The tiles of 1° of the Copernicus DEM GLO-30 over the square, named by their lower-left corner
function dem_hrefs(lon, lat, radius)
	west, south, east, north = around(lon, lat, radius)
	name(b, l) = "Copernicus_DSM_COG_10_$(b < 0 ? "S" : "N")$(lpad(abs(b), 2, '0'))_00_$(l < 0 ? "W" : "E")$(lpad(abs(l), 3, '0'))_00_DEM"
	tiles = unique([name(b, l) for b in floor(Int, south):floor(Int, north), l in floor(Int, west):floor(Int, east)])
	return ["https://copernicus-dem-30m.s3.amazonaws.com/$(t)/$(t).tif" for t in tiles]
end

utm_grid(lon::Real, lat::Real; radius::Real = 10000, cell::Real = 30) = local_grid(lon, lat, radius, cell)

function copernicus_dem(lon::Real, lat::Real; radius::Real = 10000, cell::Real = 30, folder::AbstractString)
	mkpath(folder)
	grid = local_grid(lon, lat, radius, cell)
	path = joinpath(folder, "dem_$(tag(lon, lat, radius, cell)).tif")
	if !isfile(path)
		hrefs = filter(dem_hrefs(lon, lat, radius)) do h  # the sea has no tiles
			try
				with_http(() -> ArchGDAL.read(ArchGDAL.destroy, "/vsicurl/" * h))
				true
			catch
				false
			end
		end
		isempty(hrefs) && error("The Copernicus DEM has no tile at $(lon), $(lat)")
		warped(hrefs, grid, path; resampling = "bilinear")
	end
	values = ArchGDAL.read(path) do dataset
		band = ArchGDAL.getband(dataset, 1)
		v = Float64.(permutedims(ArchGDAL.read(band)))
		missing_value = ArchGDAL.getnodatavalue(band)
		missing_value === nothing || (v[v .== missing_value] .= NaN)
		v
	end
	return (; values, x = grid.x, y = grid.y, epsg = grid.epsg)
end

function burned_cells(con, query::AbstractString, x::AbstractVector, y::AbstractVector, epsg::Integer; touched::Bool = false)
	cell = abs(x[2] - x[1])
	west, north = first(x) - cell / 2, first(y) + cell / 2
	east, south = west + cell * length(x), north - cell * length(y)
	filtered = "SELECT geom FROM ($(query)) WHERE geom IS NOT NULL"
	only(Tables.columntable(DBInterface.execute(con, "SELECT count(*) AS n FROM ($(filtered))")).n) == 0 && return falses(length(y), length(x))
	file = tempname() * ".fgb"
	try
		DBInterface.execute(con, """COPY (SELECT ST_Transform(geom, 'EPSG:4326', 'EPSG:$(epsg)', true) AS geom FROM ($(filtered)))
			TO '$(quoted(file))' (FORMAT GDAL, DRIVER 'FlatGeobuf', SRS 'EPSG:$(epsg)')""")
		ArchGDAL.read(file) do source
			options = ["-burn", "1", "-te", string.((west, south, east, north))..., "-tr", string(cell), string(cell), "-ot", "Byte", "-of", "MEM", "-init", "0"]
			touched && push!(options, "-at")
			ArchGDAL.gdalrasterize(source, options) do raster
				permutedims(ArchGDAL.read(raster, 1)) .== 1
			end
		end
	finally
		rm(file; force = true)
	end
end

end
