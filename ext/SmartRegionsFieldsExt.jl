# The cells of a field in a Sentinel-2 scene and the soil of SoilGrids under it, read with ArchGDAL.jl from
# Cloud-Optimised GeoTIFFs over HTTPS: only the window of the field is read from each file

module SmartRegionsFieldsExt

using SmartRegions, ArchGDAL, DBInterface, Tables, Statistics
import SmartRegions: field_pixels, soilgrids
using SmartRegions: SOILGRIDS_WCS, fetched, AGENT, SOILGRIDS_PROPERTIES, SOILGRIDS_DEPTHS, CLEAR_CLASSES, quoted, columns_table, scalar

# Reading a Cloud-Optimised GeoTIFF over HTTPS: no listing of its folder, a few tries when the server is busy
const HTTP_OPTIONS = ["GDAL_DISABLE_READDIR_ON_OPEN" => "EMPTY_DIR", "CPL_VSIL_CURL_ALLOWED_EXTENSIONS" => ".tif,.vrt", "GDAL_HTTP_MAX_RETRY" => "4",
	"GDAL_HTTP_RETRY_DELAY" => "2", "GDAL_HTTP_TIMEOUT" => "120", "GDAL_HTTP_MULTIRANGE" => "YES", "GDAL_HTTP_MERGE_CONSECUTIVE_RANGES" => "YES"]

with_http(f) = ArchGDAL.environment(f; globalconfig = HTTP_OPTIONS)

# The values of the band 1 of the file at href, on the grid of the window: corners e = (west, south, east, north) in the
# file's own coordinates, cells of `cell` metres, by the nearest cell; a matrix of a row for each column from the west
function window(href, e, cell)
	ArchGDAL.read("/vsicurl/" * href) do source
		options = ["-te", string.(e)..., "-tr", string(cell), string(cell), "-r", "near", "-of", "MEM"]
		ArchGDAL.gdalwarp([source], options) do w
			ArchGDAL.read(w, 1)
		end
	end
end

# The field in another coordinate system, given as WKT
function reprojected(wkt, to)
	geom = ArchGDAL.fromWKT(wkt)
	ArchGDAL.createcoordtrans(ArchGDAL.importEPSG(4326; order = :trad), to) do ct
		ArchGDAL.transform!(geom, ct)
	end
	return geom
end

function field_pixels(con, scene::AbstractString, field::AbstractString; bands = ("red", "nir"), least_clear::Real = 0, folder = nothing, table::AbstractString = "scenes")
	all(in(("red", "nir", "rededge")), bands) || throw(ArgumentError("bands are among \"red\", \"nir\" and \"rededge\""))
	row = Tables.columntable(DBInterface.execute(con, "SELECT * FROM $(table) WHERE id = '$(quoted(scene))'"))
	isempty(row.id) && throw(ArgumentError("The table $(table) has no scene $(scene)"))
	epsg, scale, offset = only(row.epsg), only(row.scale_factor), only(row.add_offset)
	geom = reprojected(field, ArchGDAL.importEPSG(epsg; order = :trad))
	env = ArchGDAL.envelope(geom)
	e = (floor(env.MinX / 10) * 10, floor(env.MinY / 10) * 10, ceil(env.MaxX / 10) * 10, ceil(env.MaxY / 10) * 10)
	nx, ny = round(Int, (e[3] - e[1]) / 10), round(Int, (e[4] - e[2]) / 10)
	centres = [(e[1] + 10(i - 0.5), e[4] - 10(j - 0.5)) for i in 1:nx, j in 1:ny]  # a row for each column, as GDAL reads
	inside = [ArchGDAL.contains(geom, ArchGDAL.createpoint(x, y)) for (x, y) in centres]
	any(inside) || throw(ArgumentError("No cell of 10 m has its centre in the field"))
	x, y = first.(centres[inside]), last.(centres[inside])
	file = folder === nothing ? nothing : joinpath(mkpath(folder), "cells_$(scene)_$(string(hash(field); base = 16))_$(join(bands, "-")).csv")
	if file !== nothing && isfile(file)  # read before: the classes and reflectances kept in the folder
		kept = Tables.columntable(DBInterface.execute(con, "SELECT * FROM read_csv('$(quoted(file))', header = true, nullstr = 'NaN')"))
		values = NamedTuple{Tuple(Symbol.(bands))}(Tuple(Float32[ismissing(v) ? NaN32 : v for v in getproperty(kept, Symbol(b))] for b in bands))
		scl = Int.(kept.scl)
	else
		scl, values = with_http() do
			scl = Int.(window(only(row.scl), e, 10)[inside])
			if count(in(CLEAR_CLASSES), scl) < least_clear * length(scl)  # too cloudy: the bands are not read
				return scl, NamedTuple{Tuple(Symbol.(bands))}(Tuple(fill(NaN32, length(scl)) for _ in bands))
			end
			raws = map(b -> window(only(getproperty(row, Symbol(b))), e, 10)[inside], bands)
			# the offset only when the integers carry it: a valid integer below it would be a negative reflectance
			lowest = minimum(r -> minimum(filter(!iszero, r); init = typemax(eltype(r))), raws)
			added = offset < 0 && lowest < round(-offset / scale) ? 0.0 : offset
			return scl, NamedTuple{Tuple(Symbol.(bands))}(Tuple(Float32.(ifelse.(raw .== 0, NaN, raw .* scale .+ added)) for raw in raws))
		end
		file === nothing || columns_table(con, "cells_kept", (; scl, values...))
		file === nothing || DBInterface.execute(con, "COPY cells_kept TO '$(quoted(file))' (HEADER, NULLSTR 'NaN')")
		file === nothing || DBInterface.execute(con, "DROP TABLE cells_kept")
	end
	clear = in.(scl, Ref(CLEAR_CLASSES)) .& .!any(isnan, hcat(values...); dims = 2)[:]
	return (; x, y, values, scl, clear)
end

function soilgrids(con, box; properties = ("clay", "sand", "silt", "soc", "phh2o"), depths = SOILGRIDS_DEPTHS, folder::AbstractString, table::AbstractString = "soil")
	all(in(keys(SOILGRIDS_PROPERTIES)), properties) || throw(ArgumentError("properties are among $(join(sort(collect(keys(SOILGRIDS_PROPERTIES))), ", "))"))
	all(in(SOILGRIDS_DEPTHS), depths) || throw(ArgumentError("depths are among $(join(SOILGRIDS_DEPTHS, ", "))"))
	tag = join(round.(box; digits = 4), "_")
	rows = (property = String[], depth = String[], unit = String[], mean = Float64[], lowest = Float64[], highest = Float64[], q05 = Float64[], q95 = Float64[], cells = Int[])
	for p in properties, d in depths
		factor, unit = SOILGRIDS_PROPERTIES[p]
		v = Dict{String, Vector{Float64}}()
		for stat in ("mean", "Q0.05", "Q0.95")
			coverage = "$(p)_$(d)_$(stat)"
			file = joinpath(mkpath(folder), "soilgrids_$(coverage)_$(tag).tif")
			isfile(file) || fetched("$(SOILGRIDS_WCS)?map=/map/$(p).map&SERVICE=WCS&VERSION=2.0.1&REQUEST=GetCoverage&COVERAGEID=$(coverage)&FORMAT=image/tiff" *
				"&SUBSET=long($(box[1]),$(box[3]))&SUBSET=lat($(box[2]),$(box[4]))&SUBSETTINGCRS=http://www.opengis.net/def/crs/EPSG/0/4326", file; source = "SoilGrids' WCS", headers = [AGENT])
			ArchGDAL.read(file) do ds
				band = ArchGDAL.getband(ds, 1)
				nodata = ArchGDAL.getnodatavalue(band)
				v[stat] = [x / factor for x in ArchGDAL.read(band) if nodata === nothing || x != nodata]
			end
		end
		m = v["mean"]
		average(x) = isempty(x) ? NaN : mean(x)
		push!(rows.property, p); push!(rows.depth, d); push!(rows.unit, unit)
		push!(rows.mean, average(m)); push!(rows.lowest, isempty(m) ? NaN : minimum(m)); push!(rows.highest, isempty(m) ? NaN : maximum(m))
		push!(rows.q05, average(v["Q0.05"])); push!(rows.q95, average(v["Q0.95"])); push!(rows.cells, length(m))
	end
	return columns_table(con, table, rows)
end

end
