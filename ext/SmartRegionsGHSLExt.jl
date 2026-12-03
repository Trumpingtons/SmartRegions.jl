# The grids of 100 m of the Global Human Settlement Layer, read with ArchGDAL.jl from the tiles of 1,000 km in which
# the Joint Research Centre publishes them: a window around a point, put together from the tiles it crosses

module SmartRegionsGHSLExt

using SmartRegions, ArchGDAL
using SmartRegions: GHSL, mollweide, cached, Downloads, ZipArchives
import SmartRegions: ghsl_grid

const ORIGIN = (-18_041_000.0, 9_000_000.0)  # the west and north edges of the grid, in World Mollweide
const CELL, TILE = 100.0, 10_000  # the side of a cell in metres, and of a tile in cells

function tile_path(product, year, row, col, folder)  # the GeoTIFF of a tile, extracted once from its zip; nothing for a tile not published
	name = "GHS_$(product)_E$(year)_GLOBE_R2023A_54009_100_V1_0_R$(row)_C$(col)"
	tif = joinpath(folder, "$(name).tif")
	isfile(tif) && return tif
	zip = try
		cached("$(GHSL)/GHS_$(product)_GLOBE_R2023A/GHS_$(product)_E$(year)_GLOBE_R2023A_54009_100/V1-0/tiles/$(name).zip", joinpath(folder, "$(name).zip"))
	catch e
		e isa Downloads.RequestError && e.response.status == 404 && return nothing
		rethrow()
	end
	write(tif, ZipArchives.zip_readentry(ZipArchives.ZipReader(read(zip)), "$(name).tif"))
	rm(zip)
	return tif
end

function ghsl_grid(product::AbstractString, year::Integer, lon::Real, lat::Real; radius::Real = 15000, folder::AbstractString)
	product in ("BUILT_S", "POP") || throw(ArgumentError("product is \"BUILT_S\" or \"POP\""))
	(1975 <= year <= 2030 && year % 5 == 0) || throw(ArgumentError("year is an epoch from 1975 to 2030 in steps of 5"))
	mkpath(folder)
	x, y = mollweide(lon, lat)
	half = round(Int, radius / CELL)
	column, row = floor(Int, (x - ORIGIN[1]) / CELL) + 1, floor(Int, (ORIGIN[2] - y) / CELL) + 1  # the cell of the point in the whole grid
	columns, rows = column-half:column+half, row-half:row+half
	values = zeros(length(rows), length(columns))
	tile_of(k) = (k - 1) ÷ TILE + 1
	for tile_row in unique(tile_of.(rows)), tile_column in unique(tile_of.(columns))
		path = tile_path(product, year, tile_row, tile_column, folder)
		path === nothing && continue
		rs, cs = filter(k -> tile_of(k) == tile_row, rows), filter(k -> tile_of(k) == tile_column, columns)
		ArchGDAL.read(path) do dataset
			band = ArchGDAL.getband(dataset, 1)
			block = ArchGDAL.read(band, (first(cs) - 1) % TILE, (first(rs) - 1) % TILE, length(cs), length(rs))  # a row for each column of cells
			nodata = ArchGDAL.getnodatavalue(band)
			values[rs .- first(rows) .+ 1, cs .- first(columns) .+ 1] = [nodata !== nothing && v == nodata ? 0.0 : Float64(v) for v in permutedims(block)]
		end
	end
	return (; values, x = ORIGIN[1] .+ (collect(columns) .- 0.5) .* CELL, y = ORIGIN[2] .- (collect(rows) .- 0.5) .* CELL)
end

end
