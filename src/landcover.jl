# Land cover change: annual maps of land cover and their changes, Hansen's forest change, CORINE Land Cover and its
# changes in Europe, and the vegetation of a season from Sentinel-2. The rasters are read onto one grid of the UTM zone of
# the place (extension SmartRegionsLandCoverExt, with ArchGDAL.jl); the comparisons of two maps, the components of change,
# the agreement of two maps and the measures of a landscape's patches are computed here

const PLANETARY = "https://planetarycomputer.microsoft.com/api"
const WORLDCOVER = "https://esa-worldcover.s3.eu-central-1.amazonaws.com"
const HANSEN = "https://storage.googleapis.com/earthenginepartners-hansen/GFC-2024-v1.12"
const CORINE = "https://image.discomap.eea.europa.eu/arcgis/rest/services/Corine"

"""
    IO_CLASSES

The classes of Impact Observatory's annual maps of land use and land cover of 10 m (version 2), as `code => name`; 0 is
no data and 10, clouds, is no class.
"""
const IO_CLASSES = [1 => "water", 2 => "trees", 4 => "flooded vegetation", 5 => "crops", 7 => "built area", 8 => "bare ground",
	9 => "snow and ice", 11 => "rangeland"]

"""
    WORLDCOVER_CLASSES

The classes of ESA WorldCover's maps of 10 m, as `code => name`; 0 is no data.
"""
const WORLDCOVER_CLASSES = [10 => "tree cover", 20 => "shrubland", 30 => "grassland", 40 => "cropland", 50 => "built-up",
	60 => "bare or sparse vegetation", 70 => "snow and ice", 80 => "permanent water bodies", 90 => "herbaceous wetland",
	95 => "mangroves", 100 => "moss and lichen"]

"""
    COMMON_CLASSES

Eight classes to which [`IO_CLASSES`](@ref) and [`WORLDCOVER_CLASSES`](@ref) both lead, as `code => name`, so that the two
maps can be compared: water, trees, wetland vegetation, crops, built-up, bare ground, snow and ice, and grass and
shrubs. [`IO_COMMON`](@ref) and [`WORLDCOVER_COMMON`](@ref) give the class each code leads to.
"""
const COMMON_CLASSES = [1 => "water", 2 => "trees", 3 => "wetland vegetation", 4 => "crops", 5 => "built-up", 6 => "bare ground",
	7 => "snow and ice", 8 => "grass and shrubs"]

"""
    IO_COMMON

The class of [`COMMON_CLASSES`](@ref) of each code of [`IO_CLASSES`](@ref): rangeland is grass and shrubs, flooded
vegetation wetland vegetation; clouds and no data lead to 0.
"""
const IO_COMMON = Dict(1 => 1, 2 => 2, 4 => 3, 5 => 4, 7 => 5, 8 => 6, 9 => 7, 11 => 8)

"""
    WORLDCOVER_COMMON

The class of [`COMMON_CLASSES`](@ref) of each code of [`WORLDCOVER_CLASSES`](@ref): mangroves are trees, herbaceous
wetland wetland vegetation, and shrubland, grassland and moss and lichen grass and shrubs; no data leads to 0.
"""
const WORLDCOVER_COMMON = Dict(80 => 1, 10 => 2, 95 => 2, 90 => 3, 40 => 4, 50 => 5, 60 => 6, 70 => 7, 20 => 8, 30 => 8, 100 => 8)

"""
    CORINE_CLASSES

The 44 classes of the third level of CORINE Land Cover, as `code => name`; the first digit of a code is its class of
the first level (artificial surfaces, agricultural areas, forest and semi-natural areas, wetlands, water bodies), the
first two that of the second.
"""
const CORINE_CLASSES = [
	"111" => "continuous urban fabric", "112" => "discontinuous urban fabric", "121" => "industrial or commercial units",
	"122" => "road and rail networks and associated land", "123" => "port areas", "124" => "airports", "131" => "mineral extraction sites",
	"132" => "dump sites", "133" => "construction sites", "141" => "green urban areas", "142" => "sport and leisure facilities",
	"211" => "non-irrigated arable land", "212" => "permanently irrigated land", "213" => "rice fields", "221" => "vineyards",
	"222" => "fruit trees and berry plantations", "223" => "olive groves", "231" => "pastures", "241" => "annual crops associated with permanent crops",
	"242" => "complex cultivation patterns", "243" => "land principally occupied by agriculture with significant areas of natural vegetation",
	"244" => "agro-forestry areas", "311" => "broad-leaved forest", "312" => "coniferous forest", "313" => "mixed forest",
	"321" => "natural grasslands", "322" => "moors and heathland", "323" => "sclerophyllous vegetation", "324" => "transitional woodland-shrub",
	"331" => "beaches, dunes, sands", "332" => "bare rocks", "333" => "sparsely vegetated areas", "334" => "burnt areas",
	"335" => "glaciers and perpetual snow", "411" => "inland marshes", "412" => "peat bogs", "421" => "salt marshes", "422" => "salines",
	"423" => "intertidal flats", "511" => "water courses", "512" => "water bodies", "521" => "coastal lagoons", "522" => "estuaries",
	"523" => "sea and ocean"]

"""
    CORINE_LEVEL1

The five classes of the first level of CORINE Land Cover, as `code => name`.
"""
const CORINE_LEVEL1 = ["1" => "artificial surfaces", "2" => "agricultural areas", "3" => "forest and semi-natural areas", "4" => "wetlands", "5" => "water bodies"]

"""
    land_cover(product, lon, lat; year, radius = 5000, cell = 10, folder)

A map of land cover in a square of `radius` metres each side of the point `lon`, `lat`, on a grid of `cell` metres in the
UTM zone of the point, by the nearest cell: `product` `"io"`, Impact Observatory's annual map of 10 m (version 2, from
Sentinel-2, CC BY 4.0) of `year`, 2017 to 2023, read through Microsoft's Planetary Computer (its STAC catalogue and a
token that needs no account), or `"worldcover"`, ESA WorldCover's map of 10 m (CC BY 4.0) of `year`, 2020 (version 100)
or 2021 (version 200), read from its files on Amazon S3. Only the window of the square is read from the Cloud-Optimised
GeoTIFFs, and the map is kept in `folder` as a GeoTIFF, read from there later. Returns `(; values, x, y, epsg)`: a
matrix of the codes ([`IO_CLASSES`](@ref) or [`WORLDCOVER_CLASSES`](@ref); 0 for no data), a row for each row of cells
from north to south and a column for each column from west to east, the UTM coordinates of the centres of the columns
and rows, and the EPSG code of the zone. Needs ArchGDAL.jl loaded.
"""
function land_cover end

"""
    forest_change(lon, lat; radius = 10000, cell = 30, folder)

Hansen, Potapov and colleagues' Global Forest Change (version 1.12, 2000 to 2024, CC BY 4.0) in a square of `radius`
metres each side of the point `lon`, `lat`, on a grid of `cell` metres in the UTM zone of the point, by the nearest
cell: read from the tiles of 10° on Google Cloud Storage, only the window of the square, and kept in `folder` as GeoTIFFs.
Returns `(; treecover, lossyear, gain, x, y, epsg)`: the canopy closure of vegetation taller than 5 m in 2000, in per
cent; the year of the loss of the forest (1 to 24 for 2001 to 2024, 0 for no loss); whether forest was gained from 2000
to 2012; the UTM coordinates of the centres of the columns and rows; and the EPSG code of the zone. The matrices have a
row for each row of cells from north to south. Needs ArchGDAL.jl loaded.
"""
function forest_change end

"""
    season_ndvi(con, lon, lat; from, to, radius = 5000, cloud = 30, folder, table = "scenes")

The median NDVI, (nir − red) / (nir + red), of each cell of 10 m of a square of `radius` metres each side of the point
`lon`, `lat`, in the UTM zone of the point, over the Sentinel-2 Level-2A scenes of Earth Search acquired from the date
`from` to `to` with no more than `cloud` per cent of cloud ([`sentinel2_scenes`](@ref), which writes the table
`table`), counting each cell only on the scenes where the scene classification sees it clearly (vegetation or not
vegetated, [`CLEAR_CLASSES`](@ref)). The reflectance is the stored integer times the scale plus the offset, the offset
only when no valid integer of the window lies below it, as in [`field_pixels`](@ref). The composite is kept in `folder`
and read from there later. Returns `(; ndvi, clear, scenes, x, y, epsg)`: the median (NaN where no scene saw the cell
clearly), the number of days each cell was seen clearly (once a day where the scenes of two tiles of Sentinel-2
overlap), the number of scenes read, the UTM coordinates of the centres of the
columns and rows, and the EPSG code of the zone. Needs ArchGDAL.jl loaded.
"""
function season_ndvi end

"""
    cell_polygons(path, values, x, y, epsg; block = 1, keep = nothing, labels = nothing)

Writes to `path` a GeoJSON file of squares in longitude and latitude for the cells of a grid of the UTM zone `epsg`
(`values`, a matrix of a row for each row of cells from north to south, `x` and `y` the coordinates of the centres of
its columns and rows, as [`land_cover`](@ref) returns them), gathered into blocks of `block` by `block` cells so that a
large grid stays light: each block where `keep` (a matrix of `Bool`, all cells by default) holds for at least one cell
becomes a square with the property `value`, the most common value of its kept cells when the values are integers, else
their mean, and `cells`, the number of them; with `labels` (as `code => name` pairs), the property `class` names the
value. Returns the number of squares. Needs ArchGDAL.jl loaded.
"""
function cell_polygons end

"""
    recoded(values, crosswalk)

The codes of `values` replaced by the class each leads to in the dictionary `crosswalk` (as [`IO_COMMON`](@ref)), 0 for a
code it does not hold.
"""
recoded(values::AbstractArray, crosswalk::AbstractDict) = map(v -> get(crosswalk, Int(v), 0), values)

"""
    cross_tabulation(before, after; classes = nothing, skip = (0,))

The cells of each class of `before` (rows) that are of each class of `after` (columns) in the matrix of the same size
`after`: the cross-tabulation of two maps of the same grid, of two dates or of two sources. The cells where either map
has a code of `skip` (no data) are left out. `classes` defaults to the codes found in either map. Returns
`(; classes, counts)`.
"""
function cross_tabulation(before::AbstractArray, after::AbstractArray; classes = nothing, skip = (0,))
	size(before) == size(after) || throw(DimensionMismatch("the two maps have different sizes"))
	kept = [(b, a) for (b, a) in zip(before, after) if !(b in skip) && !(a in skip)]
	codes = classes === nothing ? sort(unique([first.(kept); last.(kept)])) : collect(classes)
	at = Dict(c => k for (k, c) in enumerate(codes))
	counts = zeros(Int, length(codes), length(codes))
	for (b, a) in kept
		(haskey(at, b) && haskey(at, a)) && (counts[at[b], at[a]] += 1)
	end
	return (; classes = codes, counts)
end

"""
    change_components(counts)

The components of change of each class of a cross-tabulation `counts` of a map of an earlier date (rows) against one of
a later date (columns), after Pontius, Shusas and McEachern (2004): `persistence`, the diagonal; `gain`, the column total
less the diagonal; `loss`, the row total less the diagonal; `net`, the absolute difference of gain and loss; and `swap`,
twice the smaller of gain and loss, a change of location without a change of quantity. Returns these vectors, in the
units of `counts`, with `total` = gain + loss = net + swap.
"""
function change_components(counts::AbstractMatrix)
	size(counts, 1) == size(counts, 2) || throw(DimensionMismatch("the cross-tabulation is not square"))
	persistence = [counts[k, k] for k in axes(counts, 1)]
	gain = vec(sum(counts; dims = 1)) .- persistence
	loss = vec(sum(counts; dims = 2)) .- persistence
	return (; persistence, gain, loss, net = abs.(gain .- loss), swap = 2 .* min.(gain, loss), total = gain .+ loss)
end

"""
    map_agreement(counts)

The agreement of two maps of the same classes from their cross-tabulation `counts` (rows one map, columns the other),
after Pontius and Millones (2011), as proportions of the cells counted: `agreement`, the diagonal; `quantity`, the
disagreement of quantity, half the sum over the classes of the absolute difference of their shares in the two maps;
`allocation`, the disagreement of allocation, half the sum over the classes of twice the smaller of the two
disagreements of a class's cells (row total less diagonal, column total less diagonal); and, for each class, its
`class_quantity` and `class_allocation`. `agreement + quantity + allocation` is 1.
"""
function map_agreement(counts::AbstractMatrix)
	size(counts, 1) == size(counts, 2) || throw(DimensionMismatch("the cross-tabulation is not square"))
	p = counts ./ sum(counts)
	diagonal = [p[k, k] for k in axes(p, 1)]
	rows, columns = vec(sum(p; dims = 2)), vec(sum(p; dims = 1))
	class_quantity = abs.(rows .- columns)
	class_allocation = 2 .* min.(rows .- diagonal, columns .- diagonal)
	return (; agreement = sum(diagonal), quantity = sum(class_quantity) / 2, allocation = sum(class_allocation) / 2, class_quantity, class_allocation)
end

"""
    patches(mask)

The patches of the cells where the matrix of `Bool` `mask` holds, by the rule of eight neighbours (cells that touch by a
side or a corner belong to the same patch): a matrix of the same size with the number of each cell's patch, 0 outside
the mask, the patches numbered in the order their first cell comes column by column.
"""
function patches(mask::AbstractMatrix{Bool})
	label = zeros(Int, size(mask))
	n = 0
	for start in CartesianIndices(mask)
		(mask[start] && label[start] == 0) || continue
		n += 1
		label[start] = n
		stack = [start]
		while !isempty(stack)
			c = pop!(stack)
			for d in CartesianIndices((-1:1, -1:1))
				m = c + d
				if checkbounds(Bool, mask, m) && mask[m] && label[m] == 0
					label[m] = n
					push!(stack, m)
				end
			end
		end
	end
	return label
end

"""
    landscape_metrics(mask; cell)

Measures of the patches of a class, the cells where the matrix of `Bool` `mask` holds, on a grid of cells of `cell`
metres, as FRAGSTATS defines them (McGarigal and Marks 1995) and Jaeger's effective mesh size (Jaeger 2000), patches by
the rule of eight neighbours ([`patches`](@ref)): `area`, the class's area in hectares; `patches`, their number;
`mean_area`, their mean area in hectares; `largest`, the largest patch index, the share of the whole grid that the
largest patch covers, in per cent; `edge_density`, the length of the edges between the class and the other cells within
the grid, in metres a hectare of the grid (the edge of the grid itself is not counted); and `mesh`, the effective mesh
size, the sum of the squared areas of the patches over the area of the grid, in hectares.
"""
function landscape_metrics(mask::AbstractMatrix{Bool}; cell::Real)
	label = patches(mask)
	hectares = cell^2 / 10_000
	sizes = zeros(Int, maximum(label; init = 0))
	for l in label
		l > 0 && (sizes[l] += 1)
	end
	edges = count(i -> mask[i] != mask[i + CartesianIndex(1, 0)], CartesianIndices((1:size(mask, 1) - 1, axes(mask, 2)))) +
		count(i -> mask[i] != mask[i + CartesianIndex(0, 1)], CartesianIndices((axes(mask, 1), 1:size(mask, 2) - 1)))
	whole = length(mask) * hectares
	return (; area = sum(sizes) * hectares, patches = length(sizes), mean_area = isempty(sizes) ? 0.0 : sum(sizes) * hectares / length(sizes),
		largest = 100 * maximum(sizes; init = 0) * hectares / whole, edge_density = edges * cell / whole, mesh = sum(abs2, sizes .* hectares; init = 0.0) / whole)
end

# The features of a layer of an ArcGIS map service within a box, page after page, as GeoJSON files kept in `folder`
function arcgis_features(layer::AbstractString, box, fields::AbstractString, folder::AbstractString, tag::AbstractString)
	files, offset = String[], 0
	while true
		file = joinpath(mkpath(folder), "$(tag)_$(join(round.(box; digits = 4), "_"))_$(offset).geojson")
		if !isfile(file)
			url = "$(layer)/query?geometry=$(join(box, ","))&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects" *
				"&outFields=$(fields)&outSR=4326&resultOffset=$(offset)&resultRecordCount=1000&f=geojson"
			fetched(url, file; source = "the European Environment Agency", headers = [AGENT])
		end
		push!(files, file)
		text = read(file, String)
		n = count("\"Feature\"", text)
		(occursin("\"exceededTransferLimit\":true", replace(text, " " => "")) && n > 0) || break
		offset += n
	end
	return files
end

"""
    corine(con, box; year = 2018, folder, table = "corine")

The polygons of CORINE Land Cover of `year` (1990, 2000, 2006, 2012 or 2018) over the box `(west, south, east, north)`,
in degrees, from the European Environment Agency's map services, without an account; the answers are kept in `folder`.
Writes the table `table` on the DuckDB connection `con` (with the extension `spatial` loaded): `code`, the class of the
third level ([`CORINE_CLASSES`](@ref)), and `geom`, the polygon cut to the box, with its `hectares` on the ellipsoid.
Returns the number of polygons.
"""
function corine(con, box; year::Integer = 2018, folder::AbstractString, table::AbstractString = "corine")
	year in (1990, 2000, 2006, 2012, 2018) || throw(ArgumentError("year is 1990, 2000, 2006, 2012 or 2018"))
	field = "Code_$(lpad(year % 100, 2, '0'))"
	files = arcgis_features("$(CORINE)/CLC$(year)_WM/MapServer/0", box, field, folder, "corine_$(year)")
	corine_table(con, files, box, "CAST($(field) AS VARCHAR) AS code", table)
end

"""
    corine_changes(con, box; period = (2012, 2018), folder, table = "corine_changes")

The changes of CORINE Land Cover between the two years of `period` ((1990, 2000), (2000, 2006), (2006, 2012) or (2012,
2018)) over the box `(west, south, east, north)`, in degrees, from the European Environment Agency's map services of the
change layers, which map changes of 5 ha or more; the answers are kept in `folder`. Writes the table `table` on the
DuckDB connection `con` (with the extension `spatial` loaded): `before` and `after`, the classes of the third level of
the two years ([`CORINE_CLASSES`](@ref)), and `geom`, the polygon cut to the box, with its `hectares` on the ellipsoid.
Returns the number of polygons.
"""
function corine_changes(con, box; period = (2012, 2018), folder::AbstractString, table::AbstractString = "corine_changes")
	period in ((1990, 2000), (2000, 2006), (2006, 2012), (2012, 2018)) || throw(ArgumentError("period is (1990, 2000), (2000, 2006), (2006, 2012) or (2012, 2018)"))
	a, b = "Code_$(lpad(period[1] % 100, 2, '0'))", "Code_$(lpad(period[2] % 100, 2, '0'))"
	files = arcgis_features("$(CORINE)/CHA$(period[1])_$(period[2])_WM/MapServer/0", box, "$(a),$(b)", folder, "corine_changes_$(period[1])_$(period[2])")
	corine_table(con, files, box, "CAST($(a) AS VARCHAR) AS before, CAST($(b) AS VARCHAR) AS after", table)
end

function corine_table(con, files, box, columns, table)
	west, south, east, north = box
	parts = join(("SELECT $(columns), geom FROM ST_Read('$(quoted(f))')" for f in files), " UNION ALL ")
	DBInterface.execute(con, """CREATE OR REPLACE TABLE $(table) AS
		SELECT * EXCLUDE (geom), ST_Intersection(geom, ST_MakeEnvelope($(west), $(south), $(east), $(north))) AS geom FROM ($(parts))""")
	DBInterface.execute(con, "DELETE FROM $(table) WHERE ST_IsEmpty(geom)")
	DBInterface.execute(con, "ALTER TABLE $(table) ADD COLUMN hectares DOUBLE")
	DBInterface.execute(con, "UPDATE $(table) SET hectares = ST_Area_Spheroid(geom) / 10000")
	return scalar(con, "SELECT count(*) FROM $(table)")
end
